import Foundation
import LBDomain
import Observation

/// Grund, warum Hinweise nur eingeschränkt oder gar nicht möglich sind.
public enum WarningLimitation: String, Hashable, Sendable, CaseIterable {
    case locationDenied
    case locationServicesOff
    case approximateLocation
    case alwaysNotGranted
    case notificationsDenied
    case lowPowerMode
    case backgroundRefreshOff
    /// Region-Monitoring ist vor der ersten Entsperrung nach einem Neustart nicht verfügbar.
    case protectedDataUnavailable
    case locationUnavailable
    /// iOS hält die App nicht für „in Verwendung“; Updates pausieren.
    case notInUse
    case monitoringUnavailable
    case dataUnavailable
}

public enum WarningSessionState: Hashable, Sendable {
    case inactive
    case starting(travelMode: TravelMode)
    case active(since: Date, travelMode: TravelMode)
    case limited(since: Date, travelMode: TravelMode, reasons: Set<WarningLimitation>)

    public var isRunning: Bool { self != .inactive }

    public var travelMode: TravelMode? {
        switch self {
        case .inactive: nil
        case .starting(let mode), .active(_, let mode), .limited(_, let mode, _): mode
        }
    }

    public var since: Date? {
        switch self {
        case .inactive, .starting: nil
        case .active(let since, _), .limited(let since, _, _): since
        }
    }

    public var limitations: Set<WarningLimitation> {
        if case .limited(_, _, let reasons) = self { return reasons }
        return []
    }
}

public enum PassiveMonitoringState: Hashable, Sendable {
    case off
    case active
    case limited(Set<WarningLimitation>)

    public var isEnabled: Bool { self != .off }

    public var limitations: Set<WarningLimitation> {
        if case .limited(let reasons) = self { return reasons }
        return []
    }
}

public enum WarningSessionEndReason: Hashable, Sendable {
    case manual
    case timeLimit
    case authorizationRevoked
    case disabled
}

public enum WarningSessionStartResult: Hashable, Sendable {
    case started
    case disabled
    case locationDenied
    case notificationsDenied
}

public enum PassiveEnableResult: Hashable, Sendable {
    case enabled
    /// Eingeschaltet, aber „Immer“ fehlt – der Status zeigt „eingeschränkt“.
    case enabledWithoutAlways
    case disabled
    case locationDenied
}

/// Steuert Unterwegs-Sitzung und passive Überwachung. Positionen werden nur
/// flüchtig an die `WarningEngine` gereicht; persistiert werden nur Sitzungsflag und Cooldowns.
@MainActor
@Observable
public final class WarningController {
    public nonisolated static let maximumSessionDuration: TimeInterval = 8 * 60 * 60
    public static let balancedTrackingLimit: TimeInterval = 10 * 60
    static let planningFixTimeout: Duration = .seconds(20)
    static let planningMaxAccuracy: Double = 500
    static let planningMaxFixAge: TimeInterval = 120

    public private(set) var settings: WarningSettings
    public private(set) var sessionState: WarningSessionState = .inactive
    public private(set) var passiveState: PassiveMonitoringState = .off
    public private(set) var locationAccess: LocationAccess
    public private(set) var notificationAuthorization: NotificationAuthorization = .notDetermined
    public private(set) var systemConditions: SystemConditions
    public private(set) var monitoredRegionCount = 0
    public private(set) var lastEvaluation: WarningEvaluationRecord?
    /// Genauigkeit des letzten Fixes in Metern (Diagnose); die Position selbst wird nicht gehalten.
    public private(set) var lastFixAccuracy: Double?
    public private(set) var isStationary = false
    public private(set) var isPassiveTracking = false
    public private(set) var lastSessionEnd: WarningSessionEndReason?
    /// Start der laufenden Unterwegs-Sitzung (auch während `.starting`); `nil` ohne Sitzung.
    public private(set) var sessionStartedAt: Date?
    /// Geplantes Ende der laufenden Unterwegs-Sitzung; `nil` ohne Sitzung.
    public private(set) var sessionEndsAt: Date?
    /// Zugestellte Hinweise der laufenden Sitzung; übersteht einen Neustart der App.
    public private(set) var sessionHintCount = 0
    /// Zeitpunkt des letzten Hinweises der Sitzung in dieser Prozesslaufzeit (nicht persistiert).
    public private(set) var lastSessionHintAt: Date?

    private enum MonitorState {
        case closed
        case opening
        case open
    }

    private let preferences: PreferencesStore
    private let platform: WarningPlatform
    private let engine: WarningEngine
    private let sessionStore: WarningSessionStore
    private let clock: any WallClock
    private let calendar: Calendar
    private let sleep: @Sendable (Duration) async throws -> Void
    private let prepareCameraData: @Sendable () async -> Bool

    @ObservationIgnored private var activeSession: WarningSessionRecord?
    @ObservationIgnored private var hasSessionUpdate = false
    @ObservationIgnored private var liveConditions: LiveLocationConditions = []
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var autoStopTask: Task<Void, Never>?

    @ObservationIgnored private var plan: MonitoringPlan?
    @ObservationIgnored private var passiveGeneration = 0
    @ObservationIgnored private var monitorState = MonitorState.closed
    @ObservationIgnored private var monitorIssues: Set<RegionMonitorIssue> = []
    @ObservationIgnored private var planningIssue: WarningLimitation?
    @ObservationIgnored private var replanTask: Task<Void, Never>?
    @ObservationIgnored private var replanRequested = false
    @ObservationIgnored private var replanFix: LocationFix?
    @ObservationIgnored private var trackingTask: Task<Void, Never>?
    @ObservationIgnored private var trackingTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var trackingToken: UUID?

    @ObservationIgnored private var observerTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var hasResumed = false
    /// Start ohne geschützte Daten (z. B. vor der ersten Entsperrung): gespeicherter Zustand wird
    /// beim nächsten Verfügbarwerden erneut gelesen.
    @ObservationIgnored private var resumesWhenProtectedDataAvailable = false
    @ObservationIgnored private var isPreparingCameraData = false
    @ObservationIgnored private var hasPreparedCameraData = false

    /// `prepareCameraData` öffnet bei Hintergrundstarts ohne Oberfläche die Kameradaten
    /// (z. B. `PackManager.bootstrap()`); `true` bei Erfolg.
    public init(
        preferences: PreferencesStore,
        cameras: any CameraQuerying,
        platform: WarningPlatform,
        cooldownStore: any CooldownPersisting,
        sessionStore: WarningSessionStore,
        prepareCameraData: @escaping @Sendable () async -> Bool = { true },
        clock: any WallClock = SystemWallClock(),
        calendar: Calendar = .autoupdatingCurrent,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.preferences = preferences
        self.platform = platform
        self.sessionStore = sessionStore
        self.prepareCameraData = prepareCameraData
        self.clock = clock
        self.calendar = calendar
        self.sleep = sleep
        self.engine = WarningEngine(
            cameras: cameras,
            notifier: platform.notifier,
            cooldownStore: cooldownStore,
            clock: clock,
            calendar: calendar
        )
        settings = preferences.warningSettings
        locationAccess = platform.location.access
        systemConditions = platform.system.conditions
    }

    isolated deinit {
        for task in observerTasks { task.cancel() }
        sessionTask?.cancel()
        autoStopTask?.cancel()
        replanTask?.cancel()
        trackingTask?.cancel()
        trackingTimeoutTask?.cancel()
    }

    // MARK: - Start

    /// Bei jedem Prozessstart sofort aus `application(_:didFinishLaunchingWithOptions:)` aufrufen,
    /// auch bei Hintergrundstarts ohne UI: Sitzungen werden synchron neu gehalten, Monitor und
    /// Live-Updates danach asynchron wieder aufgenommen.
    public func resumeAfterLaunch() {
        guard !hasResumed else { return }
        hasResumed = true
        startObserversIfNeeded()
        systemConditions = platform.system.conditions
        // Vor der ersten Entsperrung liefert UserDefaults nur Standardwerte; dann wird nach dem
        // Entsperren erneut gelesen (bei bloß gesperrtem Gerät ist der Zustand schon jetzt lesbar).
        resumesWhenProtectedDataAvailable = !systemConditions.isProtectedDataAvailable
        resumeStoredState()
        Task { await self.refreshNotificationAuthorization() }
        // Vor der ersten Entsperrung ist die Datei nicht lesbar; ein leerer Stand dürfte sie nicht löschen.
        if systemConditions.isProtectedDataAvailable {
            Task { await engine.purgeExpiredCooldowns() }
        }
    }

    /// Nimmt gespeicherte Sitzung und passive Überwachung auf. Idempotent: Laufendes bleibt unverändert.
    private func resumeStoredState() {
        settings = preferences.warningSettings
        locationAccess = platform.location.access

        if activeSession == nil, let record = sessionStore.record {
            let elapsed = clock.now.timeIntervalSince(record.startedAt)
            let limit = min(record.duration, Self.maximumSessionDuration)
            let isCurrent = elapsed >= 0 && elapsed < limit
            if isCurrent, settings.isEnabled, locationAccess.authorization.allowsForegroundUse {
                platform.sessions.beginSession(.travel)
                runSession(record)
            } else {
                sessionStore.record = nil
                lastSessionEnd = !isCurrent ? .timeLimit : (settings.isEnabled ? .authorizationRevoked : .disabled)
            }
        }

        if settings.isActive(for: .passive) {
            platform.sessions.beginSession(.passive)
            updatePassiveState()
            if monitorState == .closed {
                Task { await self.openMonitorAndPlan() }
            }
        }

        if activeSession != nil || settings.isActive(for: .passive) {
            prepareCameraDataIfNeeded()
        }
    }

    /// Ohne Oberfläche öffnet sonst niemand die Kameradaten; danach wird mit ihnen neu geplant.
    private func prepareCameraDataIfNeeded() {
        guard !hasPreparedCameraData, !isPreparingCameraData else { return }
        isPreparingCameraData = true
        let prepare = prepareCameraData
        Task { [weak self] in
            let isReady = await prepare()
            guard let self else { return }
            self.isPreparingCameraData = false
            guard isReady else { return }
            self.hasPreparedCameraData = true
            self.dataDidChange()
        }
    }

    private func startObserversIfNeeded() {
        guard observerTasks.isEmpty else { return }
        let accessChanges = platform.location.accessChanges()
        let systemChanges = platform.system.changes()
        let records = engine.records
        let regionEvents = platform.regionMonitor.events
        observerTasks = [
            Task { [weak self] in
                for await access in accessChanges { self?.handleAccessChange(access) }
            },
            Task { [weak self] in
                for await _ in systemChanges { await self?.handleSystemChange() }
            },
            Task { [weak self] in
                for await record in records { self?.handleEvaluation(record) }
            },
            Task { [weak self] in
                for await event in regionEvents { await self?.handleRegionEvent(event) }
            },
        ]
    }

    // MARK: - Berechtigungen (für die Primer-Abläufe der UI)

    @discardableResult
    public func requestLocationAuthorization() async -> LocationAccess {
        startObserversIfNeeded()
        let access = await platform.location.requestWhenInUse()
        locationAccess = access
        updateStates()
        return access
    }

    @discardableResult
    public func requestNotificationAuthorization() async -> NotificationAuthorization {
        var authorization = await platform.notifier.authorization()
        if authorization == .notDetermined {
            authorization = await platform.notifier.requestAuthorization()
        }
        notificationAuthorization = authorization
        updateStates()
        return authorization
    }

    public func refreshNotificationAuthorization() async {
        notificationAuthorization = await platform.notifier.authorization()
        updateStates()
    }

    // MARK: - Unterwegs-Sitzung

    /// Startet die Sitzung im Vordergrund. Fragt fehlende Berechtigungen an (die UI zeigt vorher die
    /// Primer); volle Genauigkeit fordert die gehaltene `CLServiceSession` über ihren Purpose-Key an.
    @discardableResult
    public func startSession(
        travelMode: TravelMode,
        duration: WarningSessionDuration? = nil
    ) async -> WarningSessionStartResult {
        startObserversIfNeeded()
        guard settings.isEnabled else { return .disabled }
        var access = platform.location.access
        if access.authorization == .notDetermined {
            access = await platform.location.requestWhenInUse()
        }
        locationAccess = access
        guard access.authorization.allowsForegroundUse else {
            updateStates()
            return .locationDenied
        }
        guard await requestNotificationAuthorization().allowsDelivery else { return .notificationsDenied }

        let selectedDuration = duration ?? settings.sessionDuration
        if settings.travelMode != travelMode || settings.sessionDuration != selectedDuration {
            settings.travelMode = travelMode
            settings.sessionDuration = selectedDuration
            preferences.warningSettings = settings
        }
        let record = WarningSessionRecord(
            startedAt: clock.now,
            travelMode: travelMode,
            duration: selectedDuration.seconds
        )
        sessionStore.record = record
        sessionStore.hintCount = 0
        platform.sessions.beginSession(.travel)
        runSession(record)
        // Die Sitzung wertet jeden Fix aus; eine passive Verfolgung wäre doppelt.
        stopTracking()
        return .started
    }

    public func stopSession() {
        endSession(reason: .manual)
    }

    /// Beim Beenden der App durch den Nutzer (`applicationWillTerminate`, z. B. Wegwischen aus dem
    /// App-Umschalter): beendet die aktive Unterwegs-Sitzung und löscht das Sitzungsflag, damit sie
    /// beim nächsten Öffnen nicht still wieder anläuft. Die passive Überwachung bleibt
    /// davon unberührt.
    public func endSessionBeforeTermination() {
        endSession(reason: .manual)
        sessionStore.record = nil
    }

    private func runSession(_ record: WarningSessionRecord) {
        sessionTask?.cancel()
        activeSession = record
        sessionStartedAt = record.startedAt
        sessionEndsAt = record.endsAt
        sessionHintCount = sessionStore.hintCount
        lastSessionHintAt = nil
        hasSessionUpdate = false
        liveConditions = []
        isStationary = false
        lastSessionEnd = nil
        sessionState = .starting(travelMode: record.travelMode)
        let updates = platform.liveLocation.liveUpdates(.session(record.travelMode))
        sessionTask = Task { [weak self] in
            for await update in updates {
                guard let self, !Task.isCancelled else { return }
                await self.handleSessionUpdate(update, record: record)
            }
        }
        scheduleAutoStop(for: record)
    }

    private func handleSessionUpdate(_ update: LiveLocationUpdate, record: WarningSessionRecord) async {
        guard activeSession == record else { return }
        if clock.now.timeIntervalSince(record.startedAt) >= min(record.duration, Self.maximumSessionDuration) {
            endSession(reason: .timeLimit)
            return
        }
        if update.conditions.revokesAuthorization {
            endSession(reason: .authorizationRevoked)
            return
        }
        hasSessionUpdate = true
        liveConditions = update.conditions
        isStationary = update.conditions.contains(.stationary)
        if let fix = update.fix {
            lastFixAccuracy = fix.horizontalAccuracy
            await engine.submit(fix, settings: settings, trigger: .session)
            considerReplan(after: fix)
        }
        updateSessionState()
    }

    private func scheduleAutoStop(for record: WarningSessionRecord) {
        autoStopTask?.cancel()
        let limit = min(record.duration, Self.maximumSessionDuration)
        let remaining = max(0, limit - clock.now.timeIntervalSince(record.startedAt))
        let sleep = self.sleep
        autoStopTask = Task { [weak self] in
            do {
                try await sleep(.seconds(remaining))
            } catch {
                return
            }
            guard let self, self.activeSession == record else { return }
            self.endSession(reason: .timeLimit)
        }
    }

    private func endSession(reason: WarningSessionEndReason) {
        guard activeSession != nil || sessionState != .inactive else { return }
        sessionTask?.cancel()
        sessionTask = nil
        autoStopTask?.cancel()
        autoStopTask = nil
        platform.sessions.endSession(.travel)
        sessionStore.record = nil
        activeSession = nil
        sessionStartedAt = nil
        sessionEndsAt = nil
        sessionHintCount = 0
        lastSessionHintAt = nil
        liveConditions = []
        isStationary = false
        sessionState = .inactive
        lastSessionEnd = reason
        Task {
            await engine.cancelSessionJobs()
            await engine.purgeExpiredCooldowns()
        }
    }

    private func updateSessionState() {
        guard let record = activeSession else {
            sessionState = .inactive
            return
        }
        let reasons = sessionLimitations()
        if reasons.isEmpty {
            sessionState = hasSessionUpdate
                ? .active(since: record.startedAt, travelMode: record.travelMode)
                : .starting(travelMode: record.travelMode)
        } else {
            sessionState = .limited(since: record.startedAt, travelMode: record.travelMode, reasons: reasons)
        }
    }

    private func sessionLimitations() -> Set<WarningLimitation> {
        var reasons = Set<WarningLimitation>()
        if !locationAccess.isFullAccuracy || liveConditions.contains(.accuracyLimited) {
            reasons.insert(.approximateLocation)
        }
        if notificationAuthorization == .denied { reasons.insert(.notificationsDenied) }
        if liveConditions.contains(.locationUnavailable) { reasons.insert(.locationUnavailable) }
        if !liveConditions.isDisjoint(with: [.insufficientlyInUse, .serviceSessionRequired]) {
            reasons.insert(.notInUse)
        }
        if let record = activeSession, let lastEvaluation, lastEvaluation.outcome == .dataUnavailable,
           lastEvaluation.date >= record.startedAt
        {
            reasons.insert(.dataUnavailable)
        }
        return reasons
    }

    // MARK: - Passive Überwachung

    /// Schaltet die passive Überwachung im Vordergrund ein: „Immer“ anfragen (nach „Beim Verwenden“),
    /// `CLServiceSession(.always)` halten, Monitor öffnen und planen.
    @discardableResult
    public func enablePassive() async -> PassiveEnableResult {
        startObserversIfNeeded()
        guard settings.isEnabled else { return .disabled }
        var access = platform.location.access
        if access.authorization == .notDetermined {
            access = await platform.location.requestWhenInUse()
        }
        guard access.authorization.allowsForegroundUse else {
            locationAccess = access
            updateStates()
            return .locationDenied
        }
        if access.authorization == .whenInUse {
            access = await platform.location.requestAlways()
        }
        locationAccess = access
        await requestNotificationAuthorization()

        if !settings.passiveMonitoringEnabled {
            settings.passiveMonitoringEnabled = true
            preferences.warningSettings = settings
        }
        platform.sessions.beginSession(.passive)
        planningIssue = nil
        updatePassiveState()
        await openMonitorAndPlan()
        return access.authorization == .always ? .enabled : .enabledWithoutAlways
    }

    /// Bedingungen entfernen, Sitzung freigeben, ausstehende Hinweise löschen.
    /// Cooldowns werden gelöscht, sofern keine Unterwegs-Sitzung sie noch braucht.
    public func disablePassive() async {
        if settings.passiveMonitoringEnabled {
            settings.passiveMonitoringEnabled = false
            preferences.warningSettings = settings
        }
        await tearDownPassive(clearCooldowns: activeSession == nil)
    }

    /// Nach einem Pack-Wechsel aufrufen: Der Plan wird mit den neuen Daten neu erstellt.
    public func dataDidChange() {
        requestReplan(fix: nil)
    }

    private func tearDownPassive(clearCooldowns: Bool) async {
        passiveGeneration += 1
        // Zuerst laufende Bereichsaufträge stoppen, dann Mitteilungen entfernen; sonst könnte ein
        // gerade ausgewerteter Eintritt danach noch einen Hinweis zustellen.
        await engine.cancelAreaJobs()
        stopTracking()
        replanRequested = false
        replanFix = nil
        plan = nil
        planningIssue = nil
        monitorIssues = []
        platform.sessions.endSession(.passive)
        await platform.regionMonitor.removeAll()
        monitoredRegionCount = 0
        await platform.notifier.removeAll()
        if clearCooldowns {
            await engine.clearCooldowns()
        }
        updatePassiveState()
    }

    private func openMonitorAndPlan() async {
        switch monitorState {
        case .open:
            break
        case .opening:
            // Ein anderer Aufruf öffnet bereits und plant danach.
            return
        case .closed:
            monitorState = .opening
            updatePassiveState()
            await platform.regionMonitor.start()
            monitorState = .open
        }
        guard settings.isActive(for: .passive) else { return }
        monitoredRegionCount = await platform.regionMonitor.monitoredIdentifiers().count
        updatePassiveState()
        requestReplan(fix: nil)
    }

    private func requestReplan(fix: LocationFix?) {
        guard settings.isActive(for: .passive) else { return }
        if let fix { replanFix = fix }
        replanRequested = true
        guard replanTask == nil else { return }
        replanTask = Task { [weak self] in
            while let self, self.replanRequested {
                self.replanRequested = false
                let fix = self.replanFix
                self.replanFix = nil
                await self.replan(using: fix)
            }
            self?.replanTask = nil
        }
    }

    private func replan(using providedFix: LocationFix?) async {
        let generation = passiveGeneration
        guard settings.isActive(for: .passive), monitorState == .open else { return }
        var fix = providedFix.flatMap { isUsableForPlanning($0) ? $0 : nil }
        if fix == nil {
            // Die Planung braucht nur ≤ 500 m; nicht auf einen 100-m-Fix warten.
            fix = await platform.location.currentFix(timeout: Self.planningFixTimeout, acceptableAccuracy: Self.planningMaxAccuracy)
        }
        guard generation == passiveGeneration else { return }
        guard let fix, isUsableForPlanning(fix) else {
            planningIssue = .locationUnavailable
            updatePassiveState()
            return
        }
        let newPlan: MonitoringPlan?
        do {
            newPlan = try await engine.makePlan(origin: fix.coordinate, settings: settings)
        } catch {
            planningIssue = .dataUnavailable
            updatePassiveState()
            return
        }
        guard generation == passiveGeneration, let newPlan else { return }
        await platform.regionMonitor.apply(newPlan)
        guard generation == passiveGeneration else {
            // Während des Abgleichs abgeschaltet: nichts registriert zurücklassen.
            await platform.regionMonitor.removeAll()
            return
        }
        plan = newPlan
        planningIssue = nil
        monitoredRegionCount = await platform.regionMonitor.monitoredIdentifiers().count
        updatePassiveState()

        // Wer schon in einer Gruppe ist, bekommt sonst kein Eintrittsereignis.
        if let group = newPlan.groups(containing: fix.coordinate).first {
            await handleGroupEntry(group, fix: fix)
        }
    }

    private func isUsableForPlanning(_ fix: LocationFix) -> Bool {
        let age = clock.now.timeIntervalSince(fix.timestamp)
        return fix.coordinate.isValid
            && fix.horizontalAccuracy >= 0
            && fix.horizontalAccuracy <= Self.planningMaxAccuracy
            && age <= Self.planningMaxFixAge
            && age >= -WarningEvaluator.maxFutureSkew
    }

    /// Verlässt ein Fix die Refresh-Region, wird neu geplant.
    private func considerReplan(after fix: LocationFix) {
        guard settings.isActive(for: .passive), let plan, isUsableForPlanning(fix),
              !plan.refreshRegion.contains(fix.coordinate)
        else { return }
        requestReplan(fix: fix)
    }

    private func handleRegionEvent(_ event: RegionMonitorEvent) async {
        monitorIssues = event.issues
        updatePassiveState()
        guard settings.isActive(for: .passive) else { return }
        // Veraltete Kennungen ignorieren; der nächste Abgleich entfernt sie.
        if let plan, plan.region(id: event.regionID) == nil { return }
        switch (event.kind, event.transition) {
        case (.refresh?, .exited):
            requestReplan(fix: nil)
        case (.cameraGroup?, .entered):
            if let region = event.region ?? plan?.region(id: event.regionID) {
                await handleGroupEntry(region, fix: nil)
            } else {
                requestReplan(fix: nil)
            }
        case (.cameraGroup?, .exited):
            // Mit Plan entscheidet der Fix über das Ende der Verfolgung, ohne Plan das Ereignis.
            if plan == nil { stopTracking() }
        default:
            break
        }
    }

    private func handleGroupEntry(_ region: MonitoringPlan.Region, fix: LocationFix?) async {
        guard settings.isActive(for: .passive), activeSession == nil, !isInQuietHours else { return }
        switch settings.batteryMode {
        case .economy:
            var fix = fix
            if fix == nil {
                fix = await platform.location.currentFix(timeout: Self.planningFixTimeout)
            }
            guard settings.isActive(for: .passive), activeSession == nil else { return }
            await engine.submitAreaEntry(region, fix: fix, settings: settings)
            if let fix { considerReplan(after: fix) }
        case .balanced:
            startTracking(limit: Self.balancedTrackingLimit)
        case .precise:
            startTracking(limit: nil)
        }
    }

    private var isInQuietHours: Bool {
        settings.quietHours?.contains(clock.now, calendar: calendar) ?? false
    }

    private func startTracking(limit: TimeInterval?) {
        guard trackingTask == nil else { return }
        let token = UUID()
        trackingToken = token
        isPassiveTracking = true
        let deadline = limit.map { clock.now.addingTimeInterval($0) }
        let updates = platform.liveLocation.liveUpdates(.passive)
        trackingTask = Task { [weak self] in
            for await update in updates {
                guard let self, !Task.isCancelled else { return }
                guard await self.continueTracking(with: update, deadline: deadline) else { break }
            }
            self?.trackingDidEnd(token)
        }
        if let limit {
            let sleep = self.sleep
            trackingTimeoutTask = Task { [weak self] in
                do {
                    try await sleep(.seconds(limit))
                } catch {
                    return
                }
                self?.trackingDidEnd(token)
            }
        }
    }

    /// `false` beendet die Verfolgung.
    private func continueTracking(with update: LiveLocationUpdate, deadline: Date?) async -> Bool {
        guard settings.isActive(for: .passive), settings.batteryMode != .economy, activeSession == nil,
              !isInQuietHours, !update.conditions.revokesAuthorization
        else { return false }
        if let deadline, clock.now >= deadline { return false }
        guard let fix = update.fix else { return true }
        lastFixAccuracy = fix.horizontalAccuracy
        await engine.submit(fix, settings: settings, trigger: .passive)
        considerReplan(after: fix)
        if let plan, fix.horizontalAccuracy <= WarningEvaluator.maxUsableAccuracy,
           plan.groups(containing: fix.coordinate).isEmpty
        {
            return false
        }
        return true
    }

    private func trackingDidEnd(_ token: UUID) {
        guard trackingToken == token else { return }
        stopTracking()
    }

    private func stopTracking() {
        trackingTask?.cancel()
        trackingTask = nil
        trackingTimeoutTask?.cancel()
        trackingTimeoutTask = nil
        trackingToken = nil
        isPassiveTracking = false
    }

    private func updatePassiveState() {
        guard settings.isActive(for: .passive) else {
            passiveState = .off
            return
        }
        var reasons = Set<WarningLimitation>()
        switch locationAccess.authorization {
        case .always: break
        case .whenInUse: reasons.insert(.alwaysNotGranted)
        case .notDetermined, .denied, .restricted: reasons.insert(.locationDenied)
        }
        if !locationAccess.isFullAccuracy || monitorIssues.contains(.accuracyLimited) {
            reasons.insert(.approximateLocation)
        }
        if notificationAuthorization == .denied { reasons.insert(.notificationsDenied) }
        if systemConditions.isLowPowerModeEnabled { reasons.insert(.lowPowerMode) }
        if systemConditions.backgroundRefresh != .available { reasons.insert(.backgroundRefreshOff) }
        if monitorState != .open, !systemConditions.isProtectedDataAvailable {
            reasons.insert(.protectedDataUnavailable)
        }
        if !monitorIssues.isDisjoint(with: [.persistenceUnavailable, .conditionLimitExceeded, .conditionUnsupported]) {
            reasons.insert(.monitoringUnavailable)
        }
        if !monitorIssues.isDisjoint(with: [.insufficientlyInUse, .serviceSessionRequired]) {
            reasons.insert(.notInUse)
        }
        if monitorIssues.contains(.authorizationDenied) { reasons.insert(.locationDenied) }
        if monitorIssues.contains(.locationServicesOff) { reasons.insert(.locationServicesOff) }
        if let planningIssue { reasons.insert(planningIssue) }
        passiveState = reasons.isEmpty ? .active : .limited(reasons)
    }

    // MARK: - Ereignisse

    private func handleAccessChange(_ access: LocationAccess) {
        let previous = locationAccess
        locationAccess = access
        if activeSession != nil, !access.authorization.allowsForegroundUse {
            endSession(reason: .authorizationRevoked)
        }
        if settings.isActive(for: .passive), previous != access {
            if access.authorization.allowsForegroundUse {
                requestReplan(fix: nil)
            } else {
                stopTracking()
            }
        }
        updateStates()
    }

    private func handleSystemChange() async {
        systemConditions = platform.system.conditions
        if resumesWhenProtectedDataAvailable, systemConditions.isProtectedDataAvailable {
            resumesWhenProtectedDataAvailable = false
            resumeStoredState()
        }
        await refreshNotificationAuthorization()
    }

    private func handleEvaluation(_ record: WarningEvaluationRecord) {
        lastEvaluation = record
        // Während einer Sitzung ruht die passive Verfolgung; zugestellte Hinweise gehören zur Sitzung.
        if record.outcome == .delivered, let session = activeSession, record.date >= session.startedAt {
            sessionHintCount += 1
            lastSessionHintAt = record.date
            sessionStore.hintCount = sessionHintCount
        }
        // Mitteilungen können im Hintergrund ausgeschaltet worden sein; sonst bliebe der Status bis zur
        // Rückkehr in die App „Hinweise an“.
        if record.outcome == .deliveryFailed {
            Task { await refreshNotificationAuthorization() }
        }
        updateSessionState()
    }

    private func updateStates() {
        updateSessionState()
        updatePassiveState()
    }

    // MARK: - Einstellungen

    /// Ändert die Einstellungen. Die passive Überwachung wird nur über `enablePassive()` bzw.
    /// `disablePassive()` geschaltet, weil dafür Berechtigungen und Systemsitzungen nötig sind.
    public func updateSettings(_ update: (inout WarningSettings) -> Void) {
        var updated = settings
        update(&updated)
        updated.passiveMonitoringEnabled = settings.passiveMonitoringEnabled
        guard updated != settings else { return }
        let previous = settings
        settings = updated
        preferences.warningSettings = updated

        if !updated.isEnabled {
            endSession(reason: .disabled)
            if previous.isActive(for: .passive) {
                Task { await self.tearDownPassive(clearCooldowns: true) }
            }
        } else if !previous.isEnabled, updated.isActive(for: .passive) {
            platform.sessions.beginSession(.passive)
            Task { await self.openMonitorAndPlan() }
        } else if updated.isActive(for: .passive),
                  updated.radius != previous.radius
                  || updated.filter != previous.filter
                  || updated.warnableStatuses != previous.warnableStatuses
        {
            requestReplan(fix: nil)
        }
        if updated.batteryMode == .economy || isInQuietHours {
            stopTracking()
        }
        updateStates()
    }

    // MARK: - Test und Reset

    /// Stellt einen Testhinweis zu; `false`, wenn Mitteilungen nicht erlaubt sind oder das System ablehnt.
    public func sendTestHint() async -> Bool {
        guard await requestNotificationAuthorization().allowsDelivery else { return false }
        return await engine.sendTestHint(settings: settings)
    }

    /// Beendet Sitzung und Überwachung, entfernt alle Regionen und löscht Cooldowns und
    /// ausstehende Hinweise (Datenschutz-Reset).
    public func resetLocalState() async {
        endSession(reason: .manual)
        lastSessionEnd = nil
        sessionStore.record = nil
        await tearDownPassive(clearCooldowns: false)
        await engine.clearCooldowns()
        lastEvaluation = nil
        lastFixAccuracy = nil
        settings = preferences.warningSettings
        if settings.passiveMonitoringEnabled {
            settings.passiveMonitoringEnabled = false
            preferences.warningSettings = settings
        }
        updateStates()
    }

    /// Wartet, bis Neuplanung und Engine ruhen. Für Tests.
    func waitUntilIdle() async {
        for _ in 0..<100 {
            if let replanTask { await replanTask.value }
            await engine.waitUntilIdle()
            await Task.yield()
            if replanTask == nil, await engine.isIdle { return }
        }
    }
}
