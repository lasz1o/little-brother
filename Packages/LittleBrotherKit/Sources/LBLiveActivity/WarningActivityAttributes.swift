import Foundation
#if os(iOS)
import ActivityKit
#endif

/// Live Activity der Unterwegs-Sitzung: gemeinsamer Vertrag zwischen
/// App und Widget-Extension. Nur lokale Updates über ActivityKit, keine Push-Updates.
///
/// Bewusst eine **Statusanzeige, keine Kamera-Anzeige**: Die Activity enthält keine Entfernungen,
/// Richtungen, Positionen oder Namen von Kameras und keinen Countdown zur nächsten Kamera
/// (§ 23 Abs. 1c StVO beim Autofahren; der Sperrbildschirm ist für Dritte sichtbar). Neue Felder
/// nur, wenn sie diese Regel einhalten.
public struct WarningActivityAttributes: Codable, Hashable, Sendable {
    /// Fortbewegung der Sitzung; eigene Kopie, damit die Extension nur dieses Modul braucht.
    public enum TravelMode: String, Codable, Hashable, Sendable, CaseIterable {
        case walking
        case cycling
        case driving
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public enum Status: String, Codable, Hashable, Sendable, CaseIterable {
            /// Sitzung gestartet, noch kein Standortupdate.
            case starting
            case active
            /// iOS hat die Standortupdates pausiert (App gilt nicht als „in Verwendung“).
            case paused
            /// Hinweise gerade nicht möglich; Grund in `limitation`.
            case limited
        }

        /// Wichtigster Grund für `limited`. Ohne Ort und ohne Kamerabezug.
        public enum Limitation: String, Codable, Hashable, Sendable, CaseIterable {
            case approximateLocation
            case locationUnavailable
            case notificationsDenied
            case dataUnavailable
        }

        public var status: Status
        public var limitation: Limitation?
        /// Zugestellte Hinweise seit Sitzungsbeginn.
        public var hintCount: Int
        /// Zeitpunkt des letzten Hinweises dieser Prozesslaufzeit (nicht persistiert), ohne Ort.
        public var lastHintAt: Date?

        public init(status: Status, limitation: Limitation? = nil, hintCount: Int = 0, lastHintAt: Date? = nil) {
            self.status = status
            self.limitation = limitation
            self.hintCount = hintCount
            self.lastHintAt = lastHintAt
        }
    }

    /// Kennung der Sitzung: Eine Activity gehört genau zu der Sitzung mit diesem Startzeitpunkt.
    public var sessionStartedAt: Date
    /// Spätestes Sitzungsende (Start + 8 h); zugleich `staleDate` der Activity.
    public var sessionEndsAt: Date
    public var travelMode: TravelMode

    public init(sessionStartedAt: Date, sessionEndsAt: Date, travelMode: TravelMode) {
        self.sessionStartedAt = sessionStartedAt
        self.sessionEndsAt = sessionEndsAt
        self.travelMode = travelMode
    }
}

#if os(iOS)
extension WarningActivityAttributes: ActivityAttributes {}
#endif
