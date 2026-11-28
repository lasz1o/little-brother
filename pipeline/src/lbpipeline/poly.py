"""Polygon im Osmosis-Polyformat (z. B. Geofabrik `germany.poly`) mit Punkt-in-Polygon-Test.

Format: Namenszeile, dann Abschnitte (Kopfzeile, Koordinatenzeilen „lon lat“, `END`), abschließend `END`.
Abschnitte, deren Kopfzeile mit `!` beginnt, sind Löcher. Wie bei Osmosis werden die Abschnitte in
Dateireihenfolge verrechnet: äußere Ringe werden hinzugefügt, Löcher abgezogen. Eine Exklave, die nach
ihrem umgebenden Loch folgt, gehört damit wieder zur Fläche.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from pathlib import Path


class PolyFormatError(ValueError):
    pass


class Ring:
    """Geschlossener Ring aus (lon, lat)-Punkten mit Breitenband-Index für schnelle Strahltests."""

    def __init__(self, points: tuple[tuple[float, float], ...], hole: bool) -> None:
        if len(points) < 3:
            raise PolyFormatError("Ring mit weniger als drei Punkten")
        self.points = points
        self.hole = hole
        lons = [p[0] for p in points]
        lats = [p[1] for p in points]
        self._min_lon, self._max_lon = min(lons), max(lons)
        self._min_lat, self._max_lat = min(lats), max(lats)
        edges = [(*points[i - 1], *points[i]) for i in range(len(points))]
        self._band_count = max(1, min(4096, len(edges) // 2))
        self._band_height = (self._max_lat - self._min_lat) / self._band_count or 1.0
        bands: list[list[tuple[float, float, float, float]]] = [[] for _ in range(self._band_count)]
        for edge in edges:
            for index in range(self._band(min(edge[1], edge[3])), self._band(max(edge[1], edge[3])) + 1):
                bands[index].append(edge)
        self._bands = tuple(tuple(band) for band in bands)

    def _band(self, lat: float) -> int:
        # Monoton in `lat`: Jede Kante, die die Breite `lat` schneidet, liegt im Band von `lat`.
        return min(self._band_count - 1, max(0, int((lat - self._min_lat) / self._band_height)))

    def contains(self, lon: float, lat: float) -> bool:
        if not (self._min_lon <= lon <= self._max_lon and self._min_lat <= lat <= self._max_lat):
            return False
        inside = False
        for x1, y1, x2, y2 in self._bands[self._band(lat)]:
            if (y1 > lat) != (y2 > lat):
                crossing = x1 + (lat - y1) * (x2 - x1) / (y2 - y1)
                if lon < crossing:
                    inside = not inside
        return inside


@dataclass(frozen=True)
class Polygon:
    name: str
    rings: tuple[Ring, ...]

    @classmethod
    def from_file(cls, path: Path) -> Polygon:
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError as error:
            raise PolyFormatError(f"{path.name}: keine UTF-8-Textdatei") from error
        return cls.parse(text)

    @classmethod
    def parse(cls, text: str) -> Polygon:
        lines = [(number, line.strip()) for number, line in enumerate(text.splitlines(), start=1)]
        lines = [(number, line) for number, line in lines if line]
        if not lines:
            raise PolyFormatError("leere Polygondatei")
        name = lines[0][1]
        rings: list[Ring] = []
        index = 1
        while index < len(lines):
            number, header = lines[index]
            if header == "END":
                if index != len(lines) - 1:
                    raise PolyFormatError(f"Zeile {number}: Inhalt nach abschließendem END")
                if not any(not ring.hole for ring in rings):
                    raise PolyFormatError("kein äußerer Ring")
                return cls(name=name, rings=tuple(rings))
            hole = header.startswith("!")
            points: list[tuple[float, float]] = []
            index += 1
            while True:
                if index >= len(lines):
                    raise PolyFormatError(f"Abschnitt ab Zeile {number} ohne END")
                coord_number, line = lines[index]
                index += 1
                if line == "END":
                    break
                parts = line.split()
                if len(parts) != 2:
                    raise PolyFormatError(f"Zeile {coord_number}: erwartet „lon lat“")
                try:
                    lon, lat = float(parts[0]), float(parts[1])
                except ValueError as error:
                    raise PolyFormatError(f"Zeile {coord_number}: keine Zahl") from error
                if not (math.isfinite(lon) and math.isfinite(lat) and -180 <= lon <= 180 and -90 <= lat <= 90):
                    raise PolyFormatError(f"Zeile {coord_number}: Koordinate außerhalb des Wertebereichs")
                points.append((lon, lat))
            if len(points) > 1 and points[0] == points[-1]:
                points.pop()
            try:
                rings.append(Ring(points=tuple(points), hole=hole))
            except PolyFormatError as error:
                raise PolyFormatError(f"Abschnitt ab Zeile {number}: {error}") from error
        raise PolyFormatError("abschließendes END fehlt")

    def contains(self, lon: float, lat: float) -> bool:
        # Für einen Punkt entscheidet der letzte Abschnitt, der ihn enthält (Osmosis: add/subtract).
        inside = False
        for ring in self.rings:
            if ring.contains(lon, lat):
                inside = not ring.hole
        return inside
