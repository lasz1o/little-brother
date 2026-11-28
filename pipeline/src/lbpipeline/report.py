"""Bausteine für `report.json`."""

from __future__ import annotations

import json
import sqlite3
import sys
from collections import Counter
from collections.abc import Iterable
from importlib.metadata import version as package_version
from pathlib import Path

import osmium.version

import lbpipeline
from lbpipeline.contracts import enum_names
from lbpipeline.direction import parse_direction
from lbpipeline.normalize import CameraRecord, RawNode, direction_value

REPORT_VERSION = 1
#: Häufigste Rohwerte je Tag; der Rest wird nur summiert (Freitext-Ausreißer bleiben aus dem Report).
TOP_VALUES = 50
DISTRIBUTION_TAGS = ("surveillance", "surveillance:type", "surveillance:zone", "camera:type", "camera:mount")


def distribution(values: Iterable[str | None]) -> dict[str, object]:
    counter = Counter(values)
    missing = counter.pop(None, 0)
    top = counter.most_common(TOP_VALUES)
    shown = sum(count for _, count in top)
    return {
        "missing": missing,
        "distinct": len(counter),
        "values": dict(top),
        "other_values_total": sum(counter.values()) - shown,
    }


def tag_distributions(nodes: list[RawNode]) -> dict[str, object]:
    result: dict[str, object] = {tag: distribution(node.tags.get(tag) for node in nodes) for tag in DISTRIBUTION_TAGS}
    sources = Counter(
        "camera:direction"
        if "camera:direction" in node.tags
        else "direction"
        if "direction" in node.tags
        else "missing"
        for node in nodes
    )
    result["direction_source"] = dict(sorted(sources.items()))
    classes = Counter(parse_direction(direction_value(node.tags))[1].value for node in nodes)
    result["direction_class"] = dict(sorted(classes.items()))
    return result


def included_counts(records: list[CameraRecord], direction_classes: Counter[str]) -> dict[str, object]:
    def by(group: str, values: Iterable[int]) -> dict[str, int]:
        names = enum_names(group)
        return dict(sorted(Counter(names.get(value, str(value)) for value in values).items()))

    return {
        "total": len(records),
        "area": by("area", (r.area for r in records)),
        "zone": by("zone", (r.zone for r in records)),
        "camera_type": by("camera_type", (r.camera_type for r in records)),
        "mount_type": by("mount_type", (r.mount_type for r in records)),
        "alpr": by("alpr", (r.alpr for r in records)),
        "hint_policy": by("hint_policy", (r.hint_policy for r in records)),
        "direction_class": dict(sorted(direction_classes.items())),
        "with_direction": sum(1 for r in records if r.direction_degrees is not None),
    }


def tool_versions() -> dict[str, str]:
    return {
        "lbpipeline": lbpipeline.__version__,
        "python": sys.version.split()[0],
        "pyosmium": osmium.version.pyosmium_release,
        "libosmium": osmium.version.libosmium_version,
        "cryptography": package_version("cryptography"),
        "sqlite": sqlite3.sqlite_version,
    }


def write_report(report: dict[str, object], path: Path) -> None:
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    temporary.replace(path)
