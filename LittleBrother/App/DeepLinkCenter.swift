import Foundation
import Observation

/// Sammelstelle für Deep Links aus `onOpenURL` und aus Notification-Taps.
/// Die Navigation liest `pendingURL` und setzt es nach Verarbeitung zurück.
@MainActor
@Observable
final class DeepLinkCenter {
    private(set) var pendingURL: URL?

    func handle(_ url: URL) {
        guard url.scheme == "littlebrother" else { return }
        pendingURL = url
    }

    func consume() -> URL? {
        defer { pendingURL = nil }
        return pendingURL
    }
}
