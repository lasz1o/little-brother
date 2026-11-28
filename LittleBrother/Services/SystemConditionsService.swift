import Foundation
import LBAppCore
import UIKit

/// Stromsparmodus, Hintergrundaktualisierung und geschützte Daten (Status „eingeschränkt“).
@MainActor
final class SystemConditionsService: SystemConditionsProviding {
    var conditions: SystemConditions {
        let refresh: BackgroundRefreshStatus = switch UIApplication.shared.backgroundRefreshStatus {
        case .available: .available
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .restricted
        }
        return SystemConditions(
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            backgroundRefresh: refresh,
            isProtectedDataAvailable: UIApplication.shared.isProtectedDataAvailable
        )
    }

    func changes() -> AsyncStream<Void> {
        let names: [Notification.Name] = [
            .NSProcessInfoPowerStateDidChange,
            UIApplication.backgroundRefreshStatusDidChangeNotification,
            UIApplication.protectedDataDidBecomeAvailableNotification,
            UIApplication.protectedDataWillBecomeUnavailableNotification,
            // Rückkehr in den Vordergrund: Mitteilungsstatus kann sich in den Einstellungen geändert haben.
            UIApplication.didBecomeActiveNotification,
        ]
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let tokens = ObserverTokens(
                names.map { name in
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                        continuation.yield()
                    }
                }
            )
            continuation.onTermination = { _ in tokens.removeAll() }
        }
    }
}

/// Hält Beobachter-Tokens für das Aufräumen in `onTermination`.
private nonisolated final class ObserverTokens: @unchecked Sendable {
    // Nur einmal beim Beenden des Streams gelesen; `NotificationCenter` ist thread-sicher.
    private let tokens: [any NSObjectProtocol]

    init(_ tokens: [any NSObjectProtocol]) {
        self.tokens = tokens
    }

    func removeAll() {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}
