"""Zugriff auf `contracts/` – die gemeinsame Wahrheit für Pipeline und App.

Enum-Zahlen werden ausschließlich aus `contracts/enums.json` gelesen und hier nie dupliziert.
"""

from __future__ import annotations

import json
import os
import re
import uuid
from functools import cache
from pathlib import Path

CONTRACTS_ENV = "LBPIPELINE_CONTRACTS_DIR"

# Formatkonstanten aus contracts/pack-format-v1.md
COUNTRY = "DE"
MANIFEST_VERSION = 1
#: Schema, das die Pipeline schreibt. Gelesen und geprüft werden 1 … PACK_SCHEMA (pack-format-v1.md §8).
PACK_SCHEMA = 2
OLDEST_READABLE_PACK_SCHEMA = 1
PACK_FORMAT = "sqlite3+deflate-raw"
ENVELOPE_FORMAT = "lb-signed-envelope"
ENVELOPE_VERSION = 1
PURPOSE_PACK_MANIFEST = "pack-manifest"
SIGNATURE_DOMAIN = b"LBSIG1"
SOURCE_NAME = "OpenStreetMap"
LICENSE = "ODbL-1.0"
ATTRIBUTION = "© OpenStreetMap-Mitwirkende"
CAMERA_ID_NAMESPACE = uuid.UUID("56fd9733-30d7-4375-a2dc-2cc9cba5c104")

# Client-Grenzen (§5); die Pipeline hält sie ebenfalls ein, damit kein Pack entsteht, den die App ablehnt.
MAX_ENVELOPE_BYTES = 64 * 1024
MAX_COMPRESSED_BYTES = 50 * 1024 * 1024
MAX_UNCOMPRESSED_BYTES = 256 * 1024 * 1024
MAX_RECORDS = 2_000_000

# Muster immer mit `fullmatch` prüfen: `$` allein ließe ein abschließendes "\n" zu.
TIMESTAMP_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$", re.ASCII)
PACK_PATH_RE = re.compile(r"^[A-Za-z0-9._-]+\.lbpack$")

PACK_META_KEYS = (
    "pack_schema",
    "country_code",
    "generation",
    "created_at",
    "source_snapshot_at",
    "record_count",
    "license",
    "attribution",
)


class ContractsError(RuntimeError):
    """`contracts/` fehlt oder ist unvollständig."""


@cache
def contracts_dir() -> Path:
    override = os.environ.get(CONTRACTS_ENV)
    if override:
        path = Path(override).expanduser().resolve()
        if not (path / "enums.json").is_file():
            raise ContractsError(f"{CONTRACTS_ENV} zeigt nicht auf ein contracts-Verzeichnis: {path}")
        return path
    for parent in Path(__file__).resolve().parents:
        candidate = parent / "contracts"
        if (candidate / "enums.json").is_file() and (candidate / f"pack-schema-v{PACK_SCHEMA}.sql").is_file():
            return candidate
    raise ContractsError(f"contracts/ nicht gefunden; {CONTRACTS_ENV} setzen")


def repo_root() -> Path:
    return contracts_dir().parent


@cache
def enums() -> dict[str, dict[str, int]]:
    data = json.loads((contracts_dir() / "enums.json").read_text(encoding="utf-8"))
    return {group: values for group, values in data.items() if not group.startswith("_")}


def enum_value(group: str, name: str) -> int:
    try:
        return enums()[group][name]
    except KeyError as error:
        raise ContractsError(f"Enum {group}.{name} fehlt in contracts/enums.json") from error


@cache
def enum_names(group: str) -> dict[int, str]:
    return {value: name for name, value in enums()[group].items()}


def pack_schema_sql(version: int = PACK_SCHEMA) -> str:
    """SQL eines Pack-Schemas; ohne Angabe das aktuelle, das die Pipeline schreibt."""
    return (contracts_dir() / f"pack-schema-v{version}.sql").read_text(encoding="utf-8")


def camera_id(osm_node_id: int) -> str:
    """Öffentliche Kamera-ID: UUIDv5 aus `osm:node:<id>`, kanonisch kleingeschrieben (§6)."""
    return str(uuid.uuid5(CAMERA_ID_NAMESPACE, f"osm:node:{osm_node_id}"))


def pack_file_name(country: str, generation: int) -> str:
    return f"{country}-{generation}.lbpack"
