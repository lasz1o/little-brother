from __future__ import annotations

import json

import pytest

from lbpipeline import normalize
from lbpipeline.contracts import contracts_dir
from lbpipeline.direction import DirectionClass
from lbpipeline.normalize import (
    Exclusion,
    Policy,
    RawNode,
    area_name,
    camera_type_name,
    classify,
    content_exclusion,
    mount_name,
    surveillance_type,
    to_record,
    zone_name,
)
from lbpipeline.poly import Polygon

ENUMS = json.loads((contracts_dir() / "enums.json").read_text(encoding="utf-8"))
WORLD = Polygon.parse("world\n1\n-180 -90\n180 -90\n180 90\n-180 90\nEND\nEND\n")
PUBLIC_CAMERA = {"man_made": "surveillance", "surveillance": "public", "surveillance:type": "camera"}


def node(tags: dict[str, str], osm_id: int = 42, lat: float | None = 52.5, lon: float | None = 13.4) -> RawNode:
    return RawNode(osm_id=osm_id, lat=lat, lon=lon, version=3, timestamp=1_760_000_000, tags=tags)


@pytest.mark.parametrize(
    ("value", "camera", "alpr"),
    [
        ("camera", True, False),
        ("Camera", True, False),
        ("ALPR", True, True),
        ("alpr", True, True),
        ("aplr", True, True),
        ("ampr", True, True),
        ("camera;guard", True, False),
        ("guard;ALPR", True, True),
        ("guard", False, False),
        ("sensor", False, False),
        ("webcam", False, False),
        ("gunshot_detector", False, False),
    ],
)
def test_surveillance_type(value: str, camera: bool, alpr: bool) -> None:
    kind = surveillance_type({"surveillance:type": value})
    assert kind is not None
    assert (kind.is_camera, kind.is_alpr) == (camera, alpr)


def test_missing_or_empty_type_is_none() -> None:
    assert surveillance_type({}) is None
    assert surveillance_type({"surveillance:type": " ; "}) is None


@pytest.mark.parametrize(
    ("tags", "expected"),
    [
        ({}, "unknown"),
        ({"surveillance": "public"}, "public"),
        ({"surveillance": " Outdoor "}, "outdoor"),
        ({"surveillance": "indoor"}, "indoor"),
        ({"surveillance": "traffic"}, Exclusion.AREA_TRAFFIC),
        ({"surveillance": "webcam"}, Exclusion.AREA_WEBCAM),
        ({"surveillance": "private"}, Exclusion.AREA_PRIVATE),
        ({"surveillance": "public;outdoor"}, Exclusion.AREA_OTHER),
    ],
)
def test_area_name(tags: dict[str, str], expected: object) -> None:
    assert area_name(tags) == expected


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        (None, "unknown"),
        ("town", "town"),
        ("parking", "parking"),
        ("parking_entrance", "parking"),
        ("traffic", "traffic"),
        ("shop", "shop"),
        ("Bank", "bank"),
        ("building", "building"),
        ("entrance", "building"),
        ("garden", "other"),
        ("town;traffic", "traffic"),
        ("parking;parking_entrance", "parking"),
        ("town;shop", "other"),
    ],
)
def test_zone_name(value: str | None, expected: str) -> None:
    assert zone_name({} if value is None else {"surveillance:zone": value}) == expected


@pytest.mark.parametrize(
    ("value", "alpr", "expected"),
    [
        ("fixed", False, "fixed"),
        ("static", False, "fixed"),
        ("dome", False, "dome"),
        ("panning", False, "panning"),
        ("PTZ", False, "panning"),
        ("thermal", False, "unknown"),
        (None, False, "unknown"),
        (None, True, "fixed"),
        ("dome", True, "dome"),
        ("ALPR", False, "fixed"),
    ],
)
def test_camera_type_name(value: str | None, alpr: bool, expected: str) -> None:
    assert camera_type_name({} if value is None else {"camera:type": value}, alpr) == expected


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        (None, "unknown"),
        ("wall", "wall"),
        ("pole", "pole"),
        ("ceiling", "ceiling"),
        ("street_lamp", "street_lamp"),
        ("streetlamp", "street_lamp"),
        ("street_light", "street_lamp"),
        ("facade", "other"),
    ],
)
def test_mount_name(value: str | None, expected: str) -> None:
    assert mount_name({} if value is None else {"camera:mount": value}) == expected


@pytest.mark.parametrize(
    ("extra", "expected"),
    [
        ({}, None),
        ({"highway": "speed_camera"}, Exclusion.ENFORCEMENT),
        ({"enforcement": "maxspeed"}, Exclusion.ENFORCEMENT),
        ({"enforcement:type": "maxspeed"}, Exclusion.ENFORCEMENT),
        ({"camera:type": "mobile"}, Exclusion.MOBILE),
        ({"mobile": "yes"}, Exclusion.MOBILE),
        ({"surveillance:type": "guard"}, Exclusion.TYPE_NOT_CAMERA),
        ({"surveillance": "indoor"}, Exclusion.AREA_INDOOR),
        ({"surveillance": "outdoor"}, Exclusion.AREA_OUTDOOR),
        ({"surveillance": "traffic"}, Exclusion.AREA_TRAFFIC),
    ],
)
def test_content_exclusion_default_policy(extra: dict[str, str], expected: Exclusion | None) -> None:
    assert content_exclusion(PUBLIC_CAMERA | extra, Policy()) == expected


def test_untyped_needs_camera_key() -> None:
    base = {"man_made": "surveillance", "surveillance": "public"}
    assert content_exclusion(base, Policy()) == Exclusion.UNTYPED
    assert content_exclusion(base | {"camera:mount": "pole"}, Policy()) is None


def test_area_policy_flags() -> None:
    outdoor = {"surveillance:type": "camera", "surveillance": "outdoor"}
    missing = {"surveillance:type": "camera"}
    indoor = {"surveillance:type": "camera", "surveillance": "indoor"}
    assert content_exclusion(outdoor, Policy(include_outdoor=True)) is None
    assert content_exclusion(missing, Policy(include_outdoor=True)) == Exclusion.AREA_MISSING
    assert content_exclusion(missing, Policy(include_unknown_area=True)) is None
    everything = Policy(include_outdoor=True, include_unknown_area=True)
    assert content_exclusion(indoor, everything) == Exclusion.AREA_INDOOR
    assert content_exclusion({"surveillance:type": "camera", "surveillance": "webcam"}, everything) == (
        Exclusion.AREA_WEBCAM
    )


def test_record_uses_allowlist_and_contract_values() -> None:
    tags = PUBLIC_CAMERA | {
        "surveillance:type": "ALPR",
        "surveillance:zone": "parking",
        "camera:mount": "pole",
        "camera:direction": "SO",
        "operator": "Beispiel GmbH",
        "name": "Kamera am Tor",
    }
    record, direction_class = to_record(node(tags, osm_id=101, lat=52.520008, lon=13.404954))
    assert record.id == "faab3856-544c-5312-862d-e1e04796bf41"
    assert record.status == ENUMS["camera_status"]["imported"]
    assert record.camera_type == ENUMS["camera_type"]["fixed"]
    assert record.mount_type == ENUMS["mount_type"]["pole"]
    assert record.zone == ENUMS["zone"]["parking"]
    assert record.area == ENUMS["area"]["public"]
    assert record.alpr == ENUMS["alpr"]["yes"]
    assert record.source_kind == ENUMS["source_kind"]["openstreetmap"]
    assert record.source_ref == "node/101"
    assert (record.source_version, record.source_updated_at) == (3, 1_760_000_000)
    assert (record.confirmation_count, record.last_confirmed_at) == (0, None)
    assert record.direction_degrees == 135.0 and direction_class is DirectionClass.CARDINAL
    assert "Beispiel" not in repr(record) and "Tor" not in repr(record)


def test_camera_without_alpr_has_unknown_alpr() -> None:
    record, _ = to_record(node(PUBLIC_CAMERA))
    assert record.alpr == ENUMS["alpr"]["unknown"]


def test_missing_metadata_becomes_null() -> None:
    raw = RawNode(osm_id=7, lat=52.5, lon=13.4, version=None, timestamp=None, tags=PUBLIC_CAMERA)
    record, _ = to_record(raw)
    assert record.source_version is None and record.source_updated_at is None


def test_classify_order_and_location_checks() -> None:
    small = Polygon.parse("t\n1\n13 52\n14 52\n14 53\n13 53\nEND\nEND\n")
    assert classify(node(PUBLIC_CAMERA), Policy(), small, set()).record is not None
    assert classify(node(PUBLIC_CAMERA, lon=21.0), Policy(), small, set()).exclusion == Exclusion.OUTSIDE_POLYGON
    assert classify(node(PUBLIC_CAMERA, lat=None, lon=None), Policy(), small, set()).exclusion == (
        Exclusion.INVALID_LOCATION
    )
    assert classify(node(PUBLIC_CAMERA, lat=float("nan")), Policy(), WORLD, set()).exclusion == (
        Exclusion.INVALID_LOCATION
    )
    assert classify(node(PUBLIC_CAMERA, osm_id=9), Policy(), small, {"node/9"}).exclusion == Exclusion.DENYLIST
    # Inhaltliche Ausschlüsse haben Vorrang vor Koordinatenprüfungen.
    indoor = PUBLIC_CAMERA | {"surveillance": "indoor"}
    assert classify(node(indoor, lon=21.0), Policy(), small, set()).exclusion == Exclusion.AREA_INDOOR


def test_enum_names_used_by_mapper_exist_in_contract() -> None:
    """Enum-Treue: Jeder Zielname der Mapping-Tabellen existiert in contracts/enums.json."""
    assert set(normalize._ZONE.values()) | {"unknown", "other"} <= set(ENUMS["zone"])
    assert set(normalize._CAMERA_TYPE.values()) | {"unknown"} <= set(ENUMS["camera_type"])
    assert set(normalize._MOUNT.values()) | {"unknown", "other"} <= set(ENUMS["mount_type"])
    assert set(normalize._AREA.values()) | {"unknown"} <= set(ENUMS["area"])
    assert {"yes", "unknown"} <= set(ENUMS["alpr"])
    assert "imported" in ENUMS["camera_status"] and "openstreetmap" in ENUMS["source_kind"]


def test_enum_numbers_come_from_contract(monkeypatch: pytest.MonkeyPatch) -> None:
    """Geänderte Zahlen in enums.json schlagen ohne Codeänderung auf die Datensätze durch."""
    from lbpipeline import contracts

    patched = {
        group: {name: value + 1000 for name, value in values.items()}
        for group, values in ENUMS.items()
        if not group.startswith("_")
    }
    monkeypatch.setattr(contracts, "enums", lambda: patched)
    record, _ = to_record(node(PUBLIC_CAMERA | {"surveillance:zone": "bank"}))
    assert record.zone == ENUMS["zone"]["bank"] + 1000
    assert record.status == ENUMS["camera_status"]["imported"] + 1000


def test_camera_type_alpr_counts_as_alpr() -> None:
    record, _ = to_record(node(PUBLIC_CAMERA | {"camera:type": "ALPR"}))
    assert record.alpr == ENUMS["alpr"]["yes"]
    assert record.camera_type == ENUMS["camera_type"]["fixed"]
