import CoreLocation
import LBAppCore
import LBDomain
import Observation
import Synchronization
import UIKit

/// Core-Location-Adapter für Karte, Umgebung und Hinweise. Fixes werden nur flüchtig
/// weitergereicht, nie gespeichert oder geloggt.
@MainActor
@Observable
final class CoreLocationService: NSObject, LocationAccessProviding {
    /// Schlüssel in `NSLocationTemporaryUsageDescriptionDictionary` (Config/LittleBrother-Info.plist).
    static let fullAccuracyPurposeKey = "WarningSession"
    /// Zweck für „Kamera fehlt?“: Eine Meldung braucht einmalig den genauen Standort.
    static let reportAccuracyPurposeKey = "CameraReport"

    private(set) var access: LocationAccess = .unknown

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var authorizationWaiters: [CheckedContinuation<LocationAccess, Never>] = []
    @ObservationIgnored private var accessContinuations: [UUID: AsyncStream<LocationAccess>.Continuation] = [:]

    @ObservationIgnored private var alwaysWaiter: CheckedContinuation<LocationAccess, Never>?
    @ObservationIgnored private var alwaysObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var alwaysPromptAppeared = false

    @ObservationIgnored private var travelServiceSession: CLServiceSession?
    @ObservationIgnored private var backgroundActivity: CLBackgroundActivitySession?
    @ObservationIgnored private var alwaysServiceSession: CLServiceSession?

    override init() {
        super.init()
        manager.delegate = self
        refreshAccess()
    }

    func requestWhenInUse() async -> LocationAccess {
        guard manager.authorizationStatus == .notDetermined else { return access }
        return await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            manager.requestWhenInUseAuthorization()
        }
    }

    func currentFix(timeout: Duration) async -> LocationFix? {
        await currentFix(timeout: timeout, acceptableAccuracy: 100)
    }

    func currentFix(timeout: Duration, acceptableAccuracy: Double) async -> LocationFix? {
        guard access.authorization.allowsForegroundUse else { return nil }
        let best = Mutex<LocationFix?>(nil)
        return await withTaskGroup(of: LocationFix?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if update.authorizationDenied || update.authorizationDeniedGlobally { return nil }
                        guard let location = update.location, location.horizontalAccuracy >= 0 else { continue }
                        let fix = LocationFix(location)
                        best.withLock { current in
                            if current == nil || fix.horizontalAccuracy < current!.horizontalAccuracy { current = fix }
                        }
                        if fix.horizontalAccuracy <= acceptableAccuracy { return fix }
                    }
                } catch {}
                return best.withLock { $0 }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return best.withLock { $0 }
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private func refreshAccess() {
        access = LocationAccess(
            authorization: LocationAuthorization(manager.authorizationStatus),
            isFullAccuracy: manager.accuracyAuthorization == .fullAccuracy
        )
        if manager.authorizationStatus != .notDetermined {
            let waiters = authorizationWaiters
            authorizationWaiters.removeAll()
            waiters.forEach { $0.resume(returning: access) }
        }
        if alwaysWaiter != nil, manager.authorizationStatus != .authorizedWhenInUse {
            finishAlwaysRequest()
        }
        for continuation in accessContinuations.values { continuation.yield(access) }
    }
}

extension CoreLocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.refreshAccess() }
    }
}

// MARK: - Hinweise

extension CoreLocationService: WarningLocationProviding {
    /// iOS zeigt den Dialog „Immer erlauben?“ nur einmal und nur aus „Beim Verwenden“ heraus. Ändert
    /// der Nutzer nichts, kommt kein Delegate-Rückruf; daher wird auch das Schließen des Dialogs
    /// (App wieder aktiv) bzw. sein Ausbleiben abgewartet.
    func requestAlways() async -> LocationAccess {
        guard manager.authorizationStatus == .authorizedWhenInUse, alwaysWaiter == nil else { return access }
        return await withCheckedContinuation { continuation in
            alwaysWaiter = continuation
            alwaysPromptAppeared = false
            let center = NotificationCenter.default
            alwaysObservers = [
                center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.alwaysPromptAppeared = true }
                },
                center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.alwaysPromptDidClose() }
                },
            ]
            manager.requestAlwaysAuthorization()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.alwaysPromptAppeared else { return }
                self.finishAlwaysRequest()
            }
        }
    }

    func accessChanges() -> AsyncStream<LocationAccess> {
        let (stream, continuation) = AsyncStream.makeStream(of: LocationAccess.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        accessContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.accessContinuations[id] = nil }
        }
        return stream
    }

    private func alwaysPromptDidClose() {
        // Der Delegate-Rückruf kann kurz nach dem Aktivwerden eintreffen.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.finishAlwaysRequest()
        }
    }

    private func finishAlwaysRequest() {
        for observer in alwaysObservers { NotificationCenter.default.removeObserver(observer) }
        alwaysObservers.removeAll()
        alwaysPromptAppeared = false
        let waiter = alwaysWaiter
        alwaysWaiter = nil
        waiter?.resume(returning: access)
    }
}

extension CoreLocationService: LiveLocationProviding {
    func liveUpdates(_ profile: LiveTrackingProfile) -> AsyncStream<LiveLocationUpdate> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached {
                let configuration: CLLocationUpdate.LiveConfiguration = switch profile {
                case .session(.walking): .fitness
                case .session(.cycling): .otherNavigation
                case .session(.driving): .automotiveNavigation
                case .passive: .default
                }
                do {
                    for try await update in CLLocationUpdate.liveUpdates(configuration) {
                        continuation.yield(LiveLocationUpdate(update))
                    }
                } catch {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension CoreLocationService: LocationSessionHolding {
    func beginSession(_ kind: LocationSessionKind) {
        switch kind {
        case .travel:
            if travelServiceSession == nil {
                travelServiceSession = CLServiceSession(
                    authorization: .whenInUse,
                    fullAccuracyPurposeKey: Self.fullAccuracyPurposeKey
                )
            }
            if backgroundActivity == nil {
                backgroundActivity = CLBackgroundActivitySession()
            }
        case .passive:
            if alwaysServiceSession == nil {
                alwaysServiceSession = CLServiceSession(authorization: .always)
            }
        }
    }

    func endSession(_ kind: LocationSessionKind) {
        switch kind {
        case .travel:
            backgroundActivity?.invalidate()
            backgroundActivity = nil
            travelServiceSession?.invalidate()
            travelServiceSession = nil
        case .passive:
            alwaysServiceSession?.invalidate()
            alwaysServiceSession = nil
        }
    }
}

// MARK: - Meldungen

extension CoreLocationService: ReportLocationProviding {
    /// Genaue Fixes für „Kamera fehlt?“. Die Dienstsitzung fragt bei ungefährem Standort temporär
    /// volle Genauigkeit an und endet mit der Folge.
    func reportUpdates() -> AsyncStream<LiveLocationUpdate> {
        let session = CLServiceSession(authorization: .whenInUse, fullAccuracyPurposeKey: Self.reportAccuracyPurposeKey)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached {
                do {
                    for try await update in CLLocationUpdate.liveUpdates(.default) {
                        continuation.yield(LiveLocationUpdate(update))
                    }
                } catch {}
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                session.invalidate()
            }
        }
    }
}

// MARK: - Abbildungen

extension LocationAuthorization {
    init(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorizedAlways: self = .always
        case .authorizedWhenInUse: self = .whenInUse
        @unknown default: self = .denied
        }
    }
}

extension LocationFix {
    nonisolated init(_ location: CLLocation) {
        self.init(
            coordinate: Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp,
            speed: location.speed >= 0 ? location.speed : nil
        )
    }
}

extension LiveLocationUpdate {
    nonisolated init(_ update: CLLocationUpdate) {
        var conditions: LiveLocationConditions = []
        if update.authorizationDenied { conditions.insert(.authorizationDenied) }
        if update.authorizationDeniedGlobally { conditions.insert(.authorizationDeniedGlobally) }
        if update.authorizationRestricted { conditions.insert(.authorizationRestricted) }
        if update.insufficientlyInUse { conditions.insert(.insufficientlyInUse) }
        if update.locationUnavailable { conditions.insert(.locationUnavailable) }
        if update.accuracyLimited { conditions.insert(.accuracyLimited) }
        if update.stationary { conditions.insert(.stationary) }
        if update.authorizationRequestInProgress { conditions.insert(.authorizationRequestInProgress) }
        if update.serviceSessionRequired { conditions.insert(.serviceSessionRequired) }
        let fix = update.location.flatMap { $0.horizontalAccuracy >= 0 ? LocationFix($0) : nil }
        self.init(fix: fix, conditions: conditions)
    }
}
