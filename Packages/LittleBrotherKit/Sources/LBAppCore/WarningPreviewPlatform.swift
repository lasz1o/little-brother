import Foundation
import LBDomain

// Plattform ohne Core Location und UserNotifications für Fixture-Modus (UI-Tests) und Previews.
// Hinweise werden nur gezählt, nie als Systemmitteilung zugestellt.

/// Fester Standort; Live-Updates liefern ihn periodisch mit aktuellem Zeitstempel.
@MainActor
public final class PreviewWarningLocation: WarningLocationProviding, LiveLocationProviding, LocationSessionHolding {
    public private(set) var access: LocationAccess
    public var fix: LocationFix?
    public var updateInterval: Duration
    public private(set) var heldSessions: Set<LocationSessionKind> = []
    private var accessContinuations: [UUID: AsyncStream<LocationAccess>.Continuation] = [:]

    public init(
        access: LocationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: true),
        fix: LocationFix?,
        updateInterval: Duration = .seconds(2)
    ) {
        self.access = access
        self.fix = fix
        self.updateInterval = updateInterval
    }

    public func setAccess(_ newAccess: LocationAccess) {
        access = newAccess
        for continuation in accessContinuations.values { continuation.yield(newAccess) }
    }

    public func requestWhenInUse() async -> LocationAccess {
        if access.authorization == .notDetermined {
            setAccess(LocationAccess(authorization: .whenInUse, isFullAccuracy: true))
        }
        return access
    }

    public func requestAlways() async -> LocationAccess {
        if access.authorization == .whenInUse {
            setAccess(LocationAccess(authorization: .always, isFullAccuracy: access.isFullAccuracy))
        }
        return access
    }

    public func currentFix(timeout: Duration) async -> LocationFix? {
        guard access.authorization.allowsForegroundUse, var fix else { return nil }
        fix.timestamp = Date()
        return fix
    }

    public func accessChanges() -> AsyncStream<LocationAccess> {
        let (stream, continuation) = AsyncStream.makeStream(of: LocationAccess.self)
        let id = UUID()
        accessContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.accessContinuations[id] = nil }
        }
        return stream
    }

    public func liveUpdates(_ profile: LiveTrackingProfile) -> AsyncStream<LiveLocationUpdate> {
        let fix = fix
        let interval = updateInterval
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if var fix {
                        fix.timestamp = Date()
                        continuation.yield(LiveLocationUpdate(fix: fix))
                    } else {
                        continuation.yield(LiveLocationUpdate(fix: nil, conditions: .locationUnavailable))
                    }
                    try? await Task.sleep(for: interval)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func beginSession(_ kind: LocationSessionKind) {
        heldSessions.insert(kind)
    }

    public func endSession(_ kind: LocationSessionKind) {
        heldSessions.remove(kind)
    }
}

/// Zählt Hinweise statt sie zuzustellen.
public actor PreviewWarningNotifier: WarningNotifying {
    public private(set) var alerts: [WarningAlert] = []
    public private(set) var areaHintCounts: [Int] = []
    public private(set) var testHintCount = 0
    private var currentAuthorization: NotificationAuthorization

    public init(authorization: NotificationAuthorization = .authorized) {
        currentAuthorization = authorization
    }

    public func authorization() -> NotificationAuthorization { currentAuthorization }

    public func requestAuthorization() -> NotificationAuthorization {
        if currentAuthorization == .notDetermined { currentAuthorization = .authorized }
        return currentAuthorization
    }

    public func deliver(alert: WarningAlert, settings: WarningSettings) {
        alerts.append(alert)
    }

    public func deliverAreaHint(cameraCount: Int, settings: WarningSettings) {
        areaHintCounts.append(cameraCount)
    }

    public func deliverTestHint(settings: WarningSettings) {
        testHintCount += 1
    }

    public func removeAll() {
        alerts.removeAll()
        areaHintCounts.removeAll()
    }
}

/// Region-Monitor im Speicher; Ereignisse lassen sich mit `send(_:)` auslösen.
public actor PreviewRegionMonitor: RegionMonitoring {
    public nonisolated let events: AsyncStream<RegionMonitorEvent>
    private let continuation: AsyncStream<RegionMonitorEvent>.Continuation
    public private(set) var regions: [String: MonitoringPlan.Region] = [:]
    public private(set) var appliedDiffs: [MonitoringDiff] = []
    public private(set) var isStarted = false

    public init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    public func start() {
        isStarted = true
    }

    @discardableResult
    public func apply(_ plan: MonitoringPlan) -> MonitoringDiff {
        let diff = MonitoringDiff(current: regions.keys, plan: plan)
        for id in diff.removals { regions[id] = nil }
        for region in diff.additions { regions[region.id] = region }
        appliedDiffs.append(diff)
        return diff
    }

    public func removeAll() {
        regions.removeAll()
    }

    public func monitoredIdentifiers() -> [String] {
        regions.keys.sorted()
    }

    public func send(_ event: RegionMonitorEvent) {
        continuation.yield(event)
    }
}

@MainActor
public final class PreviewSystemConditions: SystemConditionsProviding {
    public var conditions: SystemConditions {
        didSet {
            for continuation in continuations.values { continuation.yield() }
        }
    }

    private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    public init(conditions: SystemConditions = .unrestricted) {
        self.conditions = conditions
    }

    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }
}

extension WarningController {
    /// Controller mit Vorschau-Plattform für Fixture-Modus und SwiftUI-Previews.
    public static func preview(
        preferences: PreferencesStore,
        cameras: any CameraQuerying,
        fix: LocationFix?,
        sessionStore: WarningSessionStore,
        access: LocationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: true),
        notifications: NotificationAuthorization = .authorized,
        system: SystemConditions = .unrestricted
    ) -> WarningController {
        let location = PreviewWarningLocation(access: access, fix: fix)
        return WarningController(
            preferences: preferences,
            cameras: cameras,
            platform: WarningPlatform(
                location: location,
                liveLocation: location,
                sessions: location,
                regionMonitor: PreviewRegionMonitor(),
                notifier: PreviewWarningNotifier(authorization: notifications),
                system: PreviewSystemConditions(conditions: system)
            ),
            cooldownStore: InMemoryCooldownStore(),
            sessionStore: sessionStore
        )
    }
}
