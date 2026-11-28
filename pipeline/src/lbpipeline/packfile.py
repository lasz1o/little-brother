"""Pack-Datei schreiben, komprimieren und lesen (contracts/pack-format-v1.md §3–§5)."""

from __future__ import annotations

import hashlib
import json
import sqlite3
import zlib
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from lbpipeline.contracts import (
    ATTRIBUTION,
    LICENSE,
    MANIFEST_VERSION,
    PACK_FORMAT,
    PACK_SCHEMA,
    SOURCE_NAME,
    pack_schema_sql,
)
from lbpipeline.normalize import CameraRecord

CHUNK = 1024 * 1024
#: Spalten von `camera` ohne `row_id`, in der Reihenfolge von `CameraRecord.row()` (Pack-Schema 2).
CAMERA_COLUMN_NAMES = (
    "id",
    "latitude",
    "longitude",
    "status",
    "camera_type",
    "mount_type",
    "zone",
    "area",
    "direction_degrees",
    "alpr",
    "source_kind",
    "source_ref",
    "source_version",
    "source_updated_at",
    "confirmation_count",
    "last_confirmed_at",
    "hint_policy",
)
CAMERA_COLUMNS = ", ".join(CAMERA_COLUMN_NAMES)
_PLACEHOLDERS = ", ".join(["?"] * (len(CAMERA_COLUMN_NAMES) + 1))  # + row_id


class PackFormatError(ValueError):
    pass


@dataclass(frozen=True)
class CompressedPack:
    path: Path
    sha256: str
    compressed_size: int
    uncompressed_size: int


def write_database(path: Path, records: Sequence[CameraRecord], meta: dict[str, str]) -> None:
    """Schreibt die SQLite-Datei: nach `id` sortiert, `row_id` fortlaufend ab 1, R-Tree befüllt."""
    ordered = sorted(records, key=lambda record: record.id)
    connection = sqlite3.connect(path)
    try:
        connection.executescript(pack_schema_sql())
        connection.execute("PRAGMA journal_mode = DELETE")
        with connection:
            connection.executemany(
                f"INSERT INTO camera (row_id, {CAMERA_COLUMNS}) VALUES ({_PLACEHOLDERS})",
                ((row_id, *record.row()) for row_id, record in enumerate(ordered, start=1)),
            )
            connection.executemany(
                "INSERT INTO camera_rtree (row_id, min_lat, max_lat, min_lon, max_lon) VALUES (?, ?, ?, ?, ?)",
                (
                    (row_id, record.latitude, record.latitude, record.longitude, record.longitude)
                    for row_id, record in enumerate(ordered, start=1)
                ),
            )
            connection.executemany("INSERT INTO pack_meta (key, value) VALUES (?, ?)", sorted(meta.items()))
        connection.execute("ANALYZE")
        connection.execute("VACUUM")
    finally:
        connection.close()


def compress_raw_deflate(source: Path, target: Path) -> CompressedPack:
    """Raw DEFLATE (RFC 1951, ohne Header), Stufe 9; SHA-256 über die komprimierten Bytes."""
    compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
    digest = hashlib.sha256()
    compressed = uncompressed = 0
    with source.open("rb") as reader, target.open("wb") as writer:
        while chunk := reader.read(CHUNK):
            uncompressed += len(chunk)
            block = compressor.compress(chunk)
            digest.update(block)
            writer.write(block)
            compressed += len(block)
        tail = compressor.flush()
        digest.update(tail)
        writer.write(tail)
        compressed += len(tail)
    return CompressedPack(target, digest.hexdigest(), compressed, uncompressed)


def decompress_bounded(source: Path, target: Path, max_bytes: int) -> int:
    """Entpackt raw DEFLATE und bricht ab, sobald mehr als `max_bytes` entstehen würden."""
    decompressor = zlib.decompressobj(-15)
    written = 0
    try:
        with source.open("rb") as reader, target.open("wb") as writer:
            while True:
                data = decompressor.unconsumed_tail or reader.read(CHUNK)
                if not data:
                    break
                block = decompressor.decompress(data, max_bytes - written + 1)
                written += len(block)
                if written > max_bytes:
                    raise PackFormatError(f"entpackt größer als {max_bytes} Byte")
                writer.write(block)
                if decompressor.eof:
                    break
            if not decompressor.eof:
                raise PackFormatError("DEFLATE-Strom unvollständig")
            if decompressor.unused_data or reader.read(1):
                raise PackFormatError("Daten nach dem Ende des DEFLATE-Stroms")
    except zlib.error as error:
        raise PackFormatError(f"DEFLATE-Strom defekt: {error}") from error
    return written


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as reader:
        while chunk := reader.read(CHUNK):
            digest.update(chunk)
    return digest.hexdigest()


def manifest_payload(
    *,
    country: str,
    generation: int,
    created_at: str,
    snapshot_at: str,
    pack: CompressedPack,
    record_count: int,
) -> bytes:
    """Kompakt serialisierte Manifest-Nutzlast; genau diese Bytes werden signiert."""
    payload = {
        "manifest_version": MANIFEST_VERSION,
        "country": country,
        "generation": generation,
        "created_at": created_at,
        "source": {
            "name": SOURCE_NAME,
            "snapshot_at": snapshot_at,
            "license": LICENSE,
            "attribution": ATTRIBUTION,
            "snapshot_url": None,
        },
        "pack": {
            "path": pack.path.name,
            "format": PACK_FORMAT,
            "pack_schema": PACK_SCHEMA,
            "sha256": pack.sha256,
            "compressed_size": pack.compressed_size,
            "uncompressed_size": pack.uncompressed_size,
            "record_count": record_count,
        },
    }
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def pack_meta(*, country: str, generation: int, created_at: str, snapshot_at: str, record_count: int) -> dict[str, str]:
    return {
        "pack_schema": str(PACK_SCHEMA),
        "country_code": country,
        "generation": str(generation),
        "created_at": created_at,
        "source_snapshot_at": snapshot_at,
        "record_count": str(record_count),
        "license": LICENSE,
        "attribution": ATTRIBUTION,
    }


def open_readonly(path: Path) -> sqlite3.Connection:
    connection = sqlite3.connect(f"{path.resolve().as_uri()}?mode=ro", uri=True)
    connection.execute("PRAGMA trusted_schema = OFF")
    return connection


def read_rows(path: Path) -> list[tuple[object, ...]]:
    connection = open_readonly(path)
    try:
        return connection.execute(f"SELECT row_id, {CAMERA_COLUMNS} FROM camera ORDER BY row_id").fetchall()
    finally:
        connection.close()


def read_ids(path: Path) -> set[str]:
    connection = open_readonly(path)
    try:
        return {row[0] for row in connection.execute("SELECT id FROM camera")}
    finally:
        connection.close()
