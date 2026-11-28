"""Denylist für Takedowns (`pipeline/config/denylist.csv`).

CSV mit Kopfzeile `osm_ref,reason,date,review_date`; Zeilen mit `#` sind Kommentare.
Fehlerhafte Einträge brechen den Build ab, damit kein Takedown stillschweigend verloren geht.
"""

from __future__ import annotations

import csv
import re
from dataclasses import dataclass
from datetime import date
from pathlib import Path

from lbpipeline.contracts import repo_root

HEADER = ("osm_ref", "reason", "date", "review_date")
_REF_RE = re.compile(r"^(node|way|relation)/[1-9]\d*$")


class DenylistError(ValueError):
    pass


@dataclass(frozen=True)
class DenylistEntry:
    osm_ref: str
    reason: str
    added: date
    review_date: date | None


def default_denylist_path() -> Path:
    """Die eingecheckte Denylist; die CLI wendet sie an, solange `--denylist` nichts anderes angibt."""
    return repo_root() / "pipeline" / "config" / "denylist.csv"


def _parse_date(value: str, line: int, column: str) -> date:
    try:
        return date.fromisoformat(value)
    except ValueError as error:
        raise DenylistError(f"Zeile {line}: {column} ist kein Datum (JJJJ-MM-TT)") from error


def load_denylist(path: Path) -> dict[str, DenylistEntry]:
    entries: dict[str, DenylistEntry] = {}
    rows: list[tuple[int, str]] = []
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        raise DenylistError(f"{path.name}: keine UTF-8-Textdatei") from error
    for number, line in enumerate(text.splitlines(), start=1):
        if line.strip() and not line.lstrip().startswith("#"):
            rows.append((number, line))
    if not rows:
        raise DenylistError("Kopfzeile fehlt")
    header_line, header = rows[0]
    if tuple(column.strip() for column in next(csv.reader([header]))) != HEADER:
        raise DenylistError(f"Zeile {header_line}: Kopfzeile muss {','.join(HEADER)} lauten")
    for number, line in rows[1:]:
        fields = [value.strip() for value in next(csv.reader([line]))]
        if len(fields) != len(HEADER):
            raise DenylistError(f"Zeile {number}: erwartet {len(HEADER)} Spalten")
        osm_ref, reason, added, review = fields
        if not _REF_RE.fullmatch(osm_ref):
            raise DenylistError(f"Zeile {number}: osm_ref muss z. B. node/123 lauten")
        if not reason:
            raise DenylistError(f"Zeile {number}: Grund fehlt")
        if osm_ref in entries:
            raise DenylistError(f"Zeile {number}: {osm_ref} doppelt")
        entries[osm_ref] = DenylistEntry(
            osm_ref=osm_ref,
            reason=reason,
            added=_parse_date(added, number, "date"),
            review_date=_parse_date(review, number, "review_date") if review else None,
        )
    return entries
