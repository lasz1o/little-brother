import pytest

from lbpipeline.direction import DirectionClass, parse_direction

C = DirectionClass


@pytest.mark.parametrize(
    ("raw", "degrees", "kind"),
    [
        (None, None, C.MISSING),
        ("90", 90.0, C.NUMERIC),
        (" 90 ", 90.0, C.NUMERIC),
        ("45°", 45.0, C.NUMERIC),
        ("359.5", 359.5, C.NUMERIC),
        ("360", 0.0, C.NUMERIC),
        ("720", 0.0, C.NUMERIC),
        ("-45", 315.0, C.NUMERIC),
        ("+10", 10.0, C.NUMERIC),
        ("-0", 0.0, C.NUMERIC),
        ("-0.00000000000000000001", 0.0, C.NUMERIC),
        ("N", 0.0, C.CARDINAL),
        ("NNE", 22.5, C.CARDINAL),
        ("ne", 45.0, C.CARDINAL),
        ("E", 90.0, C.CARDINAL),
        ("SSW", 202.5, C.CARDINAL),
        ("NNW", 337.5, C.CARDINAL),
        # Deutsches „O“ für Ost
        ("O", 90.0, C.CARDINAL),
        ("NO", 45.0, C.CARDINAL),
        ("SO", 135.0, C.CARDINAL),
        ("ONO", 67.5, C.CARDINAL),
        ("OSO", 112.5, C.CARDINAL),
        ("NNO", 22.5, C.CARDINAL),
        ("90-270", None, C.RANGE),
        ("90 - 270", None, C.RANGE),
        ("NW-45", None, C.RANGE),
        ("N-S", None, C.RANGE),
        ("0-359", None, C.FULL_CIRCLE),
        ("0-360", None, C.FULL_CIRCLE),
        ("90;180", None, C.LIST),
        ("90;", 90.0, C.NUMERIC),
        ("forward", None, C.RELATIVE),
        ("Backward", None, C.RELATIVE),
        ("both", None, C.RELATIVE),
        ("", None, C.INVALID),
        ("abc", None, C.INVALID),
        ("45,5", None, C.INVALID),
        ("1e3", None, C.INVALID),
        ("nan", None, C.INVALID),
        ("north", None, C.INVALID),
        ("NWW", None, C.INVALID),
        ("abc-def", None, C.INVALID),
        ("9" * 400, None, C.INVALID),  # float() ergibt inf, nie NaN im Pack
        ("-" + "9" * 400, None, C.INVALID),
        ("45.", None, C.INVALID),
    ],
)
def test_parse_direction(raw: str | None, degrees: float | None, kind: DirectionClass) -> None:
    assert parse_direction(raw) == (degrees, kind)


def test_result_is_always_in_range_or_none() -> None:
    for raw in ("359.9999999999", "-359.9999999999", "1080.5", "-1e-300"):
        degrees, _ = parse_direction(raw)
        assert degrees is None or 0.0 <= degrees < 360.0


def test_ambiguous_never_becomes_zero() -> None:
    for raw in ("0-359", "90;270", "forward", "garbage", "N-S"):
        assert parse_direction(raw)[0] is None
