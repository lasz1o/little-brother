"""Kommandozeile `lbpipeline` (bzw. `python -m lbpipeline`).

Exit-Codes: 0 Erfolg, 1 Fehler (Eingabe, Schlüssel, Verifikation), 2 Aufruf, 3 Qualitätsgate angehalten.
"""

from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path

from lbpipeline.build import BuildError, BuildOptions, run_build
from lbpipeline.contracts import ContractsError
from lbpipeline.denylist import default_denylist_path
from lbpipeline.extract import SourceError, header_state, write_state
from lbpipeline.normalize import Policy
from lbpipeline.seed import export_seed
from lbpipeline.signing import (
    SigningKeyError,
    b64encode,
    generate_key_file,
    load_private_key,
    parse_public_key,
    public_key_bytes,
    swift_trust_snippet,
)
from lbpipeline.verify import VerificationError, verify_directory

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_HALTED = 3

log = logging.getLogger("lbpipeline")


def _keygen(args: argparse.Namespace) -> int:
    path, public_key = generate_key_file(args.key_id, args.out_dir)
    print(f"Privater Schlüssel: {path} (chmod 600, nie ins Repository)")
    print(f"Key-ID: {args.key_id}")
    print(f"Öffentlicher Schlüssel (Base64): {b64encode(public_key)}")
    print("\nSwift (LittleBrother/App/TrustedPackKeys.swift):")
    print(swift_trust_snippet(args.key_id, public_key))
    return EXIT_OK


def _pubkey(args: argparse.Namespace) -> int:
    public_key = public_key_bytes(load_private_key(args.key))
    print(b64encode(public_key))
    if args.key_id:
        print("\n" + swift_trust_snippet(args.key_id, public_key))
    return EXIT_OK


def _build(args: argparse.Namespace) -> int:
    options = BuildOptions(
        input=args.input,
        state=args.state,
        poly=args.poly,
        out=args.out,
        key=args.key,
        key_id=args.key_id,
        previous_pack=args.previous_pack,
        policy=Policy(include_outdoor=args.include_outdoor, include_unknown_area=args.include_unknown_area),
        # Ohne Angabe gilt die eingecheckte Denylist: Takedowns dürfen nie durch ein vergessenes Flag entfallen.
        denylist=args.denylist if args.denylist is not None else default_denylist_path(),
        accept_changes=args.accept_changes,
        generation=args.generation,
    )
    result = run_build(options)
    if not result.published:
        log.error("HALT – nichts veröffentlicht (%s). Gründe:", result.summary)
        for reason in result.halt_reasons:
            log.error("  %s", reason)
        log.error("Report: %s", result.report_path)
        return EXIT_HALTED
    log.info("Veröffentlicht: %s", result.summary)
    log.info("Report: %s", result.report_path)
    return EXIT_OK


def _verify(args: argparse.Namespace) -> int:
    verified = verify_directory(args.dir, parse_public_key(args.public_key), expected_key_id=args.key_id)
    manifest = verified.manifest
    print(
        f"OK: {manifest.country} Generation {manifest.generation}, {manifest.record_count} Datensätze, "
        f"Stand {manifest.snapshot_at}, Key-ID {verified.key_id}, SHA-256 {manifest.sha256}"
    )
    return EXIT_OK


def _export_seed(args: argparse.Namespace) -> int:
    public_key = parse_public_key(args.public_key) if args.public_key else None
    if public_key is None:
        log.warning("Ohne --public-key wird nur die Integrität geprüft, nicht die Signatur.")
    verified = export_seed(args.dir, args.to, public_key)
    print(f"Seed exportiert: {args.to} ({verified.manifest.path}, Generation {verified.manifest.generation})")
    return EXIT_OK


def _state(args: argparse.Namespace) -> int:
    try:
        state = header_state(args.input)
    except RuntimeError as error:
        raise SourceError(f"OSM-Datei nicht lesbar: {error}") from error
    if state is None:
        raise SourceError("Dateikopf enthält keinen Replikationszeitstempel")
    write_state(state, args.out)
    print(f"{args.out}: timestamp={state.timestamp} sequenceNumber={state.sequence_number}")
    return EXIT_OK


def _positive_int(value: str) -> int:
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("muss positiv sein")
    return number


def parser() -> argparse.ArgumentParser:
    root = argparse.ArgumentParser(prog="lbpipeline", description="LittleBrother-Datenpipeline")
    root.add_argument("-q", "--quiet", action="store_true", help="nur Warnungen und Fehler ausgeben")
    commands = root.add_subparsers(dest="command", required=True)

    keygen = commands.add_parser("keygen", help="Ed25519-Signierschlüssel erzeugen (außerhalb des Repos)")
    keygen.add_argument("--key-id", required=True)
    keygen.add_argument("--out-dir", required=True, type=Path)
    keygen.set_defaults(handler=_keygen)

    pubkey = commands.add_parser("pubkey", help="öffentlichen Schlüssel einer Schlüsseldatei ausgeben")
    pubkey.add_argument("--key", required=True, type=Path)
    pubkey.add_argument("--key-id", help="zusätzlich das Swift-Snippet für TrustedPackKeys ausgeben")
    pubkey.set_defaults(handler=_pubkey)

    build = commands.add_parser("build", help="Pack + signiertes Manifest + report.json bauen")
    build.add_argument("--input", required=True, type=Path, help="OSM-Datei (PBF)")
    build.add_argument("--state", required=True, type=Path, help="state.txt des Extrakts")
    build.add_argument("--poly", required=True, type=Path, help="Landespolygon im Osmosis-Polyformat")
    build.add_argument("--out", required=True, type=Path, help="Ausgabeverzeichnis (wird atomar ersetzt)")
    build.add_argument("--key", required=True, type=Path, help="Signierschlüssel (außerhalb des Repos)")
    build.add_argument("--key-id", required=True)
    build.add_argument("--previous-pack", type=Path, help="Ausgabeverzeichnis des zuletzt veröffentlichten Builds")
    build.add_argument("--include-outdoor", action="store_true", help="surveillance=outdoor aufnehmen")
    build.add_argument("--include-unknown-area", action="store_true", help="fehlendes surveillance=* aufnehmen")
    build.add_argument("--denylist", type=Path, help="Denylist-CSV (Standard: pipeline/config/denylist.csv)")
    build.add_argument("--accept-changes", action="store_true", help="Änderungsgates manuell freigeben")
    build.add_argument("--generation", type=_positive_int, help="Generation statt Unix-Sekunden des Builds")
    build.set_defaults(handler=_build)

    verify = commands.add_parser("verify", help="Ausgabeverzeichnis wie ein Client prüfen")
    verify.add_argument("--dir", required=True, type=Path)
    verify.add_argument("--public-key", required=True, help="Ed25519, 32 Byte roh, Base64")
    verify.add_argument("--key-id", help="erwartete Key-ID")
    verify.set_defaults(handler=_verify)

    seed = commands.add_parser("export-seed", help="Seed-Pack ins App-Bundle kopieren")
    seed.add_argument("--dir", required=True, type=Path)
    seed.add_argument("--to", required=True, type=Path)
    seed.add_argument("--public-key", help="Signatur vor dem Export prüfen (empfohlen)")
    seed.set_defaults(handler=_export_seed)

    state = commands.add_parser("state", help="state.txt aus dem PBF-Kopf schreiben (nach pyosmium-up-to-date)")
    state.add_argument("--input", required=True, type=Path)
    state.add_argument("--out", required=True, type=Path)
    state.set_defaults(handler=_state)
    return root


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    logging.basicConfig(level=logging.WARNING if args.quiet else logging.INFO, format="%(message)s", stream=sys.stderr)
    try:
        return args.handler(args)
    except (BuildError, ContractsError, SigningKeyError, VerificationError, SourceError) as error:
        log.error("Fehler: %s", error)
        return EXIT_ERROR
    except OSError as error:
        log.error("Fehler: %s", error)
        return EXIT_ERROR
