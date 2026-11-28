from __future__ import annotations

import base64
import json
import sqlite3
from dataclasses import replace
from pathlib import Path

import osmium
import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

from lbpipeline import build as build_module
from lbpipeline.build import BuildError, BuildOptions, halted_report_path, run_build
from lbpipeline.cli import main
from lbpipeline.contracts import camera_id, enums
from lbpipeline.normalize import Policy
from lbpipeline.packfile import decompress_bounded
from lbpipeline.seed import export_seed
from lbpipeline.verify import verify_directory

from .conftest import FIXTURES, TEST_KEY_ID

ENUMS = enums()


@pytest.fixture
def options(tmp_path: Path, key_file: Path) -> BuildOptions:
    return BuildOptions(
        input=FIXTURES / "cases.osm",
        state=FIXTURES / "state.txt",
        poly=FIXTURES / "world.poly",
        out=tmp_path / "out" / "DE",
        key=key_file,
        key_id=TEST_KEY_ID,
        generation=1000,
    )


def unpack(directory: Path, tmp_path: Path) -> Path:
    manifest = verify_directory(directory, None).manifest
    database = tmp_path / "check.sqlite"
    decompress_bounded(directory / manifest.path, database, manifest.uncompressed_size)
    return database


def rows_by_node(database: Path) -> dict[int, sqlite3.Row]:
    connection = sqlite3.connect(database)
    connection.row_factory = sqlite3.Row
    rows = connection.execute("SELECT * FROM camera").fetchall()
    connection.close()
    return {int(row["source_ref"].removeprefix("node/")): row for row in rows}


def test_build_publishes_verified_pack(options: BuildOptions, tmp_path: Path, test_public_key: bytes) -> None:
    result = run_build(options)
    assert result.published
    out = options.out
    assert sorted(path.name for path in out.iterdir()) == ["DE-1000.lbpack", "manifest.json", "report.json"]
    assert not any(path.name.startswith(".") for path in out.parent.iterdir())

    verified = verify_directory(out, test_public_key, expected_key_id=TEST_KEY_ID)
    manifest = verified.manifest
    assert (manifest.generation, manifest.record_count, manifest.snapshot_at) == (1000, 20, "2026-10-16T20:21:21Z")
    payload = base64.b64decode(json.loads((out / "manifest.json").read_text())["payload"])
    assert b" " not in payload.replace("© OpenStreetMap".encode(), b"")  # kompakt serialisiert
    assert list(json.loads(payload)) == ["manifest_version", "country", "generation", "created_at", "source", "pack"]

    database = unpack(out, tmp_path)
    raw = database.read_bytes()
    assert raw[18] == 1 and raw[19] == 1  # Journalmodus DELETE
    assert int.from_bytes(raw[16:18], "big") == 4096
    assert b"Beispiel GmbH" not in raw and b"Kamera 1" not in raw  # keine Freitext-Tags
    assert b"Mustermapper" not in raw and b"9876543" not in raw  # kein Nutzername, kein Changeset

    connection = sqlite3.connect(database)
    ids = [row[0] for row in connection.execute("SELECT id FROM camera ORDER BY row_id")]
    row_ids = [row[0] for row in connection.execute("SELECT row_id FROM camera ORDER BY row_id")]
    assert ids == sorted(ids) and row_ids == list(range(1, 21))
    assert connection.execute("SELECT COUNT(*) FROM camera_rtree").fetchone() == (20,)
    assert connection.execute("SELECT COUNT(*) FROM sqlite_stat1").fetchone()[0] > 0  # ANALYZE
    meta = dict(connection.execute("SELECT key, value FROM pack_meta"))
    connection.close()
    assert meta == {
        "pack_schema": "2",
        "country_code": "DE",
        "generation": "1000",
        "created_at": manifest.created_at,
        "source_snapshot_at": "2026-10-16T20:21:21Z",
        "record_count": "20",
        "license": "ODbL-1.0",
        "attribution": "© OpenStreetMap-Mitwirkende",
    }

    rows = rows_by_node(database)
    assert set(rows) == {1, 2, 3, 4, 13, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 30, 31, 33}
    assert rows[1]["id"] == camera_id(1)
    alpr = rows[2]
    assert (alpr["alpr"], alpr["camera_type"], alpr["zone"], alpr["direction_degrees"]) == (
        ENUMS["alpr"]["yes"],
        ENUMS["camera_type"]["fixed"],
        ENUMS["zone"]["traffic"],
        45.0,
    )
    assert rows[3]["direction_degrees"] == 67.5 and rows[3]["alpr"] == ENUMS["alpr"]["yes"]
    assert rows[4]["camera_type"] == ENUMS["camera_type"]["dome"]
    assert rows[24]["direction_degrees"] == 315.0
    assert rows[25]["direction_degrees"] == 135.0  # camera:direction vor direction
    for node in (19, 20, 21, 22, 23, 26):
        assert rows[node]["direction_degrees"] is None
    assert rows[27]["camera_type"] == ENUMS["camera_type"]["panning"]
    assert rows[27]["mount_type"] == ENUMS["mount_type"]["street_lamp"]
    assert rows[27]["zone"] == ENUMS["zone"]["parking"]
    assert rows[30]["zone"] == ENUMS["zone"]["traffic"] and rows[30]["mount_type"] == ENUMS["mount_type"]["other"]
    assert rows[1]["source_version"] == 2 and rows[1]["source_updated_at"] == 1767355200
    assert all(row["status"] == ENUMS["camera_status"]["imported"] for row in rows.values())
    assert all(row["last_confirmed_at"] is None and row["confirmation_count"] == 0 for row in rows.values())
    assert {row["area"] for row in rows.values()} == {ENUMS["area"]["public"]}  # Standardpolitik
    columns = {"status": "camera_status", "camera_type": "camera_type", "mount_type": "mount_type", "zone": "zone"}
    columns |= {"area": "area", "alpr": "alpr", "source_kind": "source_kind", "hint_policy": "hint_policy"}
    for column, group in columns.items():
        assert {row[column] for row in rows.values()} <= set(ENUMS[group].values()), column

    report = json.loads((out / "report.json").read_text())
    assert report["status"] == "published" and report["halt_reasons"] == []
    assert report["input"] == {"nodes": 33, "ways": 1, "relations": 1}
    assert report["exclusions"] == {
        "area_indoor": 1,
        "area_invalid_other": 1,
        "area_invalid_private": 1,
        "area_invalid_traffic": 1,
        "area_invalid_webcam": 1,
        "area_missing_policy": 1,
        "area_outdoor_policy": 1,
        "denylist": 0,
        "enforcement": 2,
        "invalid_location": 0,
        "military_area": 0,
        "mobile": 1,
        "outside_polygon": 0,
        "relation_not_published": 1,
        "residential_private": 0,
        "type_not_camera": 2,
        "untyped": 1,
        "way_not_published": 1,
    }
    assert sum(report["exclusions"].values()) - 2 == report["input"]["nodes"] - report["included"]["total"]
    # Blitzer (Node 15) und Enforcement-Node 16 liegen im Fixture mitten zwischen den Kameras: Wer im
    # 100-m-Umkreis liegt, bekommt hint_policy suppressed_near_enforcement (keine Hinweise), behält seine
    # OSM-Zone und bleibt im Pack (ADR 0001).
    assert report["protection"]["near_enforcement"] == {"included": 6, "hint_suppressed": 6}
    suppressed = ENUMS["hint_policy"]["suppressed_near_enforcement"]
    for node in (13, 19, 20, 21, 22, 23):
        assert rows[node]["hint_policy"] == suppressed, node
        assert rows[node]["zone"] == ENUMS["zone"]["unknown"], node  # ohne surveillance:zone
    assert {node for node, row in rows.items() if row["hint_policy"] != 0} == {13, 19, 20, 21, 22, 23}
    assert rows[1]["zone"] == ENUMS["zone"]["town"]  # ≈ 180 m vom Blitzer
    assert rows[1]["hint_policy"] == ENUMS["hint_policy"]["allowed"]
    assert report["included"]["hint_policy"] == {"allowed": 14, "suppressed_near_enforcement": 6}
    assert report["included"]["zone"]["traffic"] == 2  # nur echte OSM-Verkehrskameras (Nodes 2 und 30)
    assert report["included"]["total"] == 20
    assert report["included"]["alpr"] == {"unknown": 17, "yes": 3}
    assert report["included"]["direction_class"]["range"] == 2
    assert report["tag_distribution"]["surveillance:type"]["values"]["aplr"] == 1
    assert report["pack"]["sha256"] == manifest.sha256
    assert report["manifest"]["public_key"] == base64.b64encode(test_public_key).decode()
    assert report["policy"]["areas"] == ["public"]
    assert {gate["name"] for gate in report["gates"]} == {
        "location_quality",
        "records_present",
        "signature_roundtrip",
        "attribution",
        "record_roundtrip",
    }
    assert set(report["runtime_seconds"]) >= {"extract", "surroundings", "classify", "pack", "verify", "total"}


def test_policy_flags_widen_selection(options: BuildOptions) -> None:
    outdoor = run_build(replace(options, policy=Policy(include_outdoor=True)))
    assert outdoor.report["included"]["total"] == 21
    both = run_build(replace(options, policy=Policy(include_outdoor=True, include_unknown_area=True), generation=1001))
    assert both.report["included"]["total"] == 22
    assert both.report["policy"]["areas"] == ["public", "outdoor", "unknown"]


def test_location_gate_halts_without_publishing(options: BuildOptions) -> None:
    result = run_build(replace(options, poly=FIXTURES / "test.poly"))
    assert not result.published
    assert not options.out.exists()
    assert result.report_path == halted_report_path(options.out)
    assert [path.name for path in options.out.parent.iterdir()] == ["DE.halted-report.json"]
    report = json.loads(result.report_path.read_text())
    assert report["status"] == "halted"
    assert report["exclusions"]["outside_polygon"] == 2
    assert report["halt_reasons"][0].startswith("location_quality")


def test_invalid_coordinates_are_counted_and_halt(options: BuildOptions) -> None:
    result = run_build(replace(options, input=FIXTURES / "invalid_location.osm"))
    assert not result.published
    assert {reason: count for reason, count in result.report["exclusions"].items() if count} == {"invalid_location": 1}


def test_change_gate_against_previous_pack(options: BuildOptions, tmp_path: Path) -> None:
    assert run_build(options).published
    first_manifest = (options.out / "manifest.json").read_bytes()
    denylist = tmp_path / "denylist.csv"
    denylist.write_text("osm_ref,reason,date,review_date\nnode/1,Test,2026-10-17,2026-10-01\n", encoding="utf-8")
    changed = replace(options, previous_pack=options.out, denylist=denylist, generation=1001)

    halted = run_build(changed)
    assert not halted.published
    assert (options.out / "manifest.json").read_bytes() == first_manifest
    assert halted.report["comparison"]["removed"] == 1
    assert halted.report["halt_reasons"] == ["change_net: Nettoänderung 5.00% (Grenze 2%)"]

    accepted = run_build(replace(changed, accept_changes=True))
    assert accepted.published
    assert not halted_report_path(options.out).exists()
    gates = {gate["name"]: gate for gate in accepted.report["gates"]}
    assert gates["change_net"]["overridden"]
    assert accepted.report["denylist"] == {"file": "denylist.csv", "entries": 1, "matched": 1, "review_due": 1}
    assert accepted.report["warnings"] == ["Denylist: 1 Einträge mit fälligem Prüftermin"]
    assert verify_directory(options.out, None).manifest.generation == 1001
    assert sorted(path.name for path in options.out.iterdir()) == ["DE-1001.lbpack", "manifest.json", "report.json"]

    with pytest.raises(BuildError, match="nicht größer"):
        run_build(replace(changed, previous_pack=options.out, generation=1001))


def test_signature_failure_halts(options: BuildOptions, monkeypatch: pytest.MonkeyPatch) -> None:
    other_key = Ed25519PrivateKey.generate()
    original = build_module.sign_envelope
    monkeypatch.setattr(
        build_module,
        "sign_envelope",
        lambda _key, key_id, purpose, payload: original(other_key, key_id, purpose, payload),
    )
    result = run_build(options)
    assert not result.published and not options.out.exists()
    assert result.report["halt_reasons"][0].startswith("signature_roundtrip")


def test_record_roundtrip_failure_halts(options: BuildOptions, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(build_module, "read_rows", lambda _path: [])
    result = run_build(options)
    assert not result.published
    assert result.report["halt_reasons"] == ["record_roundtrip: Datensätze weichen ab"]


def test_state_must_match_pbf_header(options: BuildOptions, tmp_path: Path) -> None:
    pbf = tmp_path / "cases.osm.pbf"
    header = osmium.io.Header()
    header.set("osmosis_replication_timestamp", "2026-10-17T08:00:00Z")
    header.set("osmosis_replication_sequence_number", "4941")
    with osmium.SimpleWriter(str(pbf), header=header) as writer:
        for obj in osmium.FileProcessor(str(FIXTURES / "cases.osm")):
            writer.add(obj)
    with pytest.raises(BuildError, match="passt nicht zum Dateikopf"):
        run_build(replace(options, input=pbf))

    state = tmp_path / "state.txt"
    assert main(["-q", "state", "--input", str(pbf), "--out", str(state)]) == 0
    assert "timestamp=2026-10-17T08\\:00\\:00Z" in state.read_text()
    result = run_build(replace(options, input=pbf, state=state))
    assert result.published
    assert result.report["source"]["snapshot_at"] == "2026-10-17T08:00:00Z"
    assert result.report["source"]["state_sequence_number"] == 4941


def test_foreign_output_directory_is_not_replaced(options: BuildOptions) -> None:
    options.out.mkdir(parents=True)
    (options.out / "wichtig.txt").write_text("nicht löschen")
    with pytest.raises(BuildError, match="nicht leer"):
        run_build(options)
    assert (options.out / "wichtig.txt").exists()


def test_key_inside_repository_is_rejected(options: BuildOptions) -> None:
    from lbpipeline.contracts import repo_root

    with pytest.raises(BuildError, match="Repository"):
        run_build(replace(options, key=repo_root() / "pipeline" / "config" / "denylist.csv"))


def test_export_seed(options: BuildOptions, tmp_path: Path, test_public_key: bytes) -> None:
    run_build(options)
    target = tmp_path / "SeedPack"
    target.mkdir()
    (target / "DE-1.lbpack").write_bytes(b"alt")
    export_seed(options.out, target, test_public_key)
    assert sorted(path.name for path in target.iterdir()) == ["DE-1000.lbpack", "seed-DE.manifest.json"]
    assert (target / "seed-DE.manifest.json").read_bytes() == (options.out / "manifest.json").read_bytes()
    assert (target / "DE-1000.lbpack").read_bytes() == (options.out / "DE-1000.lbpack").read_bytes()


def test_cli_end_to_end(tmp_path: Path, key_file: Path, test_public_key: bytes, capsys: pytest.CaptureFixture) -> None:
    out = tmp_path / "cli" / "DE"
    common = ["--state", str(FIXTURES / "state.txt"), "--key", str(key_file), "--key-id", TEST_KEY_ID]
    public = base64.b64encode(test_public_key).decode()
    args = ["-q", "build", "--input", str(FIXTURES / "cases.osm"), "--out", str(out), "--generation", "1000", *common]
    assert main([*args, "--poly", str(FIXTURES / "test.poly")]) == 3
    assert main([*args, "--poly", str(FIXTURES / "world.poly")]) == 0
    assert main(["-q", "verify", "--dir", str(out), "--public-key", public, "--key-id", TEST_KEY_ID]) == 0
    assert "OK: DE Generation 1000, 20 Datensätze" in capsys.readouterr().out
    wrong = base64.b64encode(bytes(32)).decode()
    assert main(["-q", "verify", "--dir", str(out), "--public-key", wrong]) == 1
    seed_dir = tmp_path / "SeedPack"
    assert main(["-q", "export-seed", "--dir", str(out), "--to", str(seed_dir), "--public-key", public]) == 0
    assert main(["-q", "pubkey", "--key", str(key_file)]) == 0
    assert public in capsys.readouterr().out
    keys = tmp_path / "keys-new"
    assert main(["-q", "keygen", "--key-id", "lb-pack-cli", "--out-dir", str(keys)]) == 0
    assert "TrustStore(" in capsys.readouterr().out
    assert main(["-q", "keygen", "--key-id", "lb-pack-cli", "--out-dir", str(keys)]) == 1


@pytest.mark.parametrize("option", ["--poly", "--state", "--denylist"])
def test_cli_reports_unreadable_inputs_without_traceback(
    option: str, tmp_path: Path, key_file: Path, caplog: pytest.LogCaptureFixture
) -> None:
    broken = tmp_path / "kaputt.txt"
    broken.write_bytes(b"\xff\xfe kein UTF-8")
    args = {
        "--input": str(FIXTURES / "cases.osm"),
        "--state": str(FIXTURES / "state.txt"),
        "--poly": str(FIXTURES / "world.poly"),
        "--key": str(key_file),
        "--key-id": TEST_KEY_ID,
        "--out": str(tmp_path / "out" / "DE"),
    } | {option: str(broken)}
    assert main(["-q", "build", *(item for pair in args.items() for item in pair)]) == 1
    assert "kaputt.txt: keine UTF-8-Textdatei" in caplog.text
    assert not (tmp_path / "out" / "DE").exists()


def test_cli_build_applies_checked_in_denylist_by_default(
    tmp_path: Path, key_file: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from lbpipeline import cli
    from lbpipeline.denylist import default_denylist_path

    assert default_denylist_path() == FIXTURES.parents[1] / "config" / "denylist.csv"
    denylist = tmp_path / "denylist.csv"
    denylist.write_text("osm_ref,reason,date,review_date\nnode/1,Test,2026-10-17,\n", encoding="utf-8")
    monkeypatch.setattr(cli, "default_denylist_path", lambda: denylist)
    out = tmp_path / "out" / "DE"
    args = ["--input", str(FIXTURES / "cases.osm"), "--state", str(FIXTURES / "state.txt")]
    args += ["--poly", str(FIXTURES / "world.poly"), "--key", str(key_file), "--key-id", TEST_KEY_ID]
    assert main(["-q", "build", *args, "--out", str(out), "--generation", "1000"]) == 0
    report = json.loads((out / "report.json").read_text())
    assert report["denylist"]["matched"] == 1 and report["included"]["total"] == 19
