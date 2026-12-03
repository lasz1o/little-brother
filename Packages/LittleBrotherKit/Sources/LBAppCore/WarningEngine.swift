import Foundation
import LBDomain
import os

/// Ergebnisart einer Auswertung für die Diagnose.
public enum WarningOutcome: Hashable, Sendable {
    case disabled
    case unusableFix(FixAssessment)
    case quietHours
    case noHits
    case coolingDown
    case throttled
    case delivered
    case areaHintDelivered
    case deliveryFailed
    /// Kameradaten nicht lesbar (z. B. kein aktiver Pack).
    case dataUnavailable
}

/// Diagnose-Snapshot einer Auswertung: Zeit, Ergebnisart, Trefferzahl. Bewusst ohne Koordinaten und IDs.
public struct WarningEvaluationRecord: Hashable, Sendable {
    public var date: Date
    public var outcome: WarningOutcome
    /// Neue Treffer (nicht im Cooldown); beim Bereichshinweis die gemeldete Kamerazahl.
    public var hitCount: Int

    public init(date: Date, outcome: WarningOutcome, hitCount: Int) {
        self.date = date
        self.outcome = outcome
        self.hitCount = hitCount
    }
}

/// Wertet Fixes seriell aus und stellt Hinweise zu. Neuere Fixes ersetzen noch nicht
/// begonnene ältere („latest fix wins“); zu jedem Zeitpunkt läuft höchstens eine Auswertung, damit
/// Cooldown und Drosselung über `await`-Punkte hinweg konsistent bleiben.
public actor WarningEngine {
    static let candidateLimit = 500
    static let areaLimit = 2_000
    static let planningLimit = 20_000

    private static let logger = Logger(subsystem: "app.littlebrother", category: "warnings")

    /// Neueste Auswertung für die Diagnose; nur der jeweils letzte Wert wird gepuffert.
    public nonisolated let records: AsyncStream<WarningEvaluationRecord>
    private let recordsContinuation: AsyncStream<WarningEvaluationRecord>.Continuation

    private let cameras: any CameraQuerying
    private let notifier: any WarningNotifying
    private let cooldownStore: any CooldownPersisting
    private let clock: any WallClock
    private let calendar: Calendar

    private struct FixJob {
        var fix: LocationFix
        var settings: WarningSettings
        var trigger: WarningTrigger
    }

    private struct AreaJob {
        var region: MonitoringPlan.Region
        var fix: LocationFix?
        var settings: WarningSettings
    }

    private var cooldowns: CooldownState?
    private var pendingFix: FixJob?
    private var pendingAreas: [AreaJob] = []
    private var drainTask: Task<Void, Never>?
    /// Wird beim Zurücksetzen erhöht; laufende Zustellungen setzen danach keinen Cooldown mehr.
    private var generation = 0
    /// Nur für Sitzungsaufträge: Beenden einer Unterwegs-Sitzung lässt passive Aufträge unberührt.
    private var sessionGeneration = 0
    /// Nur für Bereichsaufträge: Abschalten der passiven Hinweise lässt laufende Sitzungsaufträge unberührt.
    private var areaGeneration = 0
    public private(set) var lastRecord: WarningEvaluationRecord?

    public init(
        cameras: any CameraQuerying,
        notifier: any WarningNotifying,
        cooldownStore: any CooldownPersisting,
        clock: any WallClock = SystemWallClock(),
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.cameras = cameras
        self.notifier = notifier
        self.cooldownStore = cooldownStore
        self.clock = clock
        self.calendar = calendar
        (records, recordsContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        recordsContinuation.finish()
    }

    // MARK: - Aufträge

    /// Reiht einen Fix ein. Ein noch wartender Fix wird ersetzt, sofern der neue nicht älter ist.
    public func submit(_ fix: LocationFix, settings: WarningSettings, trigger: WarningTrigger) {
        if let pending = pendingFix, fix.timestamp < pending.fix.timestamp { return }
        pendingFix = FixJob(fix: fix, settings: settings, trigger: trigger)
        startDrainingIfNeeded()
    }

    /// Eintritt in eine Kameragruppe im Modus „sparsam“: optional ein Fix, sonst ein Bereichshinweis.
    public func submitAreaEntry(_ region: MonitoringPlan.Region, fix: LocationFix?, settings: WarningSettings) {
        pendingAreas.append(AreaJob(region: region, fix: fix, settings: settings))
        startDrainingIfNeeded()
    }

    /// Verwirft wartende Sitzungs-Fixes und lässt eine laufende Sitzungsauswertung verfallen,
    /// damit nach „Beenden“ kein verspäteter Hinweis mehr zugestellt wird. Cooldowns und passive
    /// Aufträge bleiben unberührt.
    public func cancelSessionJobs() {
        sessionGeneration += 1
        if pendingFix?.trigger == .session {
            pendingFix = nil
        }
    }

    /// Verwirft wartende Bereichsaufträge und lässt laufende verfallen (Ausschalten der passiven
    /// Hinweise, auch bei laufender Sitzung). Cooldowns bleiben erhalten.
    public func cancelAreaJobs() {
        areaGeneration += 1
        pendingAreas.removeAll()
    }

    public var isIdle: Bool { drainTask == nil }

    public func waitUntilIdle() async {
        while let task = drainTask {
            await task.value
        }
    }

    /// Löscht Cooldowns und Drosselung, verwirft wartende Aufträge (Abschalten/Datenschutz-Reset).
    public func clearCooldowns() {
        generation += 1
        sessionGeneration += 1
        areaGeneration += 1
        pendingFix = nil
        pendingAreas.removeAll()
        cooldowns = CooldownState()
        lastRecord = nil
        do {
            try cooldownStore.removeAll()
        } catch {
            Self.logger.error("Cooldowns konnten nicht gelöscht werden")
        }
    }

    /// Entfernt abgelaufene Sperrzeiten auch aus der Datei; ohne gültigen Eintrag wird sie gelöscht.
    /// Sonst bliebe nach einer Sitzung eine Liste passierter Kameras liegen, bis der nächste Hinweis
    /// sie überschreibt.
    public func purgeExpiredCooldowns() {
        storeCooldowns(currentCooldowns(now: clock.now))
    }

    /// Hinweisfähige Kameras im Planungsradius → Regionsplan. Läuft außerhalb des Actors.
    public nonisolated func makePlan(origin: Coordinate, settings: WarningSettings) async throws -> MonitoringPlan? {
        let nearby = try await cameras.cameras(
            near: origin,
            radiusMeters: RegionPlanner.planningRadiusMeters,
            filter: settings.filter,
            limit: Self.planningLimit
        )
        return RegionPlanner.plan(
            origin: origin,
            cameras: nearby.map(\.camera).filter(settings.isWarnable),
            warningRadiusMeters: settings.radius.meters
        )
    }

    public nonisolated func sendTestHint(settings: WarningSettings) async -> Bool {
        do {
            try await notifier.deliverTestHint(settings: settings)
            return true
        } catch {
            Self.logger.error("Testhinweis wurde nicht angenommen")
            return false
        }
    }

    // MARK: - Abarbeitung

    private func startDrainingIfNeeded() {
        guard drainTask == nil else { return }
        drainTask = Task { await self.drain() }
    }

    private func drain() async {
        while true {
            if !pendingAreas.isEmpty {
                await process(pendingAreas.removeFirst())
            } else if let job = pendingFix {
                pendingFix = nil
                await process(job)
            } else {
                break
            }
        }
        drainTask = nil
    }

    @discardableResult
    private func process(_ job: FixJob) async -> WarningOutcome? {
        let generation = self.generation
        let sessionGeneration = self.sessionGeneration
        var isCurrent: Bool {
            generation == self.generation && (job.trigger != .session || sessionGeneration == self.sessionGeneration)
        }
        guard job.settings.isActive(for: job.trigger) else { return record(.disabled, hitCount: 0) }
        let assessment = WarningEvaluator.assess(job.fix, radiusMeters: job.settings.radius.meters, now: clock.now)
        guard assessment == .usable else { return record(.unusableFix(assessment), hitCount: 0) }

        let candidates: [Camera]
        do {
            candidates = try await cameras.cameras(
                near: job.fix.coordinate,
                radiusMeters: WarningEvaluator.candidateSearchRadius(for: job.fix, settings: job.settings),
                filter: job.settings.filter,
                limit: Self.candidateLimit
            ).map(\.camera)
        } catch {
            return record(.dataUnavailable, hitCount: 0)
        }
        guard isCurrent else { return nil }

        let now = clock.now
        let evaluation = WarningEvaluator.evaluate(
            fix: job.fix,
            candidates: candidates,
            settings: job.settings,
            trigger: job.trigger,
            cooldowns: currentCooldowns(now: now),
            now: now,
            calendar: calendar
        )
        switch evaluation {
        case .disabled: return record(.disabled, hitCount: 0)
        case .unusableFix(let assessment): return record(.unusableFix(assessment), hitCount: 0)
        case .quietHours: return record(.quietHours, hitCount: 0)
        case .noHits: return record(.noHits, hitCount: 0)
        case .coolingDown: return record(.coolingDown, hitCount: 0)
        case .throttled(let hits): return record(.throttled, hitCount: hits.count)
        case .alert(let alert):
            do {
                try await notifier.deliver(alert: alert, settings: job.settings)
            } catch {
                Self.logger.error("Hinweis wurde nicht angenommen; kein Cooldown gesetzt")
                return record(.deliveryFailed, hitCount: alert.hits.count)
            }
            guard isCurrent else { return nil }
            var state = currentCooldowns(now: clock.now)
            state.record(alert, cooldown: job.settings.cooldown.seconds)
            storeCooldowns(state)
            return record(.delivered, hitCount: alert.hits.count)
        }
    }

    private func process(_ job: AreaJob) async {
        // Vor dem Fix-Teil lesen: Wird währenddessen abgeschaltet, endet der Auftrag ohne Bereichshinweis.
        let generation = (self.generation, areaGeneration)
        var isCurrent: Bool { generation == (self.generation, areaGeneration) }
        if let fix = job.fix {
            let outcome = await process(FixJob(fix: fix, settings: job.settings, trigger: .passive))
            if outcome == .delivered { return }
        }
        guard isCurrent else { return }
        guard job.settings.isActive(for: .passive) else {
            record(.disabled, hitCount: 0)
            return
        }
        if let quietHours = job.settings.quietHours, quietHours.contains(clock.now, calendar: calendar) {
            record(.quietHours, hitCount: 0)
            return
        }

        let inArea: [Camera]
        do {
            inArea = try await cameras.cameras(
                near: job.region.center,
                radiusMeters: job.region.radiusMeters,
                filter: job.settings.filter,
                limit: Self.areaLimit
            ).map(\.camera).filter(job.settings.isWarnable)
        } catch {
            record(.dataUnavailable, hitCount: 0)
            return
        }
        guard isCurrent else { return }

        let now = clock.now
        let state = currentCooldowns(now: now)
        guard !inArea.isEmpty else {
            record(.noHits, hitCount: 0)
            return
        }
        let freshCount = inArea.count(where: { !state.isCoolingDown($0.id, now: now) })
        guard freshCount > 0 else {
            record(.coolingDown, hitCount: 0)
            return
        }
        guard !state.isThrottled(now: now) else {
            record(.throttled, hitCount: freshCount)
            return
        }
        do {
            try await notifier.deliverAreaHint(cameraCount: inArea.count, settings: job.settings)
        } catch {
            Self.logger.error("Bereichshinweis wurde nicht angenommen; kein Cooldown gesetzt")
            record(.deliveryFailed, hitCount: inArea.count)
            return
        }
        guard isCurrent else { return }
        var updated = currentCooldowns(now: clock.now)
        updated.record(cameraIDs: inArea.map(\.id), at: now, cooldown: job.settings.cooldown.seconds)
        storeCooldowns(updated)
        record(.areaHintDelivered, hitCount: inArea.count)
    }

    // MARK: - Zustand

    private func currentCooldowns(now: Date) -> CooldownState {
        var state = cooldowns ?? cooldownStore.load(now: now)
        state.purgeExpired(now: now)
        cooldowns = state
        return state
    }

    private func storeCooldowns(_ state: CooldownState) {
        cooldowns = state
        do {
            try cooldownStore.save(state, now: clock.now)
        } catch {
            // Im Speicher bleibt der Cooldown wirksam; nur ein Neustart könnte ihn verlieren.
            Self.logger.error("Cooldowns konnten nicht gespeichert werden")
        }
    }

    @discardableResult
    private func record(_ outcome: WarningOutcome, hitCount: Int) -> WarningOutcome {
        let entry = WarningEvaluationRecord(date: clock.now, outcome: outcome, hitCount: hitCount)
        lastRecord = entry
        recordsContinuation.yield(entry)
        return outcome
    }
}
