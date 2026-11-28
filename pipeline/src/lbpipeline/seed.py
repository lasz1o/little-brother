"""Seed-Export ins App-Bundle (`seed-<country>.manifest.json` + Pack-Datei, contracts/pack-format-v1.md §1)."""

from __future__ import annotations

import shutil
from pathlib import Path

from lbpipeline.verify import MANIFEST_NAME, VerifiedPack, verify_directory


def seed_manifest_name(country: str) -> str:
    return f"seed-{country}.manifest.json"


def _copy_atomic(source: Path, target: Path) -> None:
    temporary = target.with_name(f".{target.name}.tmp")
    shutil.copyfile(source, temporary)
    temporary.replace(target)


def export_seed(directory: Path, target: Path, public_key: bytes | None) -> VerifiedPack:
    """Prüft OUTDIR, kopiert Pack und danach das Manifest, entfernt alte Packs und prüft das Ziel erneut."""
    verified = verify_directory(directory, public_key)
    manifest = verified.manifest
    target.mkdir(parents=True, exist_ok=True)
    _copy_atomic(directory / manifest.path, target / manifest.path)
    _copy_atomic(directory / MANIFEST_NAME, target / seed_manifest_name(manifest.country))
    for stale in target.glob("*.lbpack"):
        if stale.name != manifest.path:
            stale.unlink()
    verify_directory(target, public_key, manifest_name=seed_manifest_name(manifest.country))
    return verified
