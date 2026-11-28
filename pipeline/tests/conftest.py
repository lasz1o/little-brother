from __future__ import annotations

import base64
import json
from pathlib import Path

import pytest

from lbpipeline.contracts import contracts_dir

FIXTURES = Path(__file__).parent / "fixtures"
TEST_KEY_ID = "lb-test-vector-1"


@pytest.fixture(scope="session")
def test_keys() -> dict:
    return json.loads((contracts_dir() / "fixtures" / "test-keys.json").read_text(encoding="utf-8"))


@pytest.fixture(scope="session")
def test_public_key(test_keys: dict) -> bytes:
    return base64.b64decode(test_keys["trusted"][TEST_KEY_ID])


@pytest.fixture
def key_file(tmp_path: Path, test_keys: dict) -> Path:
    """Testschlüssel aus contracts/fixtures als Schlüsseldatei außerhalb des Repos (chmod 600)."""
    path = tmp_path / "keys" / f"{TEST_KEY_ID}.key"
    path.parent.mkdir(mode=0o700)
    path.write_text(test_keys["private_seeds_for_tests_only"][TEST_KEY_ID] + "\n", encoding="ascii")
    path.chmod(0o600)
    return path
