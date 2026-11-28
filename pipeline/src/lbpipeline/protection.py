"""Schutzfilter mit Umgebungsbezug: Wohngebäude, militärische Bereiche, Nähe zu Blitzern.

Die Filter brauchen Geometrien aus OSM (Gebäude, Flächen, Blitzer). Eine Flächen-Assemblierung über
ganz Deutschland wäre teuer (Node-Location-Index für alle Nodes, ≈ 10 GB). Deshalb wird gezielt
gelesen, ausgehend von den Kamerakandidaten:

1. Getaggte Objekte (C++-Tagfilter): Blitzer, Enforcement-Relationen, Militärobjekte, Wohngebäude.
   Von Wohngebäude-Ways merkt sich die Pipeline nur ID und ersten Node, von allen anderen Ways die
   Node-Liste und von Relationen die Mitglieder.
2. Node-Durchlauf (ID-Filter): Koordinaten der ersten Gebäude-Nodes, der Militär-Ways und der
   Enforcement-Mitglieder. Ein Wohngebäude bleibt nur, wenn sein erster Node in einer Rasterzelle
   nahe einer Kamera liegt (Zellraster ≈ 200 m, Nachbarzellen eingeschlossen).
3. Way-Durchlauf (ID-Filter): Node-Listen der verbliebenen Gebäude und der Relationsmitglieder.
4. Node-Durchlauf (ID-Filter): deren Koordinaten.

Flächen werden nicht zu Ringen assembliert. Für den Punkt-in-Fläche-Test genügt die Gerade-Ungerade-
Regel über alle Kanten aller Ringe (äußere und innere zusammen), für den Abstand das Minimum über alle
Kanten. Abstände rechnen in einer lokalen äquidistanten Projektion um die Kamera; bei den hier
relevanten Entfernungen (≤ 100 m) ist der Fehler vernachlässigbar.
"""

from __future__ import annotations

import math
import re
from array import array
from collections import Counter, defaultdict
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field
from itertools import pairwise
from pathlib import Path

import osmium
import osmium.filter

# --- Regeln -----------------------------------------------------------------------------------------

#: Gebäudewerte, die (überwiegend) dem Wohnen dienen (OSM-Wiki „Key:building“, Abschnitt Accommodation).
#: Nicht enthalten: `hotel` (gewerblich), `dormitory` (meist Studierendenwerk), `barracks` (Militärfilter),
#: `hut`/`cabin` (häufig Schutz- oder Gartenhütten), `yes` (unbestimmt).
RESIDENTIAL_BUILDINGS = frozenset(
    {
        "house",
        "detached",
        "semidetached_house",
        "terrace",
        "residential",
        "apartments",
        "bungalow",
        "farm",
        "houseboat",
        "static_caravan",
    }
)

#: Eine Kamera gilt als „an oder in“ einem Wohngebäude, wenn sie innerhalb des Umrisses liegt, ein
#: Eckpunkt davon ist oder höchstens so weit vom Umriss entfernt ist. Gemessen: bis 2 m liegen
#: fast nur Wand-, Decken- und Klingelkameras (in OSM knapp vor die Fassade gesetzt), ab 2 m nehmen
#: Mast- und Laternenkameras auf dem Gehweg deutlich zu.
RESIDENTIAL_DISTANCE_M = 2.0

#: `operator:type`-Werte, die einen öffentlichen Betreiber belegen.
PUBLIC_OPERATOR_TYPES = frozenset({"public", "government", "municipal", "state", "federal"})

#: Betreibernamen von Behörden und Gebietskörperschaften (ohne Groß-/Kleinschreibung). Bewusst eng:
#: keine Unternehmen in öffentlicher Hand (Wohnungsbau-, Verkehrs-, Bahngesellschaften), weil deren
#: Kameras an Wohnhäusern die Bewohner genauso betreffen.
PUBLIC_OPERATOR_RE = re.compile(
    r"polizei|\bpolice\b|ministerium"
    r"|\b(?:bundesamt|landesamt|ordnungsamt|bezirksamt|landratsamt|stadtverwaltung|kreisverwaltung"
    r"|senatsverwaltung|staatsanwaltschaft)"
    # „Stadt Erfurt“, „Gemeinde …“, „Landkreis …“ – aber nicht „Stadt und Land“ oder „Stadt-Apotheke“.
    r"|^\s*(?:stadt|gemeinde|markt|landkreis|kreis|landeshauptstadt|hansestadt|freie und hansestadt"
    r"|freistaat|land)\s+(?!und\b)\w",
    re.IGNORECASE,
)

#: Puffer um militärische Flächen, Linien und Punkte (§ 109g StGB).
MILITARY_BUFFER_M = 100.0

#: Militärwerte, die keinen (aktiven) militärischen Bereich bezeichnen.
MILITARY_IGNORED_VALUES = frozenset({"no", "bombcrater"})

#: Historische, stillgelegte oder verfallene Objekte (v. a. Weltkriegsbunker, Schützengräben) sind keine
#: militärischen Einrichtungen im Sinne von § 109g StGB.
_HISTORIC_KEYS = ("historic", "ruins", "disused", "abandoned")

#: Kameras in diesem Umkreis um Blitzer bzw. Enforcement-Mitglieder lösen keine Hinweise aus.
ENFORCEMENT_RADIUS_M = 100.0

# --- Raster -----------------------------------------------------------------------------------------

#: Vorauswahl der Wohngebäude: Zellraster, Kamerazelle und ihre 8 Nachbarn. Kleinste Zellbreite in DE
#: (55° N): 0,003° · cos 55° · 111,3 km ≈ 190 m; so weit darf der erste Gebäude-Node mindestens
#: entfernt sein, ohne dass das Gebäude verloren geht.
_NEAR_CELL_LAT = 0.002
_NEAR_CELL_LON = 0.003

#: Zellgröße des Abfrageindex für Geometrien (Grad).
_INDEX_CELL = 0.01

_METERS_PER_DEGREE = 6_371_008.8 * math.pi / 180


@dataclass(frozen=True)
class ProtectionRules:
    residential_buildings: frozenset[str] = RESIDENTIAL_BUILDINGS
    residential_distance_m: float = RESIDENTIAL_DISTANCE_M
    military_buffer_m: float = MILITARY_BUFFER_M
    enforcement_radius_m: float = ENFORCEMENT_RADIUS_M

    def as_dict(self) -> dict[str, object]:
        return {
            "residential_buildings": sorted(self.residential_buildings),
            "residential_distance_m": self.residential_distance_m,
            "public_operator_types": sorted(PUBLIC_OPERATOR_TYPES),
            "military_buffer_m": self.military_buffer_m,
            "enforcement_radius_m": self.enforcement_radius_m,
        }


# --- Geometrie --------------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Shape:
    """Fläche (Gerade-Ungerade über alle Ringe), Linie oder Punkt in (lat, lon)."""

    kind: str
    #: Koordinatenfolgen; bei Flächen geschlossene Ringe, sonst Linien bzw. ein einzelner Punkt.
    parts: tuple[tuple[tuple[float, float], ...], ...]
    is_area: bool
    min_lat: float
    min_lon: float
    max_lat: float
    max_lon: float

    @classmethod
    def build(cls, kind: str, parts: Iterable[Sequence[tuple[float, float]]], is_area: bool) -> Shape | None:
        clean = tuple(tuple(part) for part in parts if part)
        if not clean:
            return None
        lats = [lat for part in clean for lat, _ in part]
        lons = [lon for part in clean for _, lon in part]
        return cls(kind, clean, is_area, min(lats), min(lons), max(lats), max(lons))

    def contains(self, lat: float, lon: float) -> bool:
        if not self.is_area or not (self.min_lat <= lat <= self.max_lat and self.min_lon <= lon <= self.max_lon):
            return False
        inside = False
        for part in self.parts:
            for (y1, x1), (y2, x2) in pairwise(part):
                if (y1 > lat) != (y2 > lat) and lon < x1 + (lat - y1) * (x2 - x1) / (y2 - y1):
                    inside = not inside
        return inside

    def distance_m(self, lat: float, lon: float) -> float:
        """Abstand zum Rand bzw. zur Linie/zum Punkt; 0 innerhalb einer Fläche."""
        if self.contains(lat, lon):
            return 0.0
        ky = _METERS_PER_DEGREE
        kx = _METERS_PER_DEGREE * math.cos(math.radians(lat))
        best = math.inf
        for part in self.parts:
            if len(part) == 1:
                (y, x) = part[0]
                best = min(best, math.hypot((x - lon) * kx, (y - lat) * ky))
                continue
            for (y1, x1), (y2, x2) in pairwise(part):
                best = min(best, _segment_distance((x1 - lon) * kx, (y1 - lat) * ky, (x2 - lon) * kx, (y2 - lat) * ky))
        return best


def _segment_distance(ax: float, ay: float, bx: float, by: float) -> float:
    """Abstand des Ursprungs zur Strecke A–B."""
    dx, dy = bx - ax, by - ay
    length2 = dx * dx + dy * dy
    t = 0.0 if length2 == 0 else max(0.0, min(1.0, -(ax * dx + ay * dy) / length2))
    return math.hypot(ax + t * dx, ay + t * dy)


def distance_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Haversine-Abstand in Metern (wie `GeoMath.distance` in der App)."""
    p1, p2 = math.radians(lat1), math.radians(lat2)
    h = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lon2 - lon1) / 2) ** 2
    return 2 * 6_371_008.8 * math.asin(min(1.0, math.sqrt(h)))


class GridIndex:
    """Einfacher Rasterindex: Ein Objekt steht in jeder Zelle, die sein (gepuffertes) Rechteck berührt."""

    def __init__(self, buffer_m: float) -> None:
        self._cells: defaultdict[tuple[int, int], list[Shape]] = defaultdict(list)
        self._buffer_lat = buffer_m / _METERS_PER_DEGREE
        self.size = 0

    def add(self, shape: Shape) -> None:
        # 1/cos(55,5°) ≈ 1,77: Längengradpuffer großzügig für ganz DE (und darüber hinaus bis 60° N: 2,0).
        buffer_lon = self._buffer_lat * 2.0
        for row in range(_cell(shape.min_lat - self._buffer_lat), _cell(shape.max_lat + self._buffer_lat) + 1):
            for column in range(_cell(shape.min_lon - buffer_lon), _cell(shape.max_lon + buffer_lon) + 1):
                self._cells[row, column].append(shape)
        self.size += 1

    def candidates(self, lat: float, lon: float) -> list[Shape]:
        return self._cells.get((_cell(lat), _cell(lon)), [])

    def nearest(self, lat: float, lon: float) -> tuple[Shape | None, float]:
        best: tuple[Shape | None, float] = (None, math.inf)
        for shape in self.candidates(lat, lon):
            distance = shape.distance_m(lat, lon)
            if distance < best[1]:
                best = (shape, distance)
        return best


def _cell(value: float) -> int:
    return math.floor(value / _INDEX_CELL)


def _near_cell(lat: float, lon: float) -> tuple[int, int]:
    return math.floor(lat / _NEAR_CELL_LAT), math.floor(lon / _NEAR_CELL_LON)


# --- Betreiber --------------------------------------------------------------------------------------


def has_public_operator(tags: dict[str, str]) -> bool:
    """Öffentlicher Betreiber laut `operator:type` oder Betreibername einer Behörde/Gebietskörperschaft."""
    types = {part.strip().lower() for part in tags.get("operator:type", "").split(";")}
    if types & PUBLIC_OPERATOR_TYPES:
        return True
    return bool(PUBLIC_OPERATOR_RE.search(tags.get("operator", "")))


# --- Sammeln ----------------------------------------------------------------------------------------


@dataclass
class Surroundings:
    rules: ProtectionRules
    residential: GridIndex
    military: GridIndex
    enforcement: GridIndex
    stats: dict[str, int] = field(default_factory=dict)


def _member_way_parts(relation: osmium.osm.Relation) -> list[int] | None:
    """Way-Mitglieder, die eine Fläche bilden; `None`, wenn die Relation keine Fläche ist."""
    kind = relation.tags.get("type")
    if kind in ("multipolygon", "boundary"):
        return [m.ref for m in relation.members if m.type == "w" and m.role in ("outer", "inner", "")]
    if kind == "building":
        return [m.ref for m in relation.members if m.type == "w" and m.role == "outline"]
    return None


def _military_kind(tags: osmium.osm.TagList) -> str | None:
    if any(tags.get(key, "no") != "no" for key in _HISTORIC_KEYS) or tags.get("building") == "ruins":
        return None
    value = tags.get("military")
    if value is not None and value.strip().lower() not in MILITARY_IGNORED_VALUES:
        return value.strip().lower() or "yes"
    if tags.get("landuse") == "military":
        return "landuse"
    return None


def collect_surroundings(
    path: Path,
    cameras: Sequence[tuple[float, float]],
    rules: ProtectionRules | None = None,
    extra_enforcement: Iterable[tuple[float, float]] = (),
) -> Surroundings:
    """Liest Wohngebäude nahe `cameras` (lat, lon), alle Militärobjekte und alle Blitzer aus `path`."""
    rules = rules or ProtectionRules()
    stats: Counter[str] = Counter()
    near_cells: set[tuple[int, int]] = set()
    for lat, lon in cameras:
        row, column = _near_cell(lat, lon)
        near_cells.update((row + dr, column + dc) for dr in (-1, 0, 1) for dc in (-1, 0, 1))

    enforcement_points: dict[int, tuple[float, float]] = {}
    enforcement_node_ids: set[int] = set()
    enforcement_relations: set[int] = set()
    military_points: dict[int, tuple[str, float, float]] = {}
    military_ways: dict[int, tuple[str, list[int]]] = {}
    military_relations: dict[int, tuple[str, list[int]]] = {}
    building_way_ids = array("q")
    building_first_refs = array("q")
    building_kinds: dict[int, str] = {}
    building_relations: dict[int, tuple[str, list[int]]] = {}

    # 1. Getaggte Objekte.
    tag_filter = osmium.filter.TagFilter(
        ("highway", "speed_camera"),
        ("landuse", "military"),
        ("type", "enforcement"),
        *(("building", value) for value in sorted(rules.residential_buildings)),
    )
    key_filter = osmium.filter.KeyFilter("military", "enforcement")
    for processor_filter in (tag_filter, key_filter):
        for obj in osmium.FileProcessor(str(path)).with_filter(processor_filter):
            tags = obj.tags
            military = _military_kind(tags)
            if obj.is_node():
                location = obj.location
                if not location.valid():
                    continue
                if tags.get("highway") == "speed_camera" or "enforcement" in tags:
                    enforcement_points[obj.id] = (location.lat, location.lon)
                if military is not None:
                    military_points[obj.id] = (military, location.lat, location.lon)
            elif obj.is_way():
                if military is not None:
                    military_ways[obj.id] = (military, [node.ref for node in obj.nodes])
                building = tags.get("building")
                if building in rules.residential_buildings and obj.id not in building_kinds and len(obj.nodes):
                    building_kinds[obj.id] = building
                    building_way_ids.append(obj.id)
                    building_first_refs.append(obj.nodes[0].ref)
            elif obj.is_relation():
                if tags.get("type") == "enforcement":
                    enforcement_node_ids.update(m.ref for m in obj.members if m.type == "n")
                    enforcement_relations.add(obj.id)
                    continue
                ways = _member_way_parts(obj)
                if ways is None:
                    continue
                if military is not None:
                    military_relations[obj.id] = (military, ways)
                building = tags.get("building")
                if building in rules.residential_buildings:
                    building_relations[obj.id] = (building, ways)
    # Beide Filter können dasselbe Objekt liefern (z. B. Enforcement-Relation mit `enforcement=*`).
    stats["enforcement_relations"] = len(enforcement_relations)

    # 2. Erste Gebäude-Nodes, Militär-Ways, Enforcement-Mitglieder.
    locations: dict[int, tuple[float, float]] = {}
    wanted = set(enforcement_node_ids)
    for _, refs in military_ways.values():
        wanted.update(refs)
    near_first_nodes: set[int] = set()
    first_ids = set(building_first_refs)
    if wanted or first_ids:
        id_filter = osmium.filter.IdFilter(wanted | first_ids)
        for node in osmium.FileProcessor(str(path), osmium.osm.NODE).with_filter(id_filter):
            location = node.location
            if not location.valid():
                continue
            lat, lon = location.lat, location.lon
            if node.id in wanted:
                locations[node.id] = (lat, lon)
            if node.id in first_ids and _near_cell(lat, lon) in near_cells:
                near_first_nodes.add(node.id)
    del first_ids

    selected_buildings = {
        way_id: building_kinds[way_id]
        for way_id, first in zip(building_way_ids, building_first_refs, strict=True)
        if first in near_first_nodes
    }
    stats["residential_buildings_tagged"] = len(building_way_ids) + len(building_relations)
    del building_way_ids, building_first_refs, building_kinds

    # 3. Node-Listen der ausgewählten Gebäude und aller Relationsmitglieder.
    way_refs: dict[int, list[int]] = {}
    member_ways = {ref for _, refs in building_relations.values() for ref in refs}
    member_ways.update(ref for _, refs in military_relations.values() for ref in refs)
    wanted_ways = (set(selected_buildings) | member_ways) - set(military_ways)
    if wanted_ways:
        id_filter = osmium.filter.IdFilter(wanted_ways)
        for way in osmium.FileProcessor(str(path), osmium.osm.WAY).with_filter(id_filter):
            way_refs[way.id] = [node.ref for node in way.nodes]
    for way_id, (_, refs) in military_ways.items():
        way_refs[way_id] = refs

    # 4. Koordinaten dazu.
    missing = {ref for refs in way_refs.values() for ref in refs} - locations.keys()
    if missing:
        id_filter = osmium.filter.IdFilter(missing)
        for node in osmium.FileProcessor(str(path), osmium.osm.NODE).with_filter(id_filter):
            if node.location.valid():
                locations[node.id] = (node.location.lat, node.location.lon)

    def coordinates(way_id: int) -> list[tuple[float, float]]:
        return [locations[ref] for ref in way_refs.get(way_id, ()) if ref in locations]

    def is_closed(way_id: int) -> bool:
        refs = way_refs.get(way_id, ())
        return len(refs) >= 4 and refs[0] == refs[-1]

    residential = GridIndex(rules.residential_distance_m)
    for way_id, kind in selected_buildings.items():
        shape = Shape.build(kind, [coordinates(way_id)], is_closed(way_id))
        if shape is not None:
            residential.add(shape)
    for kind, ways in building_relations.values():
        parts = [coordinates(way_id) for way_id in ways]
        # Nur Gebäude-Relationen in Kameranähe in den Index (Vorauswahl wie bei Ways).
        if any(_near_cell(lat, lon) in near_cells for part in parts for lat, lon in part[:1]):
            shape = Shape.build(kind, parts, is_area=True)
            if shape is not None:
                residential.add(shape)

    military = GridIndex(rules.military_buffer_m)
    for kind, lat, lon in military_points.values():
        shape = Shape.build(kind, [[(lat, lon)]], is_area=False)
        assert shape is not None
        military.add(shape)
    for way_id, (kind, _) in military_ways.items():
        shape = Shape.build(kind, [coordinates(way_id)], is_closed(way_id))
        if shape is not None:
            military.add(shape)
    for kind, ways in military_relations.values():
        shape = Shape.build(kind, [coordinates(way_id) for way_id in ways], is_area=True)
        if shape is not None:
            military.add(shape)

    enforcement = GridIndex(rules.enforcement_radius_m)
    enforcement_points.update((ref, locations[ref]) for ref in enforcement_node_ids if ref in locations)
    # Blitzer-Kameras aus dem Kameraextrakt sind meist schon über ihre Tags erfasst: nach Lage entdoppeln.
    for lat, lon in sorted({*enforcement_points.values(), *extra_enforcement}):
        shape = Shape.build("enforcement", [[(lat, lon)]], is_area=False)
        assert shape is not None
        enforcement.add(shape)

    stats["residential_buildings_near_cameras"] = residential.size
    stats["military_objects"] = military.size
    stats["enforcement_points"] = enforcement.size
    return Surroundings(rules, residential, military, enforcement, dict(sorted(stats.items())))


# --- Bewerten ---------------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Assessment:
    military: str | None
    residential: str | None
    public_operator: bool
    near_enforcement: bool

    @property
    def residential_private(self) -> bool:
        return self.residential is not None and not self.public_operator


def assess(lat: float, lon: float, tags: dict[str, str], surroundings: Surroundings) -> Assessment:
    rules = surroundings.rules
    military, military_distance = surroundings.military.nearest(lat, lon)
    building, building_distance = surroundings.residential.nearest(lat, lon)
    _, enforcement_distance = surroundings.enforcement.nearest(lat, lon)
    return Assessment(
        military=military.kind if military is not None and military_distance <= rules.military_buffer_m else None,
        residential=building.kind
        if building is not None and building_distance <= rules.residential_distance_m
        else None,
        public_operator=has_public_operator(tags),
        near_enforcement=enforcement_distance <= rules.enforcement_radius_m,
    )
