from __future__ import annotations

from dataclasses import fields
from pathlib import Path

import pytest

from lbpipeline.extract import SourceError, read_state, read_surveillance
from lbpipeline.normalize import RawNode

from .conftest import FIXTURES


def test_reads_only_surveillance_and_counts_ways_relations() -> None:
    extract = read_surveillance(FIXTURES / "cases.osm")
    assert (len(extract.nodes), extract.ways, extract.relations) == (33, 1, 1)
    assert {node.osm_id for node in extract.nodes} == set(range(1, 34))
    first = next(node for node in extract.nodes if node.osm_id == 1)
    assert (first.lat, first.lon, first.version, first.timestamp) == (52.5001, 13.4001, 2, 1767355200)
    # Nutzername, UID und Changeset werden gar nicht erst gelesen.
    assert {field.name for field in fields(RawNode)} == {"osm_id", "lat", "lon", "version", "timestamp", "tags"}


def test_invalid_location_is_kept_as_none() -> None:
    nodes = {node.osm_id: node for node in read_surveillance(FIXTURES / "invalid_location.osm").nodes}
    assert (nodes[502].lat, nodes[502].lon) == (None, None)
    assert nodes[501].lat == 52.5


@pytest.mark.parametrize(
    ("text", "timestamp", "sequence"),
    [
        ("timestamp=2026-10-16T20\\:21\\:21Z\nsequenceNumber=4940\n", "2026-10-16T20:21:21Z", 4940),
        ("# Kommentar\ntimestamp = 2026-10-16T20:21:21.123Z\n", "2026-10-16T20:21:21Z", None),
        ("timestamp=2026-10-16T20\\:21\\:21Z\nsequenceNumber=²\n", "2026-10-16T20:21:21Z", None),
        ("timestamp=2026-10-16T20\\:21\\:21Z\nsequenceNumber=abc\n", "2026-10-16T20:21:21Z", None),
    ],
)
def test_read_state(tmp_path: Path, text: str, timestamp: str, sequence: int | None) -> None:
    path = tmp_path / "state.txt"
    path.write_text(text, encoding="utf-8")
    state = read_state(path)
    assert (state.timestamp, state.sequence_number) == (timestamp, sequence)


@pytest.mark.parametrize(
    "content",
    [
        b"sequenceNumber=4940\n",
        b"timestamp=2026-10-16\n",
        b"timestamp=2026-10-16T20:21:21+02:00\n",
        "timestamp=٢٠٢٦-10-16T20:21:21Z\n".encode(),
        b"\xff\xfe",
    ],
)
def test_read_state_rejects_invalid_files(tmp_path: Path, content: bytes) -> None:
    path = tmp_path / "state.txt"
    path.write_bytes(content)
    with pytest.raises(SourceError):
        read_state(path)
