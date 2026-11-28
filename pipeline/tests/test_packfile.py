from __future__ import annotations

import hashlib
import zlib
from pathlib import Path

import pytest

from lbpipeline.packfile import PackFormatError, compress_raw_deflate, decompress_bounded


def deflate_raw(data: bytes) -> bytes:
    compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
    return compressor.compress(data) + compressor.flush()


def test_compress_is_raw_deflate(tmp_path: Path) -> None:
    source = tmp_path / "in.bin"
    source.write_bytes(b"LittleBrother " * 10_000)
    pack = compress_raw_deflate(source, tmp_path / "out.lbpack")
    data = pack.path.read_bytes()
    assert data[:2] != b"\x78\xda"  # kein zlib-Header
    assert zlib.decompress(data, -15) == source.read_bytes()
    assert pack.sha256 == hashlib.sha256(data).hexdigest()
    assert (pack.compressed_size, pack.uncompressed_size) == (len(data), source.stat().st_size)


def test_decompress_exact_limit_is_allowed(tmp_path: Path) -> None:
    source = tmp_path / "pack"
    source.write_bytes(deflate_raw(b"a" * 1000))
    assert decompress_bounded(source, tmp_path / "out", 1000) == 1000


def test_decompression_bomb_is_stopped(tmp_path: Path) -> None:
    source = tmp_path / "bomb"
    source.write_bytes(deflate_raw(bytes(50 * 1024 * 1024)))
    assert source.stat().st_size < 100 * 1024
    target = tmp_path / "out"
    with pytest.raises(PackFormatError, match="größer als"):
        decompress_bounded(source, target, 1024 * 1024)
    # Abbruch beim Überschreiten, nicht erst nach dem vollständigen Entpacken.
    assert target.stat().st_size <= 1024 * 1024


@pytest.mark.parametrize(
    ("data", "message"),
    [
        (deflate_raw(b"x" * 100)[:-3], "unvollständig"),
        (deflate_raw(b"x" * 100) + b"junk", "nach dem Ende"),
        (b"\xff\xff\xff\xff", "defekt"),
        (b"", "unvollständig"),
    ],
)
def test_corrupt_streams(tmp_path: Path, data: bytes, message: str) -> None:
    source = tmp_path / "pack"
    source.write_bytes(data)
    with pytest.raises(PackFormatError, match=message):
        decompress_bounded(source, tmp_path / "out", 10_000)
