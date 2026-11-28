import CoreLocation
import LBAppCore
import LBDomain
import UIKit
import os

/// Einziger `CLMonitor` der App. Der Monitor wird erst geöffnet, wenn geschützte Daten
/// verfügbar sind (seine Datei liegt im Datencontainer), und seine Ereignisse werden ab dann sofort
/// konsumiert – sonst stellt Core Location die Überwachung betroffener Bedingungen ein.
actor PassiveRegionMonitor: RegionMonitoring {
    /// Nur Buchstaben: Core Location lehnt Namen mit Punkt zur Laufzeit ab
    /// („Monitor name is not valid“, Absturz auf iOS 27.2, 29.10.2026).
    nonisolated static let name = "LittleBrotherPassive"
    private nonisolated static let logger = Logger(subsystem: "app.littlebrother", category: "monitor")

    nonisolated let events: AsyncStream<RegionMonitorEvent>
    private let continuation: AsyncStream<RegionMonitorEvent>.Continuation
    private var monitor: CLMonitor?
    private var opening: Task<CLMonitor, Never>?
    private var consumer: Task<Void, Never>?

    init() {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
    }

    func start() async {
        _ = await openMonitor()
    }

    @discardableResult
    func apply(_ plan: MonitoringPlan) async -> MonitoringDiff {
        let monitor = await openMonitor()
        let diff = MonitoringDiff(current: await monitor.identifiers, plan: plan)
        for identifier in diff.removals {
            await monitor.remove(identifier)
        }
        for region in diff.additions {
            let condition = CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(latitude: region.center.latitude, longitude: region.center.longitude),
                radius: region.radiusMeters
            )
            // Bekannter Ausgangszustand: Ereignisse kommen erst bei einer Änderung. Wer schon in einer
            // Gruppe ist, wird vom Controller nach jeder Planung gesondert geprüft.
            let state: CLMonitor.Event.State = region.contains(plan.origin) ? .satisfied : .unsatisfied
            await monitor.add(condition, identifier: region.id, assuming: state)
        }
        return diff
    }

    func removeAll() async {
        let monitor = await openMonitor()
        for identifier in await monitor.identifiers {
            await monitor.remove(identifier)
        }
    }

    func monitoredIdentifiers() async -> [String] {
        guard let monitor else { return [] }
        return await monitor.identifiers
    }

    // MARK: - Intern

    private func openMonitor() async -> CLMonitor {
        if let monitor { return monitor }
        if let opening { return await opening.value }
        let task = Task { () -> CLMonitor in
            await Self.waitForProtectedData()
            return await CLMonitor(Self.name)
        }
        opening = task
        let opened = await task.value
        if monitor == nil {
            monitor = opened
            consume(opened)
        }
        opening = nil
        return opened
    }

    private func consume(_ monitor: CLMonitor) {
        let continuation = continuation
        consumer = Task {
            do {
                for try await event in await monitor.events {
                    let region = await Self.region(for: event.identifier, in: monitor)
                    continuation.yield(Self.map(event, region: region))
                }
            } catch {
                Self.logger.error("Region-Ereignisse beendet")
            }
        }
    }

    @MainActor
    private static func waitForProtectedData() async {
        if UIApplication.shared.isProtectedDataAvailable { return }
        for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification) {
            if UIApplication.shared.isProtectedDataAvailable { return }
        }
    }

    private static func region(for identifier: String, in monitor: CLMonitor) async -> MonitoringPlan.Region? {
        guard let kind = MonitoringPlan.kind(forIdentifier: identifier),
              let condition = await monitor.record(for: identifier)?.condition as? CLMonitor.CircularGeographicCondition
        else { return nil }
        return MonitoringPlan.Region(
            id: identifier,
            center: Coordinate(latitude: condition.center.latitude, longitude: condition.center.longitude),
            radiusMeters: condition.radius,
            kind: kind
        )
    }

    private static func map(_ event: CLMonitor.Event, region: MonitoringPlan.Region?) -> RegionMonitorEvent {
        let transition: RegionMonitorEvent.Transition = switch event.state {
        case .satisfied: .entered
        case .unsatisfied: .exited
        case .unknown, .unmonitored: .unknown
        @unknown default: .unknown
        }
        var issues = Set<RegionMonitorIssue>()
        if event.accuracyLimited { issues.insert(.accuracyLimited) }
        if event.authorizationDenied || event.authorizationRestricted { issues.insert(.authorizationDenied) }
        if event.authorizationDeniedGlobally { issues.insert(.locationServicesOff) }
        if event.insufficientlyInUse { issues.insert(.insufficientlyInUse) }
        if event.persistenceUnavailable { issues.insert(.persistenceUnavailable) }
        if event.conditionLimitExceeded { issues.insert(.conditionLimitExceeded) }
        if event.conditionUnsupported { issues.insert(.conditionUnsupported) }
        if event.serviceSessionRequired { issues.insert(.serviceSessionRequired) }
        return RegionMonitorEvent(regionID: event.identifier, region: region, transition: transition, issues: issues)
    }
}
