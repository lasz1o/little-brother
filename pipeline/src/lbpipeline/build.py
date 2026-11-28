"""Build: PBF → Filter/Normalisierung → Pack + signiertes Manifest + report.json, mit Gates.

Gebaut wird in einem Staging-Verzeichnis neben OUTDIR. Erst wenn alle Gates bestehen, wird es nach
OUTDIR verschoben. Bei einem Halt bleibt OUTDIR unverändert; der Report landet dann in
`<OUTDIR>.halted-report.json`.
"""

from __future__ import annotations

import logging
import shutil
import tempfile
import time
import uuid
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path

from lbpipeline.contracts import (
    ATTRIBUTION,
    COUNTRY,
    LICENSE,
    PURPOSE_PACK_MANIFEST,
    pack_file_name,
)
from lbpipeline.denylist import DenylistError, load_denylist
from lbpipeline.extract import Extract, SourceError, header_state, read_state, read_surveillance
from lbpipeline.gates import Gate, change_gates, compare_ids, location_gate
from lbpipeline.normalize import LOCATION_EXCLUSIONS, CameraRecord, Exclusion, Policy, classify, is_enforcement
from lbpipeline.packfile import (
    compress_raw_deflate,
    manifest_payload,
    pack_meta,
    read_ids,
    read_rows,
    write_database,
)
from lbpipeline.poly import PolyFormatError, Polygon
from lbpipeline.protection import ProtectionRules, Surroundings, collect_surroundings
from lbpipeline.report import (
    REPORT_VERSION,
    distribution,
    included_counts,
    tag_distributions,
    tool_versions,
    write_report,
)
from lbpipeline.signing import (
    SigningKeyError,
    b64encode,
    load_private_key,
    open_envelope,
    public_key_bytes,
    sign_envelope,
    validate_key_id,
)
from lbpipeline.verify import MANIFEST_NAME, VerificationError, verify_directory

log = logging.getLogger("lbpipeline")

REPORT_NAME = "report.json"
#: Auslöser für ein Redesign (Deltas/Partitionen), kein Halt.
REDESIGN_COMPRESSED_BYTES = 25 * 1000 * 1000
#: Ausschlüsse nach bestandenem Inhaltsfilter (Reihenfolge siehe normalize.classify).
POST_CONTENT_EXCLUSIONS = LOCATION_EXCLUSIONS | {Exclusion.DENYLIST, Exclusion.MILITARY, Exclusion.RESIDENTIAL_PRIVATE}


class BuildError(RuntimeError):
    """Eingabe- oder Konfigurationsfehler; es wurde nichts veröffentlicht."""


@dataclass(frozen=True)
class BuildOptions:
    input: Path
    state: Path
    poly: Path
    out: Path
    key: Path
    key_id: str
    previous_pack: Path | None = None
    policy: Policy = field(default_factory=Policy)
    denylist: Path | None = None
    accept_changes: bool = False
    generation: int | None = None
    country: str = COUNTRY
    protection: ProtectionRules = field(default_factory=ProtectionRules)


@dataclass(frozen=True)
class BuildResult:
    published: bool
    report: dict[str, object]
    report_path: Path
    halt_reasons: tuple[str, ...]
    summary: str


def format_timestamp(unix_seconds: int) -> str:
    return datetime.fromtimestamp(unix_seconds, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def halted_report_path(out: Path) -> Path:
    return out.parent / f"{out.name}.halted-report.json"


def _check_output_target(out: Path) -> None:
    if out.exists():
        if not out.is_dir():
            raise BuildError(f"{out} existiert und ist kein Verzeichnis")
        if any(out.iterdir()) and not (out / MANIFEST_NAME).is_file():
            raise BuildError(f"{out} ist nicht leer und keine frühere Pipeline-Ausgabe; wird nicht ersetzt")


def _publish(staging: Path, out: Path) -> None:
    """Ersetzt OUTDIR durch das Staging-Verzeichnis; scheitert der Tausch, bleibt die alte Ausgabe."""
    if not out.exists():
        staging.rename(out)
        return
    backup = out.parent / f".{out.name}.old-{uuid.uuid4().hex[:8]}"
    out.rename(backup)
    try:
        staging.rename(out)
    except OSError:
        backup.rename(out)
        raise
    shutil.rmtree(backup)


@dataclass
class _Previous:
    generation: int
    ids: set[str]
    signature_checked: bool


def _load_previous(directory: Path, key_id: str, public_key: bytes, country: str, scratch: Path) -> _Previous:
    """Liest den letzten veröffentlichten Build; Signatur nur prüfbar, solange die Key-ID gleich ist."""
    try:
        previous_key_id, _ = open_envelope((directory / MANIFEST_NAME).read_bytes(), PURPOSE_PACK_MANIFEST, None)
        same_key = previous_key_id == key_id
        verified = verify_directory(
            directory,
            public_key if same_key else None,
            expected_key_id=key_id if same_key else None,
            expected_country=country,
            keep_database_in=scratch,
        )
    except (OSError, VerificationError, ValueError) as error:
        raise BuildError(f"vorheriger Pack ungültig: {error}") from error
    assert verified.database is not None
    return _Previous(verified.manifest.generation, read_ids(verified.database), verified.signature_checked)


@dataclass
class _Selection:
    records: list[CameraRecord]
    exclusions: Counter[str]
    direction_classes: Counter[str]
    #: Nodes, die alle Inhaltsfilter bestehen (Bezugsgröße des Koordinatengates).
    content_candidates: int
    #: Gebäude- bzw. Militärwert je Schutzfilter-Ausschluss.
    residential_kinds: list[str] = field(default_factory=list)
    military_kinds: list[str] = field(default_factory=list)
    #: An Wohngebäuden, aber wegen öffentlichen Betreibers aufgenommen.
    residential_public_operator: int = 0
    #: Aufgenommen und im Blitzer-Umkreis (`hint_policy` gesetzt); davon erst dadurch ohne Hinweis.
    near_enforcement: int = 0
    hint_suppressed: int = 0

    @property
    def location_rejected(self) -> int:
        return sum(self.exclusions[reason.value] for reason in LOCATION_EXCLUSIONS)


def _select(
    extract: Extract,
    policy: Policy,
    polygon: Polygon,
    denylisted: frozenset[str],
    surroundings: Surroundings | None = None,
) -> _Selection:
    selection = _Selection([], Counter(), Counter(), 0)
    selection.exclusions[Exclusion.WAY.value] = extract.ways
    selection.exclusions[Exclusion.RELATION.value] = extract.relations
    for node in extract.nodes:
        outcome = classify(node, policy, polygon, denylisted, surroundings)
        if outcome.exclusion is None or outcome.exclusion in POST_CONTENT_EXCLUSIONS:
            selection.content_candidates += 1
        assessment = outcome.assessment
        if outcome.record is None:
            assert outcome.exclusion is not None
            selection.exclusions[outcome.exclusion.value] += 1
            if outcome.exclusion is Exclusion.MILITARY and assessment and assessment.military:
                selection.military_kinds.append(assessment.military)
            elif outcome.exclusion is Exclusion.RESIDENTIAL_PRIVATE and assessment and assessment.residential:
                selection.residential_kinds.append(assessment.residential)
            continue
        selection.records.append(outcome.record)
        if assessment is not None:
            selection.residential_public_operator += assessment.residential is not None
            selection.near_enforcement += assessment.near_enforcement
        selection.hint_suppressed += outcome.hint_suppressed
        if outcome.direction_class is not None:
            selection.direction_classes[outcome.direction_class.value] += 1
    return selection


def run_build(options: BuildOptions, *, clock: Callable[[], float] = time.time) -> BuildResult:
    started = time.monotonic()
    timings: dict[str, float] = {}

    def lap(name: str, since: float) -> float:
        now = time.monotonic()
        timings[name] = round(now - since, 3)
        return now

    try:
        validate_key_id(options.key_id)
        private_key = load_private_key(options.key)
        polygon = Polygon.from_file(options.poly)
        denylist = load_denylist(options.denylist) if options.denylist else {}
        state = read_state(options.state)
        header = header_state(options.input)
    except (SigningKeyError, PolyFormatError, DenylistError, SourceError) as error:
        raise BuildError(str(error)) from error
    except (OSError, RuntimeError) as error:
        raise BuildError(f"Eingabe nicht lesbar: {error}") from error
    if header is not None and header.timestamp != state.timestamp:
        raise BuildError(
            f"state.txt ({state.timestamp}) passt nicht zum Dateikopf ({header.timestamp}); "
            "nach pyosmium-up-to-date `lbpipeline state` ausführen"
        )
    public_key = public_key_bytes(private_key)
    out = options.out.expanduser().resolve()
    _check_output_target(out)
    out.parent.mkdir(parents=True, exist_ok=True)

    build_time = int(clock())
    generation = options.generation if options.generation is not None else build_time
    if generation <= 0:
        raise BuildError("Generation muss positiv sein")
    created_at = format_timestamp(build_time)

    with tempfile.TemporaryDirectory(prefix="lbpipeline-") as scratch_name:
        scratch = Path(scratch_name)
        previous: _Previous | None = None
        if options.previous_pack is not None:
            (scratch / "previous").mkdir()
            previous = _load_previous(
                options.previous_pack, options.key_id, public_key, options.country, scratch / "previous"
            )
            if generation <= previous.generation:
                raise BuildError(f"Generation {generation} ist nicht größer als die vorherige ({previous.generation})")
            log.info("Vorheriger Pack: Generation %d, %d Datensätze", previous.generation, len(previous.ids))
        phase = lap("prepare", started)

        log.info("Lese %s …", options.input.name)
        try:
            extract = read_surveillance(options.input)
        except RuntimeError as error:
            raise BuildError(f"OSM-Datei nicht lesbar: {error}") from error
        phase = lap("extract", phase)
        log.info(
            "man_made=surveillance: %d Nodes, %d Ways, %d Relations",
            len(extract.nodes),
            extract.ways,
            extract.relations,
        )

        # Schutzfilter: Umgebung nur rund um die Kandidaten lesen, die alle übrigen Filter bestehen.
        denylisted = frozenset(denylist)
        candidates = _select(extract, options.policy, polygon, denylisted).records
        enforcement_nodes = [
            (node.lat, node.lon)
            for node in extract.nodes
            if node.lat is not None and node.lon is not None and is_enforcement(node.tags)
        ]
        try:
            surroundings = collect_surroundings(
                options.input,
                [(record.latitude, record.longitude) for record in candidates],
                options.protection,
                enforcement_nodes,
            )
        except RuntimeError as error:
            raise BuildError(f"OSM-Datei nicht lesbar: {error}") from error
        phase = lap("surroundings", phase)
        log.info("Umgebung: %s", ", ".join(f"{key} {value}" for key, value in surroundings.stats.items()))

        selection = _select(extract, options.policy, polygon, denylisted, surroundings)
        records = selection.records
        phase = lap("classify", phase)
        log.info("Aufgenommen: %d Kameras", len(records))

        staging = Path(tempfile.mkdtemp(prefix=f".{out.name}.staging-", dir=out.parent))
        staging.chmod(0o755)  # mkdtemp legt 0700 an; die Ausgabe ist zum Hochladen bestimmt.
        try:
            meta = pack_meta(
                country=options.country,
                generation=generation,
                created_at=created_at,
                snapshot_at=state.timestamp,
                record_count=len(records),
            )
            database = scratch / "pack.sqlite"
            write_database(database, records, meta)
            pack = compress_raw_deflate(database, staging / pack_file_name(options.country, generation))
            payload = manifest_payload(
                country=options.country,
                generation=generation,
                created_at=created_at,
                snapshot_at=state.timestamp,
                pack=pack,
                record_count=len(records),
            )
            envelope = sign_envelope(private_key, options.key_id, PURPOSE_PACK_MANIFEST, payload)
            (staging / MANIFEST_NAME).write_bytes(envelope)
            phase = lap("pack", phase)

            gates: list[Gate] = [
                location_gate(selection.location_rejected, selection.content_candidates),
                Gate("records_present", bool(records), f"{len(records)} Datensätze"),
            ]
            comparison: dict[str, object] | None = None
            if previous is not None:
                changes = compare_ids(previous.ids, {record.id for record in records}, previous.generation)
                comparison = changes.as_dict() | {"previous_signature_checked": previous.signature_checked}
                gates.extend(change_gates(changes, options.accept_changes))
            gates.extend(_roundtrip_gates(staging, public_key, options, records, scratch))
            lap("verify", phase)

            halt_reasons = tuple(f"{gate.name}: {gate.detail}" for gate in gates if not gate.passed)
            summary = (
                f"{pack.path.name}: {len(records)} Datensätze, {pack.compressed_size} Byte komprimiert, "
                f"{pack.uncompressed_size} Byte entpackt"
            )
            today = datetime.fromtimestamp(build_time, UTC).date()
            review_due = sum(1 for entry in denylist.values() if entry.review_date and entry.review_date <= today)
            warnings: list[str] = []
            if pack.compressed_size > REDESIGN_COMPRESSED_BYTES:
                warnings.append("Pack komprimiert > 25 MB: Auslöser für ein Redesign (Deltas/Partitionen)")
            if review_due:
                warnings.append(f"Denylist: {review_due} Einträge mit fälligem Prüftermin")
            timings["total"] = round(time.monotonic() - started, 3)
            report: dict[str, object] = {
                "report_version": REPORT_VERSION,
                "status": "halted" if halt_reasons else "published",
                "halt_reasons": list(halt_reasons),
                "country": options.country,
                "generation": generation,
                "created_at": created_at,
                "source": {
                    "input": options.input.name,
                    "input_bytes": options.input.stat().st_size,
                    "snapshot_at": state.timestamp,
                    "state_sequence_number": state.sequence_number,
                    "header_snapshot_at": header.timestamp if header else None,
                    "license": LICENSE,
                    "attribution": ATTRIBUTION,
                },
                "policy": _policy_report(options),
                "input": {"nodes": len(extract.nodes), "ways": extract.ways, "relations": extract.relations},
                "tag_distribution": tag_distributions(extract.nodes),
                # Jeder Grund erscheint, auch mit 0: belegt, dass die Prüfung gelaufen ist.
                "exclusions": dict(sorted((reason.value, selection.exclusions[reason.value]) for reason in Exclusion)),
                "content_candidates": selection.content_candidates,
                "protection": _protection_report(surroundings, selection),
                "included": included_counts(records, selection.direction_classes),
                "denylist": {
                    "file": options.denylist.name if options.denylist else None,
                    "entries": len(denylist),
                    "matched": selection.exclusions[Exclusion.DENYLIST.value],
                    "review_due": review_due,
                },
                "pack": {
                    "path": pack.path.name,
                    "record_count": len(records),
                    "uncompressed_bytes": pack.uncompressed_size,
                    "compressed_bytes": pack.compressed_size,
                    "sha256": pack.sha256,
                },
                "manifest": {"bytes": len(envelope), "key_id": options.key_id, "public_key": b64encode(public_key)},
                "comparison": comparison,
                "gates": [gate.as_dict() for gate in gates],
                "warnings": warnings,
                "runtime_seconds": timings,
                "tools": tool_versions(),
            }
            if halt_reasons:
                report_path = halted_report_path(out)
                write_report(report, report_path)
                shutil.rmtree(staging, ignore_errors=True)
                return BuildResult(False, report, report_path, halt_reasons, summary)
            write_report(report, staging / REPORT_NAME)
            _publish(staging, out)
            halted_report_path(out).unlink(missing_ok=True)
            return BuildResult(True, report, out / REPORT_NAME, halt_reasons, summary)
        except BaseException:
            shutil.rmtree(staging, ignore_errors=True)
            raise


def _policy_report(options: BuildOptions) -> dict[str, object]:
    areas = ["public"]
    if options.policy.include_outdoor:
        areas.append("outdoor")
    if options.policy.include_unknown_area:
        areas.append("unknown")
    return {
        "areas": areas,
        "include_outdoor": options.policy.include_outdoor,
        "include_unknown_area": options.policy.include_unknown_area,
        "accept_changes": options.accept_changes,
    }


def _protection_report(surroundings: Surroundings, selection: _Selection) -> dict[str, object]:
    """Schutzfilter: Regeln, gelesene Umgebung und Wirkung. Nur Zählwerte."""
    return {
        "rules": surroundings.rules.as_dict(),
        "surroundings": surroundings.stats,
        "military_area": {
            "excluded": selection.exclusions[Exclusion.MILITARY.value],
            "by_kind": distribution(selection.military_kinds),
        },
        "residential_private": {
            "excluded": selection.exclusions[Exclusion.RESIDENTIAL_PRIVATE.value],
            "by_building": distribution(selection.residential_kinds),
            "kept_public_operator": selection.residential_public_operator,
        },
        "near_enforcement": {
            "included": selection.near_enforcement,
            "hint_suppressed": selection.hint_suppressed,
        },
    }


def _roundtrip_gates(
    staging: Path, public_key: bytes, options: BuildOptions, records: list[CameraRecord], scratch: Path
) -> list[Gate]:
    """Prüft die Ausgabe wie ein Client und liest alle Datensätze zurück."""
    roundtrip_dir = scratch / "roundtrip"
    roundtrip_dir.mkdir()
    try:
        verified = verify_directory(
            staging,
            public_key,
            expected_key_id=options.key_id,
            expected_country=options.country,
            keep_database_in=roundtrip_dir,
        )
    except VerificationError as error:
        return [Gate("signature_roundtrip", False, str(error))]
    gates = [
        Gate("signature_roundtrip", True, "Umschlag, Signatur, SHA-256, Größen, quick_check, pack_meta"),
        Gate(
            "attribution",
            verified.manifest.attribution == ATTRIBUTION and verified.manifest.license == LICENSE,
            f"{verified.manifest.license}, {verified.manifest.attribution}",
        ),
    ]
    assert verified.database is not None
    expected = [(row_id, *record.row()) for row_id, record in enumerate(sorted(records, key=lambda r: r.id), start=1)]
    actual = read_rows(verified.database)
    gates.append(
        Gate(
            "record_roundtrip",
            actual == expected,
            f"{len(actual)} Datensätze zurückgelesen" if actual == expected else "Datensätze weichen ab",
        )
    )
    return gates
