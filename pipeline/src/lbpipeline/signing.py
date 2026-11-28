"""Ed25519-Schlüssel und signierter Umschlag (contracts/pack-format-v1.md §2, §7).

Signiert wird `"LBSIG1" || 0x00 || purpose || 0x00 || payload_bytes`, nie das Umschlag-JSON.
Signierschlüssel liegen nie im Repository.
"""

from __future__ import annotations

import base64
import binascii
import json
import os
import re
import stat
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

from lbpipeline.contracts import (
    ENVELOPE_FORMAT,
    ENVELOPE_VERSION,
    MAX_ENVELOPE_BYTES,
    SIGNATURE_DOMAIN,
    repo_root,
)

KEY_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")


class SigningKeyError(ValueError):
    """Schlüsseldatei fehlt, ist ungeschützt oder ungültig."""


class EnvelopeError(ValueError):
    """Umschlag ungültig oder Signatur falsch."""


def b64encode(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def b64decode_strict(value: str, what: str) -> bytes:
    try:
        return base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError) as error:
        raise EnvelopeError(f"{what} ist kein gültiges Base64") from error


def signing_message(purpose: str, payload: bytes) -> bytes:
    return SIGNATURE_DOMAIN + b"\x00" + purpose.encode("utf-8") + b"\x00" + payload


def public_key_bytes(private_key: Ed25519PrivateKey) -> bytes:
    return private_key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def parse_public_key(value: str) -> bytes:
    try:
        raw = base64.b64decode(value.strip(), validate=True)
    except (binascii.Error, ValueError) as error:
        raise SigningKeyError("öffentlicher Schlüssel ist kein gültiges Base64") from error
    if len(raw) != 32:
        raise SigningKeyError("öffentlicher Schlüssel muss 32 Byte (Ed25519, roh) haben")
    return raw


def validate_key_id(key_id: str) -> str:
    if not KEY_ID_RE.fullmatch(key_id):
        raise SigningKeyError("Key-ID darf nur A–Z, a–z, 0–9, '.', '_' und '-' enthalten (max. 64 Zeichen)")
    return key_id


def is_inside_repository(path: Path) -> bool:
    """True, wenn `path` in diesem Repository oder in irgendeinem Git-Arbeitsverzeichnis liegt."""
    resolved = path.expanduser().resolve()
    if resolved.is_relative_to(repo_root().resolve()):
        return True
    return any((parent / ".git").exists() for parent in (resolved, *resolved.parents))


def load_private_key(path: Path) -> Ed25519PrivateKey:
    """Lädt einen 32-Byte-Ed25519-Seed (Base64-Text oder roh). Verlangt Dateirechte 600."""
    path = path.expanduser()
    if is_inside_repository(path):
        raise SigningKeyError("Signierschlüssel dürfen nicht im Repository liegen")
    try:
        info = path.stat()
        content = path.read_bytes()
    except OSError as error:
        raise SigningKeyError(f"Schlüsseldatei nicht lesbar: {error.strerror}") from error
    if info.st_mode & (stat.S_IRWXG | stat.S_IRWXO):
        raise SigningKeyError("Schlüsseldatei ist für Gruppe/andere zugänglich; chmod 600 setzen")
    seed: bytes | None = None
    try:
        decoded = base64.b64decode(content.strip(), validate=True)
        if len(decoded) == 32:
            seed = decoded
    except binascii.Error, ValueError:
        pass
    if seed is None and len(content) == 32:
        seed = content
    if seed is None:
        raise SigningKeyError("Schlüsseldatei enthält keinen 32-Byte-Ed25519-Seed")
    return Ed25519PrivateKey.from_private_bytes(seed)


def generate_key_file(key_id: str, out_dir: Path) -> tuple[Path, bytes]:
    """Erzeugt `<out_dir>/<key_id>.key` (Base64-Seed, chmod 600). Überschreibt nie."""
    validate_key_id(key_id)
    out_dir = out_dir.expanduser().resolve()
    if is_inside_repository(out_dir):
        raise SigningKeyError(
            "Zielverzeichnis liegt in einem Repository; Schlüssel gehören nach ~/.config/littlebrother/keys"
        )
    out_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = out_dir / f"{key_id}.key"
    private_key = Ed25519PrivateKey.generate()
    seed = private_key.private_bytes(
        serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption()
    )
    try:
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError as error:
        raise SigningKeyError(f"{path} existiert bereits und wird nicht überschrieben") from error
    with os.fdopen(descriptor, "w", encoding="ascii") as handle:
        os.fchmod(handle.fileno(), 0o600)
        handle.write(b64encode(seed) + "\n")
    return path, public_key_bytes(private_key)


def swift_trust_snippet(key_id: str, public_key: bytes) -> str:
    return (
        "static let trustStore = TrustStore(\n"
        "    trustedKeys: [\n"
        f'        "{key_id}": Data(base64Encoded: "{b64encode(public_key)}")!,\n'
        "    ],\n"
        "    revokedKeyIDs: []\n"
        ")"
    )


def sign_envelope(private_key: Ed25519PrivateKey, key_id: str, purpose: str, payload: bytes) -> bytes:
    """Serialisierter Umschlag (UTF-8-JSON) um die exakten Nutzlast-Bytes."""
    envelope = {
        "format": ENVELOPE_FORMAT,
        "version": ENVELOPE_VERSION,
        "purpose": purpose,
        "key_id": validate_key_id(key_id),
        "payload": b64encode(payload),
        "signature": b64encode(private_key.sign(signing_message(purpose, payload))),
    }
    data = (json.dumps(envelope, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    if len(data) > MAX_ENVELOPE_BYTES:
        raise EnvelopeError("Umschlag größer als 64 KiB")
    return data


def _reject_duplicates(pairs: list[tuple[str, object]]) -> dict[str, object]:
    result: dict[str, object] = {}
    for key, value in pairs:
        if key in result:
            raise EnvelopeError(f"doppelter JSON-Schlüssel {key!r}")
        result[key] = value
    return result


def loads_strict(data: bytes, what: str) -> object:
    try:
        return json.loads(data.decode("utf-8"), object_pairs_hook=_reject_duplicates)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise EnvelopeError(f"{what} ist kein gültiges UTF-8-JSON") from error


def open_envelope(
    data: bytes,
    expected_purpose: str,
    public_key: bytes | None,
    expected_key_id: str | None = None,
) -> tuple[str, bytes]:
    """Prüft den Umschlag und gibt (key_id, payload_bytes) zurück.

    Ohne `public_key` wird nur die Struktur geprüft (Integritätsprüfung ohne Vertrauensaussage).
    """
    if len(data) > MAX_ENVELOPE_BYTES:
        raise EnvelopeError("Umschlag größer als 64 KiB")
    envelope = loads_strict(data, "Umschlag")
    if not isinstance(envelope, dict):
        raise EnvelopeError("Umschlag ist kein JSON-Objekt")
    if envelope.get("format") != ENVELOPE_FORMAT:
        raise EnvelopeError("unbekanntes Umschlagformat")
    version = envelope.get("version")
    if not isinstance(version, int) or isinstance(version, bool) or version != ENVELOPE_VERSION:
        raise EnvelopeError("nicht unterstützte Umschlagversion")
    if envelope.get("purpose") != expected_purpose:
        raise EnvelopeError("falscher Zweck (purpose)")
    key_id = envelope.get("key_id")
    if not isinstance(key_id, str) or not KEY_ID_RE.fullmatch(key_id):
        raise EnvelopeError("key_id fehlt oder ist ungültig")
    if expected_key_id is not None and key_id != expected_key_id:
        raise EnvelopeError(f"unerwartete key_id {key_id!r}")
    payload_text, signature_text = envelope.get("payload"), envelope.get("signature")
    if not isinstance(payload_text, str) or not isinstance(signature_text, str):
        raise EnvelopeError("payload oder signature fehlt")
    payload = b64decode_strict(payload_text, "payload")
    signature = b64decode_strict(signature_text, "signature")
    if len(signature) != 64:
        raise EnvelopeError("Signatur muss 64 Byte haben")
    if public_key is not None:
        try:
            Ed25519PublicKey.from_public_bytes(public_key).verify(signature, signing_message(expected_purpose, payload))
        except InvalidSignature as error:
            raise EnvelopeError("Signatur ungültig") from error
    return key_id, payload
