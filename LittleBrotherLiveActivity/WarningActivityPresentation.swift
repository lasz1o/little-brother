import Foundation
import LBLiveActivity
import SwiftUI

// Texte und Symbole der Live Activity. In der UI heißt es „Hinweis“, nie „Warnung“. Die Activity
// ist eine Statusanzeige: keine Kamera, kein Ort, kein Abstand, keine Richtung.

extension WarningActivityAttributes.TravelMode {
    var title: String {
        switch self {
        case .walking: String(localized: "Zu Fuß")
        case .cycling: String(localized: "Fahrrad")
        case .driving: String(localized: "Auto")
        }
    }

    var symbol: String {
        switch self {
        case .walking: "figure.walk"
        case .cycling: "bicycle"
        case .driving: "car"
        }
    }
}

/// Farben des Themas „Iris“ (wie `LBColor` der App; die Erweiterung hat keinen eigenen Akzent im
/// Asset-Katalog und fiele sonst auf Systemblau zurück).
enum ActivityColor {
    static let iris = dynamic(light: 0x763DFE, dark: 0xA97BFF)
    static let warning = dynamic(light: 0xA85B00, dark: 0xFFB340)
    /// Nebentext wie `LBColor.secondaryText` der App (mindestens 4,5:1).
    static let secondaryText = dynamic(light: 0x6C6C70, dark: 0xAEAEB2)
    /// „Beenden“ wie „Hinweise beenden“ in der App (`LBColor.failure`).
    static let failure = dynamic(light: 0xC81D4E, dark: 0xFF5C7A)

    private nonisolated static func dynamic(light: Int, dark: Int) -> Color {
        Color(uiColor: UIColor { @Sendable traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

/// Status der Sitzung für alle Darstellungen; immer Symbol und Text, nie nur Farbe.
struct WarningActivityPresentation {
    var title: String
    /// Grund bzw. Erklärung; `nil`, wenn der Titel genügt.
    var detail: String?
    var symbol: String
    var tint: Color
    var travelMode: WarningActivityAttributes.TravelMode
    var hintCount: Int
    var lastHintAt: Date?
    var endsAt: Date
    var sessionStartedAt: Date

    init(attributes: WarningActivityAttributes, state: WarningActivityAttributes.ContentState, isStale: Bool) {
        travelMode = attributes.travelMode
        hintCount = state.hintCount
        lastHintAt = state.lastHintAt
        endsAt = attributes.sessionEndsAt
        sessionStartedAt = attributes.sessionStartedAt
        // Veraltet heißt: seit dem spätesten Sitzungsende kein Update mehr – die App läuft nicht.
        if isStale {
            title = String(localized: "Nicht mehr aktuell")
            detail = String(localized: "Öffne LittleBrother für den aktuellen Stand.")
            symbol = "clock.badge.exclamationmark"
            tint = .secondary
            return
        }
        switch state.status {
        case .starting:
            title = String(localized: "Startet …")
            detail = String(localized: "Warte auf die erste Position.")
            symbol = "hourglass"
            tint = ActivityColor.iris
        case .active:
            title = String(localized: "Hinweise an")
            detail = nil
            // Wie der Statusknopf der App: das Symbol der Fortbewegung.
            symbol = attributes.travelMode.symbol
            tint = ActivityColor.iris
        case .paused:
            title = String(localized: "Pausiert")
            detail = String(localized: "iOS hat die Standortupdates pausiert.")
            symbol = "pause.circle.fill"
            tint = ActivityColor.warning
        case .limited:
            title = String(localized: "Eingeschränkt")
            detail = state.limitation?.text
            symbol = "exclamationmark.triangle.fill"
            tint = ActivityColor.warning
        }
    }

    /// „3 Hinweise“; Plural im Katalog.
    var hintCountText: String {
        String(localized: "\(hintCount) Hinweise")
    }

    /// Ein Satz für VoiceOver mit allem, was sichtbar ist.
    var accessibilitySummary: String {
        var parts = [String(localized: "Unterwegs-Hinweise"), title]
        if let detail { parts.append(detail) }
        parts.append(travelMode.title)
        parts.append(hintCountText)
        if let lastHintAt {
            parts.append(String(localized: "Letzter Hinweis um \(lastHintAt.formatted(date: .omitted, time: .shortened))"))
        }
        parts.append(String(localized: "Endet spätestens um \(endsAt.formatted(date: .omitted, time: .shortened))"))
        return parts.joined(separator: ", ")
    }
}

extension WarningActivityAttributes.ContentState.Limitation {
    var text: String {
        switch self {
        case .approximateLocation: String(localized: "Nur ungefährer Standort")
        case .locationUnavailable: String(localized: "Gerade keine Position")
        case .notificationsDenied: String(localized: "Mitteilungen sind aus")
        case .dataUnavailable: String(localized: "Kameradaten fehlen")
        }
    }
}
