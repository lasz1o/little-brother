"""Schutzfilter mit Umgebungsbezug: Wohngebäude, Militär, Blitzer-Nähe."""

from __future__ import annotations

import json
from dataclasses import replace
from pathlib import Path

import pytest

from lbpipeline.build import BuildOptions, run_build
from lbpipeline.contracts import enums
from lbpipeline.extract import read_surveillance
from lbpipeline.normalize import Exclusion, Outcome, Policy, classify, is_enforcement
from lbpipeline.poly import Polygon
from lbpipeline.protection import (
    ProtectionRules,
    Shape,
    Surroundings,
    collect_surroundings,
    distance_m,
    has_public_operator,
)

from .conftest import FIXTURES, TEST_KEY_ID
from .test_build import rows_by_node, unpack

ENUMS = enums()
FIXTURE = FIXTURES / "protection.osm"

# Kamera-Nodes in protection.osm (Kommentare dort).
R1, R2, R3, R4, R5, R6, R7 = 1005, 1003, 1006, 1007, 1008, 1009, 1010
B1, B2, C1 = 1019, 1020, 1025
D1, D2, D3, E1, E2, E3, M1 = 1030, 1031, 1032, 1034, 1036, 1038, 1043
F1, F2, F3, F4, G1 = 1045, 1046, 1047, 1048, 1050

EXPECTED_EXCLUSIONS = {
    R1: Exclusion.RESIDENTIAL_PRIVATE,
    R2: Exclusion.RESIDENTIAL_PRIVATE,
    R3: Exclusion.RESIDENTIAL_PRIVATE,
    R7: Exclusion.RESIDENTIAL_PRIVATE,
    B2: Exclusion.RESIDENTIAL_PRIVATE,
    D1: Exclusion.MILITARY,
    D2: Exclusion.MILITARY,
    E2: Exclusion.MILITARY,
    M1: Exclusion.MILITARY,
}
INCLUDED = {R4, R5, R6, B1, C1, D3, E1, E3, F1, F2, F3, F4, G1}
WORLD = Polygon.from_file(FIXTURES / "world.poly")


@pytest.fixture(scope="module")
def surroundings() -> Surroundings:
    extract = read_surveillance(FIXTURE)
    cameras = [(node.lat, node.lon) for node in extract.nodes]
    assert all(lat is not None and lon is not None for lat, lon in cameras)
    return collect_surroundings(FIXTURE, cameras)  # type: ignore[arg-type]


def outcomes(surroundings: Surroundings) -> dict[int, Outcome]:
    return {
        node.osm_id: classify(node, Policy(), WORLD, set(), surroundings) for node in read_surveillance(FIXTURE).nodes
    }


def test_fixture_covers_all_cases(surroundings: Surroundings) -> None:
    results = outcomes(surroundings)
    assert set(results) == set(EXPECTED_EXCLUSIONS) | INCLUDED
    assert {node: result.exclusion for node, result in results.items() if result.exclusion} == EXPECTED_EXCLUSIONS
    assert surroundings.stats == {
        "enforcement_points": 2,
        "enforcement_relations": 1,
        "military_objects": 3,  # Fläche D, Bunker E, Relation M; historisch und military=no nicht
        "residential_buildings_near_cameras": 2,
        "residential_buildings_tagged": 2,
    }


@pytest.mark.parametrize(
    ("node", "reason"),
    [
        (R1, "innerhalb"),
        (R2, "Eckpunkt"),
        (R3, "1,5 m vor der Fassade"),
        (B2, "im Multipolygon"),
        (R7, "Wohnungsgesellschaft"),
    ],
)
def test_residential_private_excluded(surroundings: Surroundings, node: int, reason: str) -> None:
    result = outcomes(surroundings)[node]
    assert result.exclusion is Exclusion.RESIDENTIAL_PRIVATE, reason
    assert result.assessment.residential in {"house", "apartments"}


def test_residential_boundary_courtyard_and_other_buildings(surroundings: Surroundings) -> None:
    results = outcomes(surroundings)
    assert results[R4].record is not None  # 2,5 m > 2 m
    assert results[R4].assessment.residential is None
    assert results[B1].record is not None  # Innenhof zählt nicht als innerhalb
    assert results[C1].record is not None  # building=commercial


def test_public_operator_at_residential_building_is_kept(surroundings: Surroundings) -> None:
    results = outcomes(surroundings)
    for node in (R5, R6):
        assert results[node].record is not None
        assert results[node].assessment.residential == "house"
        assert results[node].assessment.public_operator


def test_military_buffer_boundary(surroundings: Surroundings) -> None:
    results = outcomes(surroundings)
    assert results[D1].assessment.military == "landuse"
    assert results[D2].exclusion is Exclusion.MILITARY  # 90 m
    assert results[D3].record is not None  # 110 m
    assert results[E2].assessment.military == "bunker"
    assert results[M1].assessment.military == "training_area"  # Relation mit ungetaggtem Way
    assert results[E1].record is not None  # historischer Bunker
    assert results[E3].record is not None  # military=no


def test_near_enforcement_sets_hint_policy_and_keeps_zone(surroundings: Surroundings) -> None:
    results = outcomes(surroundings)
    traffic = ENUMS["zone"]["traffic"]
    suppressed = ENUMS["hint_policy"]["suppressed_near_enforcement"]
    for node in (F1, G1):
        assert results[node].record.hint_policy == suppressed
        assert results[node].record.zone != traffic  # OSM-Zone bleibt
        assert results[node].hint_suppressed
    assert results[F2].record.zone == ENUMS["zone"]["town"]  # 110 m
    assert results[F2].record.hint_policy == ENUMS["hint_policy"]["allowed"]
    assert not results[F2].assessment.near_enforcement
    # ALPR bzw. OSM-Zone traffic: im Umkreis und markiert, aber nicht erst dadurch ohne Hinweis.
    for node in (F3, F4):
        assert results[node].record.hint_policy == suppressed
        assert results[node].assessment.near_enforcement
        assert not results[node].hint_suppressed
    assert results[F3].record.zone != traffic and results[F3].record.alpr == ENUMS["alpr"]["yes"]
    assert results[F4].record.zone == traffic


def test_order_military_before_residential_and_denylist_first(surroundings: Surroundings) -> None:
    node = next(node for node in read_surveillance(FIXTURE).nodes if node.osm_id == D1)
    tags = {**node.tags, "operator": "privat"}
    near_house = replace(node, lat=50.0 + 5 / 111_195.08, lon=8.0 + 5 / 71_474.0, tags=tags)
    assert classify(near_house, Policy(), WORLD, set(), surroundings).exclusion is Exclusion.RESIDENTIAL_PRIVATE
    assert classify(node, Policy(), WORLD, {f"node/{D1}"}, surroundings).exclusion is Exclusion.DENYLIST
    # Ohne Umgebung (z. B. Vorauswahl der Kandidaten) greifen die Schutzfilter nicht.
    assert classify(node, Policy(), WORLD, set()).record is not None


def test_custom_rules_change_thresholds() -> None:
    extract = read_surveillance(FIXTURE)
    cameras = [(node.lat, node.lon) for node in extract.nodes]
    wide = collect_surroundings(
        FIXTURE,
        cameras,  # type: ignore[arg-type]
        ProtectionRules(residential_distance_m=3.0, military_buffer_m=120.0, enforcement_radius_m=120.0),
    )
    results = {node.osm_id: classify(node, Policy(), WORLD, set(), wide) for node in extract.nodes}
    assert results[R4].exclusion is Exclusion.RESIDENTIAL_PRIVATE
    assert results[D3].exclusion is Exclusion.MILITARY
    assert results[F2].record.hint_policy == ENUMS["hint_policy"]["suppressed_near_enforcement"]
    assert results[F2].record.zone == ENUMS["zone"]["town"]


def test_buildings_far_from_cameras_are_not_read() -> None:
    extract = read_surveillance(FIXTURE)
    far_camera = [(51.0, 9.0)]
    result = collect_surroundings(FIXTURE, far_camera)
    assert result.stats["residential_buildings_tagged"] == 2
    assert result.stats["residential_buildings_near_cameras"] == 0
    # Militär und Blitzer werden unabhängig von Kameras vollständig gelesen.
    assert result.stats["military_objects"] == 3
    assert result.stats["enforcement_points"] == 2
    assert extract.nodes  # Fixture gelesen


def test_enforcement_nodes_from_extract_count_as_reference_points() -> None:
    nodes = read_surveillance(FIXTURES / "cases.osm").nodes
    enforcement = [(node.lat, node.lon) for node in nodes if is_enforcement(node.tags)]
    assert len(enforcement) == 2
    result = collect_surroundings(FIXTURES / "cases.osm", [], extra_enforcement=enforcement)
    # Beide Nodes sind auch über ihre Tags erfasst (highway=speed_camera bzw. enforcement): entdoppelt.
    assert result.stats["enforcement_points"] == 2
    moved = [(lat + 0.01, lon) for lat, lon in enforcement]
    assert collect_surroundings(FIXTURES / "cases.osm", [], extra_enforcement=moved).stats["enforcement_points"] == 4


@pytest.mark.parametrize(
    ("tags", "public"),
    [
        ({"operator:type": "public"}, True),
        ({"operator:type": "government"}, True),
        ({"operator:type": "private;public"}, True),
        ({"operator:type": "private"}, False),
        ({"operator": "Polizeipräsidium Essen"}, True),
        ({"operator": "Bundespolizei"}, True),
        ({"operator": "police"}, True),
        ({"operator": "Stadt Erfurt"}, True),
        ({"operator": "Landkreis Harz"}, True),
        ({"operator": "Sächsisches Staatsministerium des Innern"}, True),
        ({"operator": "Ordnungsamt Musterstadt"}, True),
        ({"operator": "Stadt und Land"}, False),
        ({"operator": "Stadt-Apotheke"}, False),
        ({"operator": "Stadtwerke Bonn"}, False),
        ({"operator": "Kreissparkasse"}, False),
        ({"operator": "Landhaus am See"}, False),
        ({"operator": "privat"}, False),
        ({}, False),
    ],
)
def test_public_operator(tags: dict[str, str], public: bool) -> None:
    assert has_public_operator(tags) is public


def test_shape_geometry() -> None:
    lat_m = 1 / 111_195.08
    ring = [(0.0, 0.0), (0.0, 0.001), (0.001, 0.001), (0.001, 0.0), (0.0, 0.0)]
    square = Shape.build("house", [ring], is_area=True)
    assert square is not None
    assert square.contains(0.0005, 0.0005)
    assert square.distance_m(0.0005, 0.0005) == 0
    assert square.distance_m(-10 * lat_m, 0.0005) == pytest.approx(10, abs=0.01)
    line = Shape.build("trench", [ring[:3]], is_area=False)
    assert line is not None and not line.contains(0.0005, 0.0005)
    point = Shape.build("bunker", [[(0.0, 0.0)]], is_area=False)
    assert point is not None and point.distance_m(5 * lat_m, 0.0) == pytest.approx(5, abs=0.01)
    assert Shape.build("leer", [[]], is_area=True) is None
    assert distance_m(50.0, 8.0, 50.0 + 100 * lat_m, 8.0) == pytest.approx(100, abs=0.01)


def test_build_reports_protection(tmp_path: Path, key_file: Path) -> None:
    options = BuildOptions(
        input=FIXTURE,
        state=FIXTURES / "state.txt",
        poly=FIXTURES / "world.poly",
        out=tmp_path / "out" / "DE",
        key=key_file,
        key_id=TEST_KEY_ID,
        generation=1000,
    )
    result = run_build(options)
    assert result.published
    report = json.loads((options.out / "report.json").read_text())
    assert report["exclusions"]["military_area"] == 4
    assert report["exclusions"]["residential_private"] == 5
    assert report["included"]["total"] == len(INCLUDED)
    assert report["content_candidates"] == len(INCLUDED) + 9
    protection = report["protection"]
    assert protection["rules"]["residential_distance_m"] == 2.0
    assert protection["rules"]["military_buffer_m"] == 100.0
    assert protection["rules"]["enforcement_radius_m"] == 100.0
    assert protection["military_area"]["by_kind"]["values"] == {"landuse": 2, "bunker": 1, "training_area": 1}
    assert protection["residential_private"]["by_building"]["values"] == {"house": 4, "apartments": 1}
    assert protection["residential_private"]["kept_public_operator"] == 2
    assert protection["near_enforcement"] == {"included": 4, "hint_suppressed": 2}
    assert "surroundings" in report["runtime_seconds"]
    rows = rows_by_node(unpack(options.out, tmp_path))
    assert set(rows) == INCLUDED
    assert rows[G1]["hint_policy"] == ENUMS["hint_policy"]["suppressed_near_enforcement"]
    assert rows[G1]["zone"] != ENUMS["zone"]["traffic"]
