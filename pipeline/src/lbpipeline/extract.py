"""Liest Objekte mit `man_made=surveillance` aus einer OSM-Datei (PBF oder XML).

Nodes werden übernommen, Ways und Relations nur gezählt (keine erfundenen Flächenmittelpunkte).
Der Tagfilter läuft in libosmium (C++), Python sieht nur die Treffer.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path

import osmium

from lbpipeline.normalize import RawNode


class SourceError(ValueError):
    pass


@dataclass
class Extract:
    nodes: list[RawNode] = field(default_factory=list)
    ways: int = 0
    relations: int = 0


@dataclass(frozen=True)
class ReplicationState:
    timestamp: str
    sequence_number: int | None


_STATE_TS_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2}:\d{2})(?:\.\d+)?Z$", re.ASCII)


def _normalize_timestamp(value: str) -> str | None:
    match = _STATE_TS_RE.fullmatch(value.strip())
    return f"{match[1]}T{match[2]}Z" if match else None


def _sequence_number(value: str | None) -> int | None:
    # Nur ASCII-Ziffern: `"²".isdigit()` ist wahr, `int("²")` scheitert.
    return int(value) if value and value.isascii() and value.isdigit() else None


def read_state(path: Path) -> ReplicationState:
    """Liest eine Osmosis-`state.txt` (Java-Properties, `:` ggf. als `\\:` maskiert)."""
    values: dict[str, str] = {}
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        raise SourceError(f"{path.name}: keine UTF-8-Textdatei") from error
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith(("#", "!")) or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip().replace("\\:", ":").replace("\\=", "=")
    timestamp = _normalize_timestamp(values.get("timestamp", ""))
    if timestamp is None:
        raise SourceError(f"{path.name}: timestamp fehlt oder ist kein UTC-Zeitstempel")
    return ReplicationState(timestamp=timestamp, sequence_number=_sequence_number(values.get("sequenceNumber")))


def header_state(path: Path) -> ReplicationState | None:
    """Replikationsstand aus dem Dateikopf (von Geofabrik bzw. `pyosmium-up-to-date` gesetzt)."""
    with osmium.io.Reader(str(path), osmium.osm.NOTHING) as reader:
        header = reader.header()
    timestamp = _normalize_timestamp(header.get("osmosis_replication_timestamp", ""))
    if timestamp is None:
        return None
    sequence = header.get("osmosis_replication_sequence_number", "")
    return ReplicationState(timestamp=timestamp, sequence_number=_sequence_number(sequence))


def write_state(state: ReplicationState, path: Path) -> None:
    lines = ["# erzeugt von lbpipeline state aus dem PBF-Kopf"]
    if state.sequence_number is not None:
        lines.append(f"sequenceNumber={state.sequence_number}")
    lines.append("timestamp=" + state.timestamp.replace(":", "\\:"))
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text("\n".join(lines) + "\n", encoding="utf-8")
    temporary.replace(path)


def read_surveillance(path: Path) -> Extract:
    result = Extract()
    processor = osmium.FileProcessor(str(path)).with_filter(osmium.filter.TagFilter(("man_made", "surveillance")))
    for obj in processor:
        if obj.is_node():
            location = obj.location
            valid = location.valid()
            timestamp = int(obj.timestamp.timestamp()) if obj.timestamp else 0
            result.nodes.append(
                RawNode(
                    osm_id=obj.id,
                    lat=location.lat if valid else None,
                    lon=location.lon if valid else None,
                    version=obj.version or None,
                    timestamp=timestamp or None,
                    tags={tag.k: tag.v for tag in obj.tags},
                )
            )
        elif obj.is_way():
            result.ways += 1
        elif obj.is_relation():
            result.relations += 1
    return result
