from __future__ import annotations

import base64
import json
import stat
from pathlib import Path

import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

from lbpipeline.contracts import PURPOSE_PACK_MANIFEST, contracts_dir, repo_root
from lbpipeline.signing import (
    EnvelopeError,
    SigningKeyError,
    generate_key_file,
    load_private_key,
    open_envelope,
    parse_public_key,
    public_key_bytes,
    sign_envelope,
    signing_message,
    swift_trust_snippet,
)
from lbpipeline.verify import VerificationError, verify_directory

from .conftest import TEST_KEY_ID

FIXTURES = contracts_dir() / "fixtures"


def test_signing_message_layout() -> None:
    assert signing_message("pack-manifest", b"{}") == b"LBSIG1\x00pack-manifest\x00{}"


def test_sign_and_open_roundtrip(key_file: Path, test_public_key: bytes) -> None:
    key = load_private_key(key_file)
    assert public_key_bytes(key) == test_public_key
    payload = '{"a":"ä"}'.encode()
    envelope = sign_envelope(key, TEST_KEY_ID, PURPOSE_PACK_MANIFEST, payload)
    document = json.loads(envelope)
    assert list(document) == ["format", "version", "purpose", "key_id", "payload", "signature"]
    assert open_envelope(envelope, PURPOSE_PACK_MANIFEST, test_public_key, TEST_KEY_ID) == (TEST_KEY_ID, payload)
    with pytest.raises(EnvelopeError):
        open_envelope(envelope, "config", test_public_key)
    with pytest.raises(EnvelopeError):
        open_envelope(envelope, PURPOSE_PACK_MANIFEST, test_public_key, "anderer-key")
    other = public_key_bytes(Ed25519PrivateKey.generate())
    with pytest.raises(EnvelopeError, match="Signatur"):
        open_envelope(envelope, PURPOSE_PACK_MANIFEST, other)


def test_contract_fixture_manifest_passes_own_verify(test_public_key: bytes) -> None:
    verified = verify_directory(FIXTURES / "pack", test_public_key, expected_key_id=TEST_KEY_ID)
    assert verified.manifest.generation == 1000
    assert verified.manifest.record_count == 3
    assert verified.signature_checked


@pytest.mark.parametrize(
    ("name", "message"),
    [
        ("envelope-tampered-payload.json", "Signatur"),
        ("envelope-wrong-purpose.json", "Signatur"),
        ("envelope-wrong-key-same-id.json", "Signatur"),
    ],
)
def test_contract_negative_envelopes(name: str, message: str, test_public_key: bytes) -> None:
    with pytest.raises(EnvelopeError, match=message):
        open_envelope((FIXTURES / name).read_bytes(), PURPOSE_PACK_MANIFEST, test_public_key)


def test_unknown_key_envelope_is_rejected_for_trusted_key_id(test_public_key: bytes) -> None:
    data = (FIXTURES / "envelope-unknown-key.json").read_bytes()
    with pytest.raises(EnvelopeError, match="key_id"):
        open_envelope(data, PURPOSE_PACK_MANIFEST, test_public_key, TEST_KEY_ID)


@pytest.mark.parametrize(
    "mutate",
    [
        lambda e: e.update(format="other"),
        lambda e: e.update(version=2),
        lambda e: e.update(version=True),
        lambda e: e.update(payload="***"),
        lambda e: e.update(signature=base64.b64encode(b"x" * 63).decode()),
        lambda e: e.pop("key_id"),
    ],
)
def test_malformed_envelopes(mutate, key_file: Path, test_public_key: bytes) -> None:
    envelope = json.loads(sign_envelope(load_private_key(key_file), TEST_KEY_ID, PURPOSE_PACK_MANIFEST, b"{}"))
    mutate(envelope)
    with pytest.raises(EnvelopeError):
        open_envelope(json.dumps(envelope).encode(), PURPOSE_PACK_MANIFEST, test_public_key)


def test_key_id_must_match_completely(key_file: Path, test_public_key: bytes) -> None:
    key = load_private_key(key_file)
    with pytest.raises(SigningKeyError, match="Key-ID"):
        sign_envelope(key, TEST_KEY_ID + "\n", PURPOSE_PACK_MANIFEST, b"{}")
    envelope = json.loads(sign_envelope(key, TEST_KEY_ID, PURPOSE_PACK_MANIFEST, b"{}"))
    envelope["key_id"] = TEST_KEY_ID + "\n"
    with pytest.raises(EnvelopeError, match="key_id"):
        open_envelope(json.dumps(envelope).encode(), PURPOSE_PACK_MANIFEST, test_public_key)


def test_oversized_envelope_rejected(test_public_key: bytes) -> None:
    with pytest.raises(EnvelopeError, match="64 KiB"):
        open_envelope(b" " * (64 * 1024 + 1), PURPOSE_PACK_MANIFEST, test_public_key)


def test_duplicate_json_keys_rejected(key_file: Path, test_public_key: bytes) -> None:
    text = sign_envelope(load_private_key(key_file), TEST_KEY_ID, PURPOSE_PACK_MANIFEST, b"{}").decode()
    duplicated = text.replace('"version": 1,', '"version": 1, "version": 1,')
    with pytest.raises(EnvelopeError, match="doppelt"):
        open_envelope(duplicated.encode(), PURPOSE_PACK_MANIFEST, test_public_key)


def test_keygen_writes_protected_seed_and_refuses_overwrite(tmp_path: Path) -> None:
    path, public_key = generate_key_file("lb-pack-test", tmp_path / "keys")
    assert path.name == "lb-pack-test.key"
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    assert len(base64.b64decode(path.read_text().strip(), validate=True)) == 32
    assert public_key_bytes(load_private_key(path)) == public_key
    with pytest.raises(SigningKeyError, match="existiert bereits"):
        generate_key_file("lb-pack-test", tmp_path / "keys")


def test_keygen_refuses_repository_targets(tmp_path: Path) -> None:
    with pytest.raises(SigningKeyError, match="Repository"):
        generate_key_file("lb-pack-test", repo_root() / "pipeline" / "out" / "keys")
    git_dir = tmp_path / "anderes-repo"
    (git_dir / ".git").mkdir(parents=True)
    with pytest.raises(SigningKeyError, match="Repository"):
        generate_key_file("lb-pack-test", git_dir / "keys")
    with pytest.raises(SigningKeyError, match="Key-ID"):
        generate_key_file("../böse", tmp_path)


def test_key_file_permissions_and_format(tmp_path: Path, key_file: Path) -> None:
    key_file.chmod(0o644)
    with pytest.raises(SigningKeyError, match="chmod 600"):
        load_private_key(key_file)
    raw = tmp_path / "raw.key"
    raw.write_bytes(bytes(range(32)))
    raw.chmod(0o600)
    assert public_key_bytes(load_private_key(raw)) == public_key_bytes(
        Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
    )
    broken = tmp_path / "broken.key"
    broken.write_text("kein schlüssel")
    broken.chmod(0o600)
    with pytest.raises(SigningKeyError):
        load_private_key(broken)


def test_public_key_parsing(test_public_key: bytes) -> None:
    assert parse_public_key(base64.b64encode(test_public_key).decode()) == test_public_key
    with pytest.raises(SigningKeyError):
        parse_public_key("AAAA")
    with pytest.raises(SigningKeyError):
        parse_public_key("kein base64!")


def test_swift_snippet_contains_key() -> None:
    snippet = swift_trust_snippet("lb-pack-dev-2026-10", bytes(32))
    assert '"lb-pack-dev-2026-10": Data(base64Encoded: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")!' in snippet


def test_fixture_verify_fails_with_wrong_key() -> None:
    with pytest.raises(VerificationError, match="Signatur"):
        verify_directory(FIXTURES / "pack", public_key_bytes(Ed25519PrivateKey.generate()))
