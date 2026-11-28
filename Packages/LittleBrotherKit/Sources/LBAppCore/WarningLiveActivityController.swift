import Foundation
import LBDomain
import LBLiveActivity
import Observation
import os

/// Inhalt der Live Activity, abgeleitet aus dem Zustand der Unterwegs-Sitzung. Rein und testbar.
/// Enthält nur Status, Fortbewegung, Hinweisanzahl und Sitzungsende – nie Kamera, Ort oder Abstand.
public struct WarningActivityContent: Hashable, Sendable {
    public var attributes: WarningActivityAttributes
    public var state: WarningActivityAttributes.ContentState

    public init(attributes: WarningActivityAttributes, state: WarningActivityAttributes.ContentState) {
        self.attributes = attributes
        self.state = state
    }

    /// `nil` ohne laufende Sitzung.
    public init?(
        sessionStartedAt: Date?,
        sessionEndsAt: Date? = nil,
        sessionState: WarningSessionState,
        hintCount: Int,
        lastHintAt: Date?
    ) {
        guard let sessionStartedAt, let travelMode = sessionState.travelMode else { return nil }
        let status: WarningActivityAttributes.ContentState.Status
        var limitation: WarningActivityAttributes.ContentState.Limitation?
        switch sessionState {
        case .inactive:
            return nil
        case .starting:
            status = .starting
        case .active:
            status = .active
        case .limited(_, _, let reasons):
            if reasons.contains(.notInUse) {
                status = .paused
            } else {
                status = .limited
                limitation = Self.primaryLimitation(in: reasons)
            }
        }
        attributes = WarningActivityAttributes(
            sessionStartedAt: sessionStartedAt,
            sessionEndsAt: sessionEndsAt ?? sessionStartedAt.addingTimeInterval(WarningController.maximumSessionDuration),
            travelMode: WarningActivityAttributes.TravelMode(travelMode)
        )
        state = WarningActivityAttributes.ContentState(
            status: status,
            limitation: limitation,
            hintCount: max(0, hintCount),
            lastHintAt: lastHintAt
        )
    }

    /// Zustand des Controllers.
    @MainActor
    public init?(controller: WarningController) {
        self.init(
            sessionStartedAt: controller.sessionStartedAt,
            sessionEndsAt: controller.sessionEndsAt,
            sessionState: controller.sessionState,
            hintCount: controller.sessionHintCount,
            lastHintAt: controller.lastSessionHintAt
        )
    }

    /// Ein Grund genügt für die kleine Fläche; die App zeigt alle. Reihenfolge nach Wirkung:
    /// ohne genaue Position oder ohne Position gibt es keine Distanzentscheidung.
    static func primaryLimitation(in reasons: Set<WarningLimitation>) -> WarningActivityAttributes.ContentState.Limitation? {
        if reasons.contains(.approximateLocation) { return .approximateLocation }
        if reasons.contains(.locationUnavailable) { return .locationUnavailable }
        if reasons.contains(.notificationsDenied) { return .notificationsDenied }
        if reasons.contains(.dataUnavailable) { return .dataUnavailable }
        return nil
    }
}

extension WarningActivityAttributes.TravelMode {
    public init(_ mode: TravelMode) {
        switch mode {
        case .walking: self = .walking
        case .cycling: self = .cycling
        case .driving: self = .driving
        }
    }
}

/// Hält genau eine Live Activity zur laufenden Unterwegs-Sitzung:
/// - Sitzung läuft → Activity anfordern (nur im Vordergrund möglich), sonst die vorhandene übernehmen.
/// - Zustand ändert sich → aktualisieren (nur bei geändertem Inhalt).
/// - Sitzung endet (manuell, 8 h, Berechtigung, Ausschalten, Reset, Knopf „Beenden“) → sofort beenden.
/// - App-Start → Activities ohne passende Sitzung beenden (Absturz, Beenden durch das System, Neustart).
///
/// Sind Live Activities in den Einstellungen aus oder lehnt iOS ab, läuft die Sitzung unverändert weiter.
@MainActor
@Observable
public final class WarningLiveActivityController {
    private static let logger = Logger(subsystem: "app.littlebrother", category: "liveactivity")

    /// Live Activities sind in den Einstellungen erlaubt.
    public private(set) var areActivitiesEnabled: Bool
    /// Zur laufenden Sitzung wird eine Activity angezeigt.
    public private(set) var isShowingActivity = false

    private let warnings: WarningController
    private let manager: any WarningLiveActivityManaging

    @ObservationIgnored private var shownID: String?
    @ObservationIgnored private var shownState: WarningActivityAttributes.ContentState?
    /// Sitzung, für die das Anfordern gescheitert ist (z. B. im Hintergrund); neuer Versuch erst
    /// bei Rückkehr in den Vordergrund oder geänderter Erlaubnis.
    @ObservationIgnored private var failedRequestSession: Date?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncRequested = false
    @ObservationIgnored private var observerTasks: [Task<Void, Never>] = []

    public init(warnings: WarningController, manager: any WarningLiveActivityManaging) {
        self.warnings = warnings
        self.manager = manager
        areActivitiesEnabled = manager.areActivitiesEnabled
    }

    isolated deinit {
        for task in observerTasks { task.cancel() }
        syncTask?.cancel()
    }

    /// Beim Prozessstart nach `WarningController.resumeAfterLaunch()` aufrufen: räumt verwaiste
    /// Activities auf und folgt danach dem Sitzungszustand. Idempotent.
    public func start() {
        guard observerTasks.isEmpty else { return }
        let warnings = warnings
        let contents = Observations { @MainActor in WarningActivityContent(controller: warnings) }
        let enablement = manager.enablementChanges()
        observerTasks = [
            Task { [weak self] in
                for await _ in contents { self?.requestSync() }
            },
            Task { [weak self] in
                for await isEnabled in enablement { self?.enablementDidChange(isEnabled) }
            },
        ]
        requestSync()
    }

    /// Rückkehr in den Vordergrund: Eine im Hintergrund gescheiterte Anforderung wird wiederholt.
    public func appDidBecomeActive() {
        failedRequestSession = nil
        areActivitiesEnabled = manager.areActivitiesEnabled
        requestSync()
    }

    /// Knopf „Beenden“ der Activity (`LiveActivityIntent`, läuft im App-Prozess). Beendet nur die
    /// Sitzung, zu der die Activity gehört; eine alte Activity räumt der Abgleich ohnehin weg.
    /// Toleranz 1 s, falls der Intent-Parameter den Zeitpunkt gerundet überträgt.
    public func endSession(startedAt: Date) async {
        if let current = warnings.sessionStartedAt, abs(current.timeIntervalSince(startedAt)) < 1 {
            warnings.stopSession()
        }
        await sync()
    }

    /// Gleicht sofort ab und wartet, bis alle Aufrufe an ActivityKit erledigt sind.
    public func sync() async {
        requestSync()
        while let syncTask { await syncTask.value }
    }

    private func enablementDidChange(_ isEnabled: Bool) {
        areActivitiesEnabled = isEnabled
        failedRequestSession = nil
        requestSync()
    }

    /// Alle Aufrufe an ActivityKit laufen nacheinander, damit ein `end` kein `update` überholt.
    private func requestSync() {
        syncRequested = true
        guard syncTask == nil else { return }
        syncTask = Task { [weak self] in
            while let self, self.syncRequested {
                self.syncRequested = false
                await self.reconcile()
            }
            self?.syncTask = nil
        }
    }

    private func reconcile() async {
        let running = manager.runningActivities()
        guard let content = WarningActivityContent(controller: warnings) else {
            for activity in running { await manager.end(id: activity.id) }
            shownID = nil
            shownState = nil
            isShowingActivity = false
            return
        }

        let attributes = content.attributes
        let current = running.first { $0.sessionStartedAt == attributes.sessionStartedAt }
        for activity in running where activity.id != current?.id {
            await manager.end(id: activity.id)
        }

        if let current {
            if shownID != current.id || shownState != content.state {
                await manager.update(id: current.id, state: content.state, staleDate: attributes.sessionEndsAt)
                shownID = current.id
                shownState = content.state
            }
            isShowingActivity = true
        } else if areActivitiesEnabled, failedRequestSession != attributes.sessionStartedAt {
            do {
                shownID = try manager.request(attributes: attributes, state: content.state, staleDate: attributes.sessionEndsAt)
                shownState = content.state
                isShowingActivity = true
            } catch {
                failedRequestSession = attributes.sessionStartedAt
                shownID = nil
                shownState = nil
                isShowingActivity = false
                Self.logger.notice("Live Activity nicht angefordert")
            }
        } else {
            shownID = nil
            shownState = nil
            isShowingActivity = false
        }
    }
}
