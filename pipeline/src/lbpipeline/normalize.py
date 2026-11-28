"""Publikationsfilter und Normalisierung von OSM-Nodes zu Pack-Datensätzen.

Übernommen werden nur Allowlist-Tags. Jeder Ausschluss hat genau einen Grund, geprüft in fester
Reihenfolge: Blitzer/Enforcement → mobile Anlagen → Typ → Bereich → Koordinate → Polygon → Denylist →
militärischer Bereich → Wohngebäude ohne öffentlichen Betreiber. Die beiden letzten Schutzfilter und die
Hinweissperre nahe Blitzern brauchen die Umgebung (`lbpipeline.protection`). Die Hinweissperre
setzt `hint_policy` (Pack-Schema 2, ADR 0001); `zone` behält immer den OSM-Wert.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, replace
from enum import StrEnum

from lbpipeline.contracts import camera_id, enum_value
from lbpipeline.direction import DirectionClass, parse_direction
from lbpipeline.poly import Polygon
from lbpipeline.protection import Assessment, Surroundings, assess


class Exclusion(StrEnum):
    WAY = "way_not_published"
    RELATION = "relation_not_published"
    ENFORCEMENT = "enforcement"
    MOBILE = "mobile"
    TYPE_NOT_CAMERA = "type_not_camera"
    UNTYPED = "untyped"
    AREA_INDOOR = "area_indoor"
    AREA_OUTDOOR = "area_outdoor_policy"
    AREA_MISSING = "area_missing_policy"
    AREA_TRAFFIC = "area_invalid_traffic"
    AREA_WEBCAM = "area_invalid_webcam"
    AREA_PRIVATE = "area_invalid_private"
    AREA_OTHER = "area_invalid_other"
    INVALID_LOCATION = "invalid_location"
    OUTSIDE_POLYGON = "outside_polygon"
    DENYLIST = "denylist"
    MILITARY = "military_area"
    RESIDENTIAL_PRIVATE = "residential_private"


#: Ausschlüsse, die im Koordinaten-Qualitätsgate zählen.
LOCATION_EXCLUSIONS = frozenset({Exclusion.INVALID_LOCATION, Exclusion.OUTSIDE_POLYGON})


@dataclass(frozen=True)
class Policy:
    """Bereichspolitik. Standard: nur `surveillance=public`."""

    include_outdoor: bool = False
    include_unknown_area: bool = False


@dataclass(frozen=True, slots=True)
class RawNode:
    osm_id: int
    lat: float | None
    lon: float | None
    version: int | None
    timestamp: int | None
    tags: dict[str, str]


@dataclass(frozen=True, slots=True)
class CameraRecord:
    """Eine Zeile der Tabelle `camera` (ohne `row_id`, die beim Schreiben vergeben wird)."""

    id: str
    latitude: float
    longitude: float
    status: int
    camera_type: int
    mount_type: int
    zone: int
    area: int
    direction_degrees: float | None
    alpr: int
    source_kind: int
    source_ref: str
    source_version: int | None
    source_updated_at: int | None
    confirmation_count: int = 0
    last_confirmed_at: int | None = None
    #: `enums.json` → `hint_policy`; 0 (`allowed`) ist der einzige Wert, der Hinweise zulässt.
    hint_policy: int = 0

    def row(self) -> tuple[object, ...]:
        return (
            self.id,
            self.latitude,
            self.longitude,
            self.status,
            self.camera_type,
            self.mount_type,
            self.zone,
            self.area,
            self.direction_degrees,
            self.alpr,
            self.source_kind,
            self.source_ref,
            self.source_version,
            self.source_updated_at,
            self.confirmation_count,
            self.last_confirmed_at,
            self.hint_policy,
        )


@dataclass(frozen=True, slots=True)
class Outcome:
    record: CameraRecord | None
    exclusion: Exclusion | None
    direction_class: DirectionClass | None = None
    #: Umgebungsbewertung, sofern die Schutzfilter gelaufen sind (Zählwerte für den Report).
    assessment: Assessment | None = None
    #: Hinweis erst durch die Blitzernähe gesperrt: weder Zone `traffic` noch ALPR sperrten ihn schon.
    hint_suppressed: bool = False


ALPR_TYPES = frozenset({"alpr", "aplr", "ampr"})

_AREA = {"public": "public", "outdoor": "outdoor", "indoor": "indoor"}
_AREA_INVALID = {"traffic": Exclusion.AREA_TRAFFIC, "webcam": Exclusion.AREA_WEBCAM, "private": Exclusion.AREA_PRIVATE}
_ZONE = {
    "town": "town",
    "parking": "parking",
    "parking_entrance": "parking",
    "traffic": "traffic",
    "shop": "shop",
    "bank": "bank",
    "building": "building",
    "entrance": "building",
}
_CAMERA_TYPE = {"fixed": "fixed", "static": "fixed", "dome": "dome", "panning": "panning", "ptz": "panning"}
_MOUNT = {
    "wall": "wall",
    "pole": "pole",
    "ceiling": "ceiling",
    "street_lamp": "street_lamp",
    "streetlamp": "street_lamp",
    "street_light": "street_lamp",
}


def _clean(value: str | None) -> str | None:
    if value is None:
        return None
    value = value.strip().lower()
    return value or None


def _split(value: str | None) -> list[str]:
    return [part.strip().lower() for part in (value or "").split(";") if part.strip()]


@dataclass(frozen=True, slots=True)
class SurveillanceType:
    is_camera: bool
    is_alpr: bool


def surveillance_type(tags: dict[str, str]) -> SurveillanceType | None:
    """Kamera-/ALPR-Einordnung oder `None`, wenn `surveillance:type` fehlt."""
    parts = _split(tags.get("surveillance:type"))
    if not parts:
        return None
    is_alpr = any(part in ALPR_TYPES for part in parts)
    return SurveillanceType(is_camera=is_alpr or "camera" in parts, is_alpr=is_alpr)


def area_name(tags: dict[str, str]) -> str | Exclusion:
    """`surveillance=*` als Enum-Name (`unknown` bei fehlendem Wert) oder Ausschluss bei Fehlwerten."""
    value = _clean(tags.get("surveillance"))
    if value is None:
        return "unknown"
    if value in _AREA:
        return _AREA[value]
    return _AREA_INVALID.get(value, Exclusion.AREA_OTHER)


def zone_name(tags: dict[str, str]) -> str:
    """`surveillance:zone`; bei Listen gewinnt `traffic` (nie hinweisfähig), sonst nur ein eindeutiger Wert."""
    parts = _split(tags.get("surveillance:zone"))
    if not parts:
        return "unknown"
    mapped = {_ZONE.get(part, "other") for part in parts}
    if "traffic" in mapped:
        return "traffic"
    return mapped.pop() if len(mapped) == 1 else "other"


def camera_type_name(tags: dict[str, str], is_alpr: bool) -> str:
    value = _clean(tags.get("camera:type"))
    if value is None or value in ALPR_TYPES:
        # ALPR impliziert laut OSM-Wiki camera:type=fixed; camera:type=ALPR ist eine Fehlschreibung.
        return "fixed" if is_alpr or value in ALPR_TYPES else "unknown"
    return _CAMERA_TYPE.get(value, "unknown")


def is_alpr_camera(tags: dict[str, str]) -> bool:
    """ALPR über `surveillance:type` oder die Fehlschreibung `camera:type=ALPR` (konservativ, § 23 StVO)."""
    kind = surveillance_type(tags)
    return (kind is not None and kind.is_alpr) or _clean(tags.get("camera:type")) in ALPR_TYPES


def mount_name(tags: dict[str, str]) -> str:
    value = _clean(tags.get("camera:mount"))
    if value is None:
        return "unknown"
    return _MOUNT.get(value, "other")


def direction_value(tags: dict[str, str]) -> str | None:
    return tags.get("camera:direction", tags.get("direction"))


def is_enforcement(tags: dict[str, str]) -> bool:
    if _clean(tags.get("highway")) == "speed_camera":
        return True
    return any(key == "enforcement" or key.startswith("enforcement:") for key in tags)


def is_mobile(tags: dict[str, str]) -> bool:
    return _clean(tags.get("camera:type")) == "mobile" or _clean(tags.get("mobile")) == "yes"


def content_exclusion(tags: dict[str, str], policy: Policy) -> Exclusion | None:
    """Ausschlussgrund aus den Tags allein, oder `None` für einen Kandidaten."""
    if is_enforcement(tags):
        return Exclusion.ENFORCEMENT
    if is_mobile(tags):
        return Exclusion.MOBILE
    kind = surveillance_type(tags)
    if kind is None:
        if not any(key.startswith("camera:") for key in tags):
            return Exclusion.UNTYPED
    elif not kind.is_camera:
        return Exclusion.TYPE_NOT_CAMERA
    area = area_name(tags)
    if isinstance(area, Exclusion):
        return area
    if area == "indoor":
        return Exclusion.AREA_INDOOR
    if area == "outdoor" and not policy.include_outdoor:
        return Exclusion.AREA_OUTDOOR
    if area == "unknown" and not policy.include_unknown_area:
        return Exclusion.AREA_MISSING
    return None


def valid_location(lat: float | None, lon: float | None) -> bool:
    return (
        lat is not None
        and lon is not None
        and math.isfinite(lat)
        and math.isfinite(lon)
        and -90 <= lat <= 90
        and -180 <= lon <= 180
    )


def to_record(node: RawNode) -> tuple[CameraRecord, DirectionClass]:
    """Normalisiert einen Kandidaten (Inhaltsfilter und Koordinate bereits geprüft)."""
    assert node.lat is not None and node.lon is not None
    tags = node.tags
    is_alpr = is_alpr_camera(tags)
    area = area_name(tags)
    assert isinstance(area, str)
    degrees, direction_class = parse_direction(direction_value(tags))
    record = CameraRecord(
        id=camera_id(node.osm_id),
        latitude=round(node.lat, 7),
        longitude=round(node.lon, 7),
        status=enum_value("camera_status", "imported"),
        camera_type=enum_value("camera_type", camera_type_name(tags, is_alpr)),
        mount_type=enum_value("mount_type", mount_name(tags)),
        zone=enum_value("zone", zone_name(tags)),
        area=enum_value("area", area),
        direction_degrees=degrees,
        # OSM kennt kein verlässliches „kein ALPR“; ohne ALPR-Typ bleibt der Wert unbekannt.
        alpr=enum_value("alpr", "yes" if is_alpr else "unknown"),
        source_kind=enum_value("source_kind", "openstreetmap"),
        source_ref=f"node/{node.osm_id}",
        source_version=node.version if node.version and node.version > 0 else None,
        source_updated_at=node.timestamp if node.timestamp and node.timestamp > 0 else None,
        hint_policy=enum_value("hint_policy", "allowed"),
    )
    return record, direction_class


def classify(
    node: RawNode,
    policy: Policy,
    polygon: Polygon,
    denylist: frozenset[str] | set[str],
    surroundings: Surroundings | None = None,
) -> Outcome:
    exclusion = content_exclusion(node.tags, policy)
    if exclusion is not None:
        return Outcome(None, exclusion)
    if not valid_location(node.lat, node.lon):
        return Outcome(None, Exclusion.INVALID_LOCATION)
    assert node.lat is not None and node.lon is not None
    if not polygon.contains(node.lon, node.lat):
        return Outcome(None, Exclusion.OUTSIDE_POLYGON)
    if f"node/{node.osm_id}" in denylist:
        return Outcome(None, Exclusion.DENYLIST)
    assessment = assess(node.lat, node.lon, node.tags, surroundings) if surroundings is not None else None
    if assessment is not None and assessment.military is not None:
        return Outcome(None, Exclusion.MILITARY, assessment=assessment)
    if assessment is not None and assessment.residential_private:
        return Outcome(None, Exclusion.RESIDENTIAL_PRIVATE, assessment=assessment)
    record, direction_class = to_record(node)
    hint_suppressed = False
    if assessment is not None and assessment.near_enforcement:
        # Eigener Ausschlussgrund (WarningPolicy.nearSpeedEnforcement), zusätzlich zu Zone `traffic` und
        # ALPR. Die Zone bleibt der OSM-Wert; die Kamera bleibt auf Karte und Liste.
        hint_suppressed = record.zone != enum_value("zone", "traffic") and record.alpr != enum_value("alpr", "yes")
        record = replace(record, hint_policy=enum_value("hint_policy", "suppressed_near_enforcement"))
    return Outcome(record, None, direction_class, assessment, hint_suppressed)
