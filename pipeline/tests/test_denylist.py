from __future__ import annotations

from datetime import date
from pathlib import Path

import pytest

from lbpipeline.contracts import repo_root
from lbpipeline.denylist import DenylistError, load_denylist

HEADER = "osm_ref,reason,date,review_date\n"


def write(tmp_path: Path, text: str) -> Path:
    path = tmp_path / "denylist.csv"
    path.write_text(text, encoding="utf-8")
    return path


def test_shipped_denylist_is_empty_and_valid() -> None:
    assert load_denylist(repo_root() / "pipeline" / "config" / "denylist.csv") == {}


def test_entries_and_comments(tmp_path: Path) -> None:
    path = write(
        tmp_path,
        "# Kommentar\n" + HEADER + "node/1,Takedown (Vorgang 1),2026-10-17,2027-04-17\n"
        "# node/2,auskommentiert,2026-10-17,\n"
        '"node/3","Grund, mit Komma",2026-10-01,\n',
    )
    entries = load_denylist(path)
    assert set(entries) == {"node/1", "node/3"}
    assert entries["node/1"].review_date == date(2027, 4, 17)
    assert entries["node/3"].reason == "Grund, mit Komma" and entries["node/3"].review_date is None


@pytest.mark.parametrize(
    "body",
    [
        "node/1,Grund,2026-10-17\n",  # Spalte fehlt
        "n/1,Grund,2026-10-17,\n",
        "node/0,Grund,2026-10-17,\n",
        "node/1,,2026-10-17,\n",
        "node/1,Grund,17.10.2026,\n",
        "node/1,Grund,2026-10-17,irgendwann\n",
        "node/1,Grund,2026-10-17,\nnode/1,Grund,2026-10-17,\n",
    ],
)
def test_invalid_entries_abort(tmp_path: Path, body: str) -> None:
    with pytest.raises(DenylistError):
        load_denylist(write(tmp_path, HEADER + body))


def test_header_required(tmp_path: Path) -> None:
    with pytest.raises(DenylistError):
        load_denylist(write(tmp_path, "node/1,Grund,2026-10-17,\n"))
    with pytest.raises(DenylistError):
        load_denylist(write(tmp_path, "# nur Kommentar\n"))
