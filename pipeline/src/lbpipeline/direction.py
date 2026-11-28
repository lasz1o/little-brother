"""Blickrichtung aus `camera:direction` bzw. `direction`.

Nur eindeutige Angaben ergeben einen Winkel: eine Zahl oder eine Himmelsrichtung der 16er-Rose.
Bereiche, Listen, Vollkreise, relative Angaben und alles Unlesbare werden zu `None` (unbekannt),
niemals zu 0°.
"""

from __future__ import annotations

import math
import re
from enum import StrEnum


class DirectionClass(StrEnum):
    MISSING = "missing"
    NUMERIC = "numeric"
    CARDINAL = "cardinal"
    RANGE = "range"
    FULL_CIRCLE = "full_circle"
    LIST = "list"
    RELATIVE = "relative"
    INVALID = "invalid"


_CARDINALS = {
    name: index * 22.5
    for index, name in enumerate(
        ("N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW")
    )
}
_NUMBER_RE = re.compile(r"^[+-]?\d+(?:\.\d+)?$")
_RANGE_RE = re.compile(r"^(?P<start>[+-]?\d+(?:\.\d+)?|[A-Za-z]{1,3})\s*-\s*(?P<end>[+-]?\d+(?:\.\d+)?|[A-Za-z]{1,3})$")
_RELATIVE = {"forward", "backward", "both"}


def _normalize_degrees(value: float) -> float:
    degrees = value % 360.0
    # Winzige negative Werte runden bei `% 360` auf 360.0.
    return 0.0 if degrees >= 360.0 else degrees + 0.0


def _cardinal(token: str) -> float | None:
    # Deutsches „O“ (Ost) entspricht „E“; englische Kürzel enthalten kein „O“.
    return _CARDINALS.get(token.upper().replace("O", "E"))


def _single(token: str) -> tuple[float | None, DirectionClass]:
    if _NUMBER_RE.fullmatch(token):
        value = float(token)
        # Überlange Ziffernfolgen werden zu inf; `inf % 360` ergäbe NaN.
        if not math.isfinite(value):
            return None, DirectionClass.INVALID
        return _normalize_degrees(value), DirectionClass.NUMERIC
    degrees = _cardinal(token)
    if degrees is not None:
        return degrees, DirectionClass.CARDINAL
    if token.lower() in _RELATIVE:
        return None, DirectionClass.RELATIVE
    return None, DirectionClass.INVALID


def parse_direction(raw: str | None) -> tuple[float | None, DirectionClass]:
    """Winkel in [0, 360) oder `None`, dazu die Klasse für den Report."""
    if raw is None:
        return None, DirectionClass.MISSING
    value = raw.strip().replace("°", "").strip()
    if not value:
        return None, DirectionClass.INVALID
    if ";" in value:
        parts = [part.strip() for part in value.split(";") if part.strip()]
        if len(parts) != 1:
            return None, DirectionClass.LIST
        value = parts[0]
    degrees, kind = _single(value)
    if kind is not DirectionClass.INVALID:
        return degrees, kind
    match = _RANGE_RE.fullmatch(value)
    if match is None:
        return None, DirectionClass.INVALID
    start, start_kind = _single(match["start"])
    end, end_kind = _single(match["end"])
    if start is None or end is None:
        return None, DirectionClass.INVALID
    numeric = start_kind is DirectionClass.NUMERIC and end_kind is DirectionClass.NUMERIC
    if numeric and float(match["start"]) == 0 and float(match["end"]) in (359.0, 360.0):
        return None, DirectionClass.FULL_CIRCLE
    return None, DirectionClass.RANGE
