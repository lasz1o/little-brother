from __future__ import annotations

from lbpipeline.gates import change_gates, compare_ids, location_gate


def ids(count: int, prefix: str = "a") -> set[str]:
    return {f"{prefix}{index}" for index in range(count)}


def test_unchanged_set_passes() -> None:
    summary = compare_ids(ids(1000), ids(1000), 1)
    assert (summary.added, summary.removed, summary.net_change_ratio) == (0, 0, 0.0)
    assert all(gate.passed and not gate.overridden for gate in change_gates(summary, accept_changes=False))


def test_net_change_above_two_percent_halts() -> None:
    summary = compare_ids(ids(1000), ids(1021), 1)
    gates = {gate.name: gate for gate in change_gates(summary, accept_changes=False)}
    assert not gates["change_net"].passed
    assert gates["change_added"].passed and gates["change_removed"].passed


def test_net_change_of_exactly_two_percent_passes() -> None:
    summary = compare_ids(ids(1000), ids(1020), 1)
    assert all(gate.passed for gate in change_gates(summary, accept_changes=False))


def test_churn_above_500_halts_even_without_net_change() -> None:
    previous = ids(10_000)
    current = (previous - ids(501)) | ids(501, prefix="b")
    summary = compare_ids(previous, current, 1)
    assert summary.net_change_ratio == 0.0
    gates = {gate.name: gate for gate in change_gates(summary, accept_changes=False)}
    assert not gates["change_added"].passed and not gates["change_removed"].passed


def test_accept_changes_overrides_and_is_recorded() -> None:
    summary = compare_ids(ids(100), ids(50), 1)
    gates = {gate.name: gate for gate in change_gates(summary, accept_changes=True)}
    assert gates["change_net"].passed and gates["change_net"].overridden
    assert gates["change_removed"].passed and not gates["change_removed"].overridden


def test_empty_previous_pack() -> None:
    summary = compare_ids(set(), ids(10), 1)
    assert summary.net_change_ratio is None
    assert not change_gates(summary, accept_changes=False)[0].passed
    assert summary.as_dict()["net_change_ratio"] is None


def test_location_gate_threshold() -> None:
    assert location_gate(1, 100).passed
    assert not location_gate(2, 100).passed
    assert location_gate(0, 0).passed
