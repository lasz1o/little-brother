import Network
import Observation

/// Netzstatus für den Offline-Hinweis der Karte. Wird nur lokal ausgewertet.
@MainActor
@Observable
final class NetworkStatus {
    private(set) var isOffline = false

    @ObservationIgnored private let monitor = NWPathMonitor()

    /// `forcedOffline`: fester Offline-Zustand für UI-Tests (`-LBFixtureOffline`), ohne Netzbeobachtung.
    init(forcedOffline: Bool = false) {
        guard !forcedOffline else {
            isOffline = true
            return
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let isOffline = path.status != .satisfied
            Task { @MainActor in
                if self?.isOffline != isOffline { self?.isOffline = isOffline }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.littlebrother.network"))
    }
}
