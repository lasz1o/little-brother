"""Qualitätsgates vor jeder Veröffentlichung."""

from __future__ import annotations

from dataclasses import asdict, dataclass

MAX_NET_CHANGE_RATIO = 0.02
MAX_ADDED = 500
MAX_REMOVED = 500
MAX_LOCATION_REJECT_RATIO = 0.01


@dataclass(frozen=True)
class Gate:
    name: str
    passed: bool
    detail: str
    #: Nur Änderungsgates lassen sich mit `--accept-changes` manuell freigeben.
    overridden: bool = False

    def as_dict(self) -> dict[str, object]:
        return asdict(self)


@dataclass(frozen=True)
class ChangeSummary:
    previous_generation: int
    previous_count: int
    current_count: int
    added: int
    removed: int

    @property
    def net_change_ratio(self) -> float | None:
        """|neu − alt| / alt; `None`, wenn der vorherige Pack leer war."""
        if self.previous_count == 0:
            return None if self.current_count else 0.0
        return abs(self.current_count - self.previous_count) / self.previous_count

    def as_dict(self) -> dict[str, object]:
        result: dict[str, object] = asdict(self)
        ratio = self.net_change_ratio
        result["net_change_ratio"] = None if ratio is None else round(ratio, 6)
        return result


def compare_ids(previous: set[str], current: set[str], previous_generation: int) -> ChangeSummary:
    return ChangeSummary(
        previous_generation=previous_generation,
        previous_count=len(previous),
        current_count=len(current),
        added=len(current - previous),
        removed=len(previous - current),
    )


def change_gates(summary: ChangeSummary, accept_changes: bool) -> list[Gate]:
    ratio = summary.net_change_ratio
    checks = [
        (
            "change_net",
            ratio is not None and ratio <= MAX_NET_CHANGE_RATIO,
            f"Nettoänderung {'unbestimmt' if ratio is None else f'{ratio:.2%}'} (Grenze {MAX_NET_CHANGE_RATIO:.0%})",
        ),
        ("change_added", summary.added <= MAX_ADDED, f"{summary.added} neu (Grenze {MAX_ADDED})"),
        ("change_removed", summary.removed <= MAX_REMOVED, f"{summary.removed} gelöscht (Grenze {MAX_REMOVED})"),
    ]
    return [
        Gate(name, passed or accept_changes, detail, overridden=not passed and accept_changes)
        for name, passed, detail in checks
    ]


def location_gate(rejected: int, candidates: int) -> Gate:
    """Anteil ungültiger bzw. außerhalb des Polygons liegender Kandidaten."""
    ratio = rejected / candidates if candidates else 0.0
    limit = MAX_LOCATION_REJECT_RATIO
    detail = f"{rejected} von {candidates} Kandidaten ungültig/außerhalb ({ratio:.2%}, Grenze {limit:.0%})"
    return Gate("location_quality", ratio <= limit, detail)
