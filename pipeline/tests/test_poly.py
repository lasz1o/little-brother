from __future__ import annotations

import os
from pathlib import Path

import pytest

from lbpipeline.contracts import repo_root
from lbpipeline.poly import PolyFormatError, Polygon

from .conftest import FIXTURES

TWO_ISLANDS = """two
first
0 0
4 0
4 4
0 4
0 0
END
!hole
1 1
3 1
3 3
1 3
END
second
10 10
12 10
11 12
END
END
"""


def test_outer_ring_hole_and_second_ring() -> None:
    polygon = Polygon.parse(TWO_ISLANDS)
    assert polygon.name == "two"
    assert [ring.hole for ring in polygon.rings] == [False, True, False]
    assert polygon.contains(0.5, 0.5)
    assert not polygon.contains(2, 2)  # im Loch
    assert polygon.contains(11, 10.5)  # zweiter äußerer Ring
    assert not polygon.contains(5, 5)
    assert not polygon.contains(-1, 2)


ENCLAVE = """enklave
aussen
0 0
10 0
10 10
0 10
END
!loch
2 2
8 2
8 8
2 8
END
insel
4 4
6 4
6 6
4 6
END
END
"""


def test_island_inside_hole_follows_osmosis_file_order() -> None:
    polygon = Polygon.parse(ENCLAVE)
    assert polygon.contains(1, 1)
    assert not polygon.contains(3, 3)  # im Loch
    assert polygon.contains(5, 5)  # Insel im Loch, nach dem Loch hinzugefügt
    # Osmosis verrechnet in Dateireihenfolge: Ein späteres Loch zieht auch eine frühere Insel ab.
    hole, island = ENCLAVE.split("END\n")[1:3]
    reordered = ENCLAVE.replace(hole + "END\n" + island, island + "END\n" + hole)
    assert reordered != ENCLAVE
    assert not Polygon.parse(reordered).contains(5, 5)
    assert Polygon.parse(reordered).contains(1, 1)


def test_concave_ring() -> None:
    # U-Form: die Einbuchtung liegt außen.
    polygon = Polygon.parse("u\n1\n0 0\n3 0\n3 3\n2 3\n2 1\n1 1\n1 3\n0 3\nEND\nEND\n")
    assert polygon.contains(0.5, 2.5)
    assert polygon.contains(2.5, 2.5)
    assert not polygon.contains(1.5, 2)
    assert polygon.contains(1.5, 0.5)


def test_scientific_notation_like_geofabrik() -> None:
    polygon = Polygon.parse("g\n1\n   1.0E+01   5.0E+01\n   1.1E+01   5.0E+01\n   1.1E+01   5.1E+01\nEND\nEND\n")
    assert polygon.contains(10.9, 50.1)


def test_fixture_polygon() -> None:
    polygon = Polygon.from_file(FIXTURES / "test.poly")
    assert polygon.contains(13.4, 52.5)
    assert not polygon.contains(10.25, 50.25)
    assert not polygon.contains(21.0, 52.2)


@pytest.mark.parametrize(
    "text",
    [
        "",
        "name\n1\n0 0\n1 0\n1 1\nEND\n",  # abschließendes END fehlt
        "name\n1\n0 0\n1 0\nEND\nEND\n",  # zu wenige Punkte
        "name\n1\n0 0 0\n1 0\n1 1\nEND\nEND\n",
        "name\n1\nx 0\n1 0\n1 1\nEND\nEND\n",
        "name\n1\n0 0\n1 0\n1 100\nEND\nEND\n",
        "name\n!1\n0 0\n1 0\n1 1\nEND\nEND\n",  # nur Loch
        "name\n1\n0 0\n1 0\n1 1\nEND\nEND\nmehr\n",
    ],
)
def test_invalid_files(text: str) -> None:
    with pytest.raises(PolyFormatError):
        Polygon.parse(text)


# Die große Eingabe liegt nur lokal; LBPIPELINE_DATA_DIR kann auf ein anderes data-Verzeichnis zeigen.
GERMANY_POLY = Path(os.environ.get("LBPIPELINE_DATA_DIR", repo_root() / "pipeline" / "data")) / "germany.poly"


@pytest.mark.skipif(not GERMANY_POLY.is_file(), reason="germany.poly nur lokal unter pipeline/data")
def test_real_germany_polygon() -> None:
    polygon = Polygon.from_file(GERMANY_POLY)
    for lon, lat in ((13.4050, 52.5200), (11.5761, 48.1372), (9.1730, 47.6600), (8.6821, 50.1109), (6.9603, 50.9375)):
        assert polygon.contains(lon, lat)
    for lon, lat in ((21.0122, 52.2297), (2.3522, 48.8566), (7.5886, 47.5596), (4.8952, 52.3702)):
        assert not polygon.contains(lon, lat)
