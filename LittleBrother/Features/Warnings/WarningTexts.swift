import Foundation
import LBAppCore
import LBDomain
import SwiftUI
import UIKit

// Anzeigetexte und Symbole der Hinweisfunktion. In der UI heißt es „Hinweis“, nie „Warnung“.

extension TravelMode {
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

extension BatteryMode {
    var title: String {
        switch self {
        case .economy: String(localized: "Sparsam")
        case .balanced: String(localized: "Ausgeglichen")
        case .precise: String(localized: "Präzise")
        }
    }

    var explanation: String {
        switch self {
        case .economy:
            String(localized: "Beim Betreten eines Bereichs: eine Position und ein Bereichshinweis mit der ungefähren Zahl bekannter Kameras.")
        case .balanced:
            String(localized: "Im Bereich wird bis zu 10 Minuten genau verfolgt, danach erst wieder beim nächsten Betreten.")
        case .precise:
            String(localized: "Im Bereich wird genau verfolgt, bis du ihn verlässt. Braucht am meisten Akku.")
        }
    }
}

extension WarningRadius {
    var title: String { String(localized: "\(rawValue) m") }
}

extension WarningCooldown {
    var title: String { String(localized: "\(rawValue) min") }
}

extension WarningSessionDuration {
    var title: String { String(localized: "\(rawValue / 60) Std.") }
}

extension WarningLimitation {
    var text: String {
        switch self {
        case .locationDenied: String(localized: "Standortzugriff fehlt")
        case .locationServicesOff: String(localized: "Ortungsdienste sind ausgeschaltet")
        case .approximateLocation: String(localized: "Nur ungefährer Standort – genaue Position ist nötig")
        case .alwaysNotGranted: String(localized: "Standort „Immer“ ist nicht erlaubt")
        case .notificationsDenied: String(localized: "Mitteilungen sind nicht erlaubt")
        case .lowPowerMode: String(localized: "Stromsparmodus ist an")
        case .backgroundRefreshOff: String(localized: "Hintergrundaktualisierung ist aus")
        case .protectedDataUnavailable: String(localized: "Erst nach dem ersten Entsperren verfügbar")
        case .locationUnavailable: String(localized: "Gerade keine Position verfügbar")
        case .notInUse: String(localized: "iOS hat die Standortupdates pausiert")
        case .monitoringUnavailable: String(localized: "Bereichsüberwachung ist nicht verfügbar")
        case .dataUnavailable: String(localized: "Kameradaten sind nicht verfügbar")
        }
    }

    var symbol: String {
        switch self {
        case .locationDenied, .locationServicesOff, .alwaysNotGranted: "location.slash"
        case .approximateLocation: "location.circle"
        case .notificationsDenied: "bell.slash"
        case .lowPowerMode: "battery.25percent"
        case .backgroundRefreshOff: "arrow.clockwise"
        case .protectedDataUnavailable: "lock"
        case .locationUnavailable, .notInUse: "location.magnifyingglass"
        case .monitoringUnavailable: "circle.dashed"
        case .dataUnavailable: "externaldrive.badge.exclamationmark"
        }
    }

    /// Kann der Nutzer das in den Einstellungen der App beheben?
    var isFixableInSettings: Bool {
        switch self {
        case .locationDenied, .approximateLocation, .alwaysNotGranted, .notificationsDenied, .backgroundRefreshOff: true
        default: false
        }
    }
}

extension WarningOutcome {
    var text: String {
        switch self {
        case .disabled: String(localized: "Hinweise aus")
        case .unusableFix(.stale): String(localized: "Position zu alt")
        case .unusableFix(.inFuture): String(localized: "Position mit falscher Zeit")
        case .unusableFix(.tooInaccurate): String(localized: "Position zu ungenau")
        case .unusableFix: String(localized: "Position ungültig")
        case .quietHours: String(localized: "Ruhezeit")
        case .noHits: String(localized: "Keine Kamera im Radius")
        case .coolingDown: String(localized: "Bereits gemeldet (Cooldown)")
        case .throttled: String(localized: "Kurz zuvor gemeldet (Drosselung)")
        case .delivered: String(localized: "Hinweis zugestellt")
        case .areaHintDelivered: String(localized: "Bereichshinweis zugestellt")
        case .deliveryFailed: String(localized: "Mitteilung abgelehnt")
        case .dataUnavailable: String(localized: "Kameradaten nicht verfügbar")
        }
    }
}

extension WarningSessionEndReason {
    var text: String {
        switch self {
        case .manual: String(localized: "Die letzte Sitzung wurde beendet.")
        case .timeLimit: String(localized: "Die letzte Sitzung wurde nach Ablauf der gewählten Dauer automatisch beendet.")
        case .authorizationRevoked: String(localized: "Die letzte Sitzung wurde beendet, weil der Standortzugriff fehlt.")
        case .disabled: String(localized: "Die letzte Sitzung wurde beendet, weil Hinweise ausgeschaltet wurden.")
        }
    }
}

extension LocationAuthorization {
    var text: String {
        switch self {
        case .notDetermined: String(localized: "Noch nicht gefragt")
        case .restricted: String(localized: "Durch Einschränkungen gesperrt")
        case .denied: String(localized: "Nicht erlaubt")
        case .whenInUse: String(localized: "Beim Verwenden")
        case .always: String(localized: "Immer")
        }
    }
}

extension NotificationAuthorization {
    var text: String {
        switch self {
        case .notDetermined: String(localized: "Noch nicht gefragt")
        case .denied: String(localized: "Nicht erlaubt")
        case .authorized: String(localized: "Erlaubt")
        }
    }
}

extension BackgroundRefreshStatus {
    var text: String {
        switch self {
        case .available: String(localized: "Verfügbar")
        case .denied: String(localized: "Aus")
        case .restricted: String(localized: "Durch Einschränkungen gesperrt")
        }
    }
}

extension WarningSessionState {
    var text: String {
        switch self {
        case .inactive: String(localized: "Aus")
        case .starting: String(localized: "Startet …")
        case .active(_, let mode): String(localized: "Aktiv (\(mode.title))")
        case .limited(_, let mode, _): String(localized: "Eingeschränkt (\(mode.title))")
        }
    }
}

extension PassiveMonitoringState {
    var text: String {
        switch self {
        case .off: String(localized: "Aus")
        case .active: String(localized: "Aktiv")
        case .limited: String(localized: "Eingeschränkt")
        }
    }
}

/// Status des schwebenden Kartenbuttons: immer Symbol und Text, nie nur Farbe.
struct WarningStatusPresentation: Equatable {
    var title: String
    var symbol: String
    var tint: Color
    var accessibilityValue: String

    @MainActor
    init(controller: WarningController) {
        switch controller.sessionState {
        case .starting:
            title = String(localized: "Startet …")
            symbol = "hourglass"
            tint = .accentColor
        case .active(_, let mode):
            title = String(localized: "Hinweise an")
            symbol = mode.symbol
            tint = .accentColor
        case .limited:
            title = String(localized: "Eingeschränkt")
            symbol = "exclamationmark.triangle.fill"
            tint = LBColor.warning
        case .inactive:
            switch controller.passiveState {
            case .off:
                title = String(localized: "Hinweise")
                symbol = "bell.slash"
                tint = .primary
            case .active:
                title = String(localized: "Passiv an")
                symbol = "bell.badge"
                tint = .accentColor
            case .limited:
                title = String(localized: "Passiv eingeschränkt")
                symbol = "exclamationmark.triangle"
                tint = LBColor.warning
            }
        }
        let limitations = controller.sessionState.limitations.union(controller.passiveState.limitations)
        accessibilityValue = ([title] + limitations.sorted { $0.rawValue < $1.rawValue }.map(\.text))
            .joined(separator: ", ")
    }
}

/// Öffnet die Einstellungen der App bzw. ihre Mitteilungseinstellungen.
enum SystemSettingsLink {
    @MainActor static var app: URL? { URL(string: UIApplication.openSettingsURLString) }
    @MainActor static var notifications: URL? { URL(string: UIApplication.openNotificationSettingsURLString) }
}
