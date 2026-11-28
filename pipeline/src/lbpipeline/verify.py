"""Prüfung eines Ausgabeverzeichnisses in der Reihenfolge des Clients (contracts/pack-format-v1.md §5)."""

from __future__ import annotations

import re
import sqlite3
import tempfile
from dataclasses import dataclass
from pathlib import Path

from lbpipeline.contracts import (
    COUNTRY,
    MANIFEST_VERSION,
    MAX_COMPRESSED_BYTES,
    MAX_RECORDS,
    MAX_UNCOMPRESSED_BYTES,
    OLDEST_READABLE_PACK_SCHEMA,
    PACK_FORMAT,
    PACK_META_KEYS,
    PACK_PATH_RE,
    PACK_SCHEMA,
    PURPOSE_PACK_MANIFEST,
    TIMESTAMP_RE,
)
from lbpipeline.packfile import CAMERA_COLUMN_NAMES, PackFormatError, decompress_bounded, open_readonly, sha256_file
from lbpipeline.signing import EnvelopeError, loads_strict, open_envelope

MANIFEST_NAME = "manifest.json"
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
#: Spalten, die erst mit einem Pack-Schema hinzukamen (pack-format-v1.md §8).
_COLUMNS_SINCE = {"hint_policy": 2}


def required_camera_columns(pack_schema: int) -> set[str]:
    """Spalten von `camera`, die ein Pack dieses Schemas haben muss (ohne `row_id`)."""
    return {name for name in CAMERA_COLUMN_NAMES if _COLUMNS_SINCE.get(name, 1) <= pack_schema}


class VerificationError(ValueError):
    pass


@dataclass(frozen=True)
class Manifest:
    country: str
    generation: int
    created_at: str
    snapshot_at: str
    license: str
    attribution: str
    path: str
    pack_schema: int
    sha256: str
    compressed_size: int
    uncompressed_size: int
    record_count: int


@dataclass(frozen=True)
class VerifiedPack:
    key_id: str
    manifest: Manifest
    signature_checked: bool
    #: Entpackte SQLite-Datei, nur wenn `keep_database_in` angegeben war.
    database: Path | None


def _int(container: dict[str, object], key: str, *, minimum: int, maximum: int) -> int:
    value = container.get(key)
    if not isinstance(value, int) or isinstance(value, bool) or not minimum <= value <= maximum:
        raise VerificationError(f"{key} fehlt oder liegt außerhalb [{minimum}, {maximum}]")
    return value


def _str(container: dict[str, object], key: str, pattern: re.Pattern[str] | None = None) -> str:
    value = container.get(key)
    if not isinstance(value, str) or not value.strip() or (pattern is not None and not pattern.fullmatch(value)):
        raise VerificationError(f"{key} fehlt oder ist ungültig")
    return value


def _object(container: dict[str, object], key: str) -> dict[str, object]:
    value = container.get(key)
    if not isinstance(value, dict):
        raise VerificationError(f"{key} fehlt oder ist kein Objekt")
    return value


def parse_manifest_payload(payload: bytes, expected_country: str = COUNTRY) -> Manifest:
    try:
        document = loads_strict(payload, "Nutzlast")
    except EnvelopeError as error:
        raise VerificationError(str(error)) from error
    if not isinstance(document, dict):
        raise VerificationError("Nutzlast ist kein JSON-Objekt")
    version = document.get("manifest_version")
    if not isinstance(version, int) or isinstance(version, bool) or version != MANIFEST_VERSION:
        raise VerificationError("nicht unterstützte manifest_version")
    if document.get("country") != expected_country:
        raise VerificationError(f"Land ist nicht {expected_country}")
    source = _object(document, "source")
    pack = _object(document, "pack")
    pack_schema = _int(pack, "pack_schema", minimum=1, maximum=2**31)
    # Wie die App: ältere Schemata bleiben lesbar (Vorgänger-Pack, Seed-Export; pack-format-v1.md §8).
    if not OLDEST_READABLE_PACK_SCHEMA <= pack_schema <= PACK_SCHEMA:
        raise VerificationError(f"nicht unterstütztes pack_schema {pack_schema}")
    if pack.get("format") != PACK_FORMAT:
        raise VerificationError("nicht unterstütztes Packformat")
    path = _str(pack, "path", PACK_PATH_RE)
    if ".." in path:
        raise VerificationError("ungültiger Pack-Pfad")
    snapshot_url = source.get("snapshot_url")
    if snapshot_url is not None and not isinstance(snapshot_url, str):
        raise VerificationError("snapshot_url ist ungültig")
    return Manifest(
        country=expected_country,
        generation=_int(document, "generation", minimum=1, maximum=2**63 - 1),
        created_at=_str(document, "created_at", TIMESTAMP_RE),
        snapshot_at=_str(source, "snapshot_at", TIMESTAMP_RE),
        license=_str(source, "license"),
        attribution=_str(source, "attribution"),
        path=path,
        pack_schema=pack_schema,
        sha256=_str(pack, "sha256", _SHA256_RE),
        compressed_size=_int(pack, "compressed_size", minimum=1, maximum=MAX_COMPRESSED_BYTES),
        uncompressed_size=_int(pack, "uncompressed_size", minimum=1, maximum=MAX_UNCOMPRESSED_BYTES),
        record_count=_int(pack, "record_count", minimum=0, maximum=MAX_RECORDS),
    )


def check_database(path: Path, manifest: Manifest) -> None:
    """SQLite-Struktur, `quick_check`, `pack_meta` gegen Manifest, Datensatz- und R-Tree-Zahl."""
    with path.open("rb") as reader:
        header = reader.read(100)
    if len(header) < 100 or not header.startswith(b"SQLite format 3\x00"):
        raise VerificationError("keine SQLite-Datei")
    if header[18] != 1 or header[19] != 1:
        raise VerificationError("Datenbank nicht im Journalmodus DELETE (WAL ist schreibgeschützt nicht lesbar)")
    try:
        connection = open_readonly(path)
    except sqlite3.Error as error:
        raise VerificationError(f"Datenbank nicht lesbar: {error}") from error
    try:
        result = connection.execute("PRAGMA quick_check").fetchall()
        if result != [("ok",)]:
            raise VerificationError("PRAGMA quick_check meldet Fehler")
        meta = dict(connection.execute("SELECT key, value FROM pack_meta").fetchall())
        missing = [key for key in PACK_META_KEYS if not str(meta.get(key, "")).strip()]
        if missing:
            raise VerificationError(f"pack_meta ohne {', '.join(missing)}")
        expected = {
            "pack_schema": str(manifest.pack_schema),
            "country_code": manifest.country,
            "generation": str(manifest.generation),
            "record_count": str(manifest.record_count),
            "created_at": manifest.created_at,
            "source_snapshot_at": manifest.snapshot_at,
            "license": manifest.license,
            "attribution": manifest.attribution,
        }
        mismatched = [key for key, value in expected.items() if meta[key] != value]
        if mismatched:
            raise VerificationError(f"pack_meta passt nicht zum Manifest: {', '.join(mismatched)}")
        columns = {row[1] for row in connection.execute("PRAGMA table_info(camera)")}
        missing_columns = sorted(required_camera_columns(manifest.pack_schema) - columns)
        if missing_columns:
            raise VerificationError(f"camera ohne Spalte {', '.join(missing_columns)}")
        if "hint_policy" in columns:
            (untyped,) = connection.execute(
                "SELECT COUNT(*) FROM camera WHERE typeof(hint_policy) <> 'integer'"
            ).fetchone()
            if untyped:
                raise VerificationError(f"hint_policy ist bei {untyped} Kameras keine Ganzzahl")
        (count,) = connection.execute("SELECT COUNT(*) FROM camera").fetchone()
        if count != manifest.record_count:
            raise VerificationError(f"camera enthält {count} statt {manifest.record_count} Datensätze")
        (indexed,) = connection.execute(
            "SELECT COUNT(*) FROM camera c JOIN camera_rtree r ON r.row_id = c.row_id "
            "WHERE r.min_lat <= c.latitude AND r.max_lat >= c.latitude "
            "AND r.min_lon <= c.longitude AND r.max_lon >= c.longitude"
        ).fetchone()
        (rtree_rows,) = connection.execute("SELECT COUNT(*) FROM camera_rtree").fetchone()
        if indexed != count or rtree_rows != count:
            raise VerificationError("camera_rtree deckt die Kameras nicht genau ab")
        for (camera_id,) in connection.execute("SELECT id FROM camera"):
            if not isinstance(camera_id, str) or not _UUID_RE.fullmatch(camera_id):
                raise VerificationError("Kamera-ID ist keine kanonische UUID in Kleinschreibung")
    except sqlite3.Error as error:
        raise VerificationError(f"Datenbankfehler: {error}") from error
    finally:
        connection.close()


def verify_directory(
    directory: Path,
    public_key: bytes | None,
    *,
    expected_key_id: str | None = None,
    expected_country: str = COUNTRY,
    keep_database_in: Path | None = None,
    manifest_name: str = MANIFEST_NAME,
) -> VerifiedPack:
    """Prüft Manifest und Pack. Ohne `public_key` nur Integrität, keine Signatur."""
    try:
        envelope = (directory / manifest_name).read_bytes()
    except OSError as error:
        raise VerificationError(f"{manifest_name} nicht lesbar: {error.strerror}") from error
    try:
        key_id, payload = open_envelope(envelope, PURPOSE_PACK_MANIFEST, public_key, expected_key_id)
    except EnvelopeError as error:
        raise VerificationError(f"Umschlag: {error}") from error
    manifest = parse_manifest_payload(payload, expected_country)

    pack_path = directory / manifest.path
    if not pack_path.is_file():
        raise VerificationError(f"Pack-Datei {manifest.path} fehlt")
    if pack_path.stat().st_size != manifest.compressed_size:
        raise VerificationError("Größe der Pack-Datei passt nicht zu compressed_size")
    if sha256_file(pack_path) != manifest.sha256:
        raise VerificationError("SHA-256 der Pack-Datei passt nicht")

    with tempfile.TemporaryDirectory(prefix="lbverify-") as scratch:
        target_dir = keep_database_in or Path(scratch)
        database = target_dir / (Path(manifest.path).stem + ".sqlite")
        try:
            size = decompress_bounded(pack_path, database, min(manifest.uncompressed_size, MAX_UNCOMPRESSED_BYTES))
        except PackFormatError as error:
            raise VerificationError(f"Entpacken: {error}") from error
        if size != manifest.uncompressed_size:
            raise VerificationError("entpackte Größe passt nicht zu uncompressed_size")
        check_database(database, manifest)
    return VerifiedPack(
        key_id=key_id,
        manifest=manifest,
        signature_checked=public_key is not None,
        database=database if keep_database_in else None,
    )
