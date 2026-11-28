from __future__ import annotations

import base64
import json
import sqlite3
from dataclasses import replace
from pathlib import Path

import pytest

from lbpipeline.contracts import PACK_SCHEMA, PURPOSE_PACK_MANIFEST, contracts_dir, pack_schema_sql
from lbpipeline.normalize import CameraRecord, RawNode, to_record
from lbpipeline.packfile import (
    CAMERA_COLUMN_NAMES,
    compress_raw_deflate,
    manifest_payload,
    pack_meta,
    write_database,
)
from lbpipeline.signing import load_private_key, sign_envelope
from lbpipeline.verify import VerificationError, parse_manifest_payload, verify_directory

from .conftest import TEST_KEY_ID

FIXTURE_ENVELOPE = json.loads((contracts_dir() / "fixtures" / "pack" / "manifest.json").read_text(encoding="utf-8"))
FIXTURE_PAYLOAD = json.loads(base64.b64decode(FIXTURE_ENVELOPE["payload"]))
TAGS = {"man_made": "surveillance", "surveillance": "public", "surveillance:type": "camera"}


def test_fixture_payload_is_valid() -> None:
    manifest = parse_manifest_payload(json.dumps(FIXTURE_PAYLOAD).encode())
    assert (manifest.generation, manifest.created_at, manifest.path) == (1000, "2026-10-17T11:00:00Z", "DE-1000.lbpack")


@pytest.mark.parametrize(
    ("section", "key", "value"),
    [
        (None, "created_at", "2026-10-17T11:00:00Z\n"),  # `$` allein ließe das durch
        (None, "created_at", "2026-10-17T11:00:00.5Z"),
        (None, "created_at", "2026-10-17 11:00:00Z"),
        (None, "created_at", "2026-10-17T11:00:00+00:00"),
        ("source", "snapshot_at", "2026-10-16T20:21:02Z\n"),
        ("source", "snapshot_at", "٢٠٢٦-10-16T20:21:02Z"),  # nur ASCII-Ziffern
        ("pack", "path", "../DE-1000.lbpack"),
        ("pack", "path", "DE-1000.lbpack\n"),
        ("pack", "path", "packs/DE-1000.lbpack"),
        ("pack", "path", "DE..lbpack"),
        ("pack", "path", "DE-1000.sqlite"),
        ("pack", "sha256", "1F04D1B01AED1C6DF5AA53E7548220BC6083A82C928B61C7EDA703D46BE43BEF"),
        ("pack", "sha256", "1f04d1b01aed1c6df5aa53e7548220bc6083a82c928b61c7eda703d46be43be"),
        ("pack", "compressed_size", 0),
        ("pack", "compressed_size", 50 * 1024 * 1024 + 1),
        ("pack", "compressed_size", "1418"),
        ("pack", "uncompressed_size", 256 * 1024 * 1024 + 1),
        ("pack", "record_count", -1),
        ("pack", "record_count", 2_000_001),
        ("pack", "record_count", True),
        ("pack", "format", "sqlite3+zlib"),
        ("pack", "pack_schema", 0),
        ("pack", "pack_schema", PACK_SCHEMA + 1),
        (None, "manifest_version", 2),
        (None, "country", "AT"),
        (None, "generation", 0),
        (None, "generation", True),
    ],
)
def test_payload_validation_is_strict(section: str | None, key: str, value: object) -> None:
    document = json.loads(json.dumps(FIXTURE_PAYLOAD))
    (document if section is None else document[section])[key] = value
    with pytest.raises(VerificationError):
        parse_manifest_payload(json.dumps(document, ensure_ascii=False).encode())


@pytest.mark.parametrize("pack_schema", range(1, PACK_SCHEMA + 1))
def test_older_pack_schemas_stay_readable(pack_schema: int) -> None:
    """Wie die App liest die Pipeline 1 … aktuelles Schema (Vorgänger-Pack, pack-format-v1.md §8)."""
    document = json.loads(json.dumps(FIXTURE_PAYLOAD))
    document["pack"]["pack_schema"] = pack_schema
    assert parse_manifest_payload(json.dumps(document, ensure_ascii=False).encode()).pack_schema == pack_schema


def write_schema1_database(path: Path, records: list[CameraRecord], meta: dict[str, str]) -> None:
    """Altpack nach contracts/pack-schema-v1.sql (ohne `hint_policy`)."""
    columns = [name for name in CAMERA_COLUMN_NAMES if name != "hint_policy"]
    connection = sqlite3.connect(path)
    connection.executescript(pack_schema_sql(1))
    connection.execute("PRAGMA journal_mode = DELETE")
    with connection:
        for row_id, record in enumerate(records, start=1):
            values = dict(zip(CAMERA_COLUMN_NAMES, record.row(), strict=True))
            connection.execute(
                f"INSERT INTO camera (row_id, {', '.join(columns)}) VALUES ({', '.join(['?'] * (len(columns) + 1))})",
                (row_id, *(values[name] for name in columns)),
            )
            connection.execute(
                "INSERT INTO camera_rtree VALUES (?, ?, ?, ?, ?)",
                (row_id, record.latitude, record.latitude, record.longitude, record.longitude),
            )
        connection.executemany("INSERT INTO pack_meta (key, value) VALUES (?, ?)", sorted(meta.items()))
    connection.execute("VACUUM")
    connection.close()


def signed_directory(
    tmp_path: Path,
    key_file: Path,
    *,
    meta_changes: dict[str, str | None] | None = None,
    manifest_record_count: int | None = None,
    declared_uncompressed: int | None = None,
    wal: bool = False,
    database_schema: int = PACK_SCHEMA,
    declared_schema: int = PACK_SCHEMA,
) -> Path:
    """Baut einen kleinen, korrekt signierten Pack; die Parameter erzeugen gezielt Widersprüche."""
    directory = tmp_path / "pack"
    directory.mkdir()
    records = [
        to_record(RawNode(osm_id=node, lat=52.5, lon=13.4 + node / 1000, version=1, timestamp=1, tags=TAGS))[0]
        for node in (1, 2)
    ]
    meta = pack_meta(
        country="DE",
        generation=1000,
        created_at="2026-10-17T11:00:00Z",
        snapshot_at="2026-10-16T20:21:21Z",
        record_count=len(records),
    )
    meta["pack_schema"] = str(declared_schema)
    for name, value in (meta_changes or {}).items():
        if value is None:
            del meta[name]
        else:
            meta[name] = value
    database = tmp_path / "pack.sqlite"
    if database_schema == 1:
        write_schema1_database(database, records, meta)
    else:
        write_database(database, records, meta)
    if wal:
        connection = sqlite3.connect(database)
        connection.execute("PRAGMA journal_mode = WAL")
        connection.close()
    pack = compress_raw_deflate(database, directory / "DE-1000.lbpack")
    if declared_uncompressed is not None:
        pack = replace(pack, uncompressed_size=declared_uncompressed)
    payload = manifest_payload(
        country="DE",
        generation=1000,
        created_at="2026-10-17T11:00:00Z",
        snapshot_at="2026-10-16T20:21:21Z",
        pack=pack,
        record_count=len(records) if manifest_record_count is None else manifest_record_count,
    )
    if declared_schema != PACK_SCHEMA:
        document = json.loads(payload)
        document["pack"]["pack_schema"] = declared_schema
        payload = json.dumps(document, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    envelope = sign_envelope(load_private_key(key_file), TEST_KEY_ID, PURPOSE_PACK_MANIFEST, payload)
    (directory / "manifest.json").write_bytes(envelope)
    return directory


def test_signed_directory_passes(tmp_path: Path, key_file: Path, test_public_key: bytes) -> None:
    verified = verify_directory(signed_directory(tmp_path, key_file), test_public_key, expected_key_id=TEST_KEY_ID)
    assert verified.signature_checked and verified.manifest.record_count == 2


@pytest.mark.parametrize(
    ("changes", "message"),
    [
        ({"meta_changes": {"generation": "999"}}, "pack_meta passt nicht zum Manifest: generation"),
        ({"meta_changes": {"country_code": "AT"}}, "pack_meta passt nicht zum Manifest: country_code"),
        ({"meta_changes": {"license": None}}, "pack_meta ohne license"),
        ({"meta_changes": {"record_count": "3"}, "manifest_record_count": 3}, "camera enthält 2 statt 3"),
        ({"wal": True}, "Journalmodus"),
        ({"declared_uncompressed": 4096}, "entpackt größer als 4096"),
        ({"declared_uncompressed": 10 * 1024 * 1024}, "entpackte Größe passt nicht"),
        ({"database_schema": 1}, "camera ohne Spalte hint_policy"),
    ],
)
def test_database_contradictions_are_rejected(
    changes: dict, message: str, tmp_path: Path, key_file: Path, test_public_key: bytes
) -> None:
    directory = signed_directory(tmp_path, key_file, **changes)
    with pytest.raises(VerificationError, match=message):
        verify_directory(directory, test_public_key)


def test_schema1_pack_passes(tmp_path: Path, key_file: Path, test_public_key: bytes) -> None:
    directory = signed_directory(tmp_path, key_file, database_schema=1, declared_schema=1)
    verified = verify_directory(directory, test_public_key, expected_key_id=TEST_KEY_ID)
    assert verified.manifest.pack_schema == 1 and verified.manifest.record_count == 2


def test_pack_file_tampering_is_rejected(tmp_path: Path, key_file: Path, test_public_key: bytes) -> None:
    directory = signed_directory(tmp_path, key_file)
    pack = directory / "DE-1000.lbpack"
    data = bytearray(pack.read_bytes())
    data[len(data) // 2] ^= 0x01
    pack.write_bytes(bytes(data))
    with pytest.raises(VerificationError, match="SHA-256"):
        verify_directory(directory, test_public_key)
    pack.write_bytes(bytes(data) + b"\x00")
    with pytest.raises(VerificationError, match="Größe"):
        verify_directory(directory, test_public_key)
    pack.unlink()
    with pytest.raises(VerificationError, match="fehlt"):
        verify_directory(directory, test_public_key)
