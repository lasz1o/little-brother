import SwiftUI

/// Erklärt vor einem Systemdialog, wofür eine Berechtigung gebraucht wird
/// (Berechtigungsleiter). Bei Verweigerung führt ein Link in die Einstellungen.
struct WarningPermissionPrimer: View {
    enum Kind {
        case locationWhenInUse
        case notifications
        case locationAlways
    }

    let kind: Kind
    let isDenied: Bool
    let onContinue: () async -> Void
    let onBack: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var isWorking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: symbol)
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(benefit)
                if let limits {
                    Label(limits, systemImage: "exclamationmark.circle")
                        .foregroundStyle(LBColor.secondaryText)
                }
                Label(localProcessing, systemImage: "lock.shield")
                    .foregroundStyle(LBColor.secondaryText)

                if isDenied {
                    Text(deniedText)
                        .font(.callout.weight(.semibold))
                    Button {
                        if let url = settingsURL { openURL(url) }
                    } label: {
                        Text("Einstellungen öffnen")
                            .foregroundStyle(LBColor.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        isWorking = true
                        Task {
                            await onContinue()
                            isWorking = false
                        }
                    } label: {
                        Text("Weiter")
                            .foregroundStyle(LBColor.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking)
                    .accessibilityIdentifier("permissionPrimer.continue")
                    Text(promptHint)
                        .font(.footnote)
                        .foregroundStyle(LBColor.secondaryText)
                }
                Button("Zurück", action: onBack)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("permissionPrimer.back")
            }
            .padding()
        }
    }

    private var symbol: String {
        switch kind {
        case .locationWhenInUse: "location.circle"
        case .notifications: "bell.badge"
        case .locationAlways: "location.north.circle"
        }
    }

    private var title: String {
        switch kind {
        case .locationWhenInUse: String(localized: "Standort für Hinweise")
        case .notifications: String(localized: "Mitteilungen für Hinweise")
        case .locationAlways: String(localized: "Standort „Immer“ für passive Hinweise")
        }
    }

    private var benefit: String {
        switch kind {
        case .locationWhenInUse:
            String(localized: "Damit LittleBrother dich unterwegs auf bekannte Kameras in deinem Radius hinweisen kann, braucht die App während der Sitzung deinen genauen Standort. Solange die Sitzung läuft, zeigt iOS den blauen Standortindikator.")
        case .notifications:
            String(localized: "Hinweise erscheinen als Mitteilung, auch bei gesperrtem iPhone. Der Sperrbildschirm zeigt standardmäßig nur „Bekannte Kamera in ca. 80 m“, ohne Ort oder Adresse. LittleBrother umgeht keinen Fokus und nutzt keine kritischen Hinweise.")
        case .locationAlways:
            String(localized: "Die passive Überwachung meldet sich auch ohne gestartete Sitzung. Dafür registriert LittleBrother bis zu 19 Bereiche um bekannte Kameras bei iOS; iOS weckt die App, wenn du einen davon betrittst.")
        }
    }

    private var limits: String? {
        switch kind {
        case .locationAlways:
            String(localized: "Experimentell: Hinweise können deutlich später kommen oder ausbleiben, vor allem im Stromsparmodus oder ohne Hintergrundaktualisierung. iOS speichert die Mittelpunkte der registrierten Bereiche lokal, auch über das Beenden der App hinaus.")
        case .locationWhenInUse, .notifications:
            nil
        }
    }

    private var localProcessing: String {
        switch kind {
        case .locationWhenInUse, .locationAlways:
            String(localized: "Dein Standort wird nur auf diesem iPhone ausgewertet. LittleBrother sendet ihn nicht an eigene Server und speichert keinen Verlauf.")
        case .notifications:
            String(localized: "Hinweise entstehen lokal auf diesem iPhone. Es gibt keine Push-Mitteilungen von einem Server.")
        }
    }

    private var promptHint: String {
        switch kind {
        case .locationWhenInUse: String(localized: "Danach fragt iOS nach. Wähle „Beim Verwenden der App erlauben“.")
        case .notifications: String(localized: "Danach fragt iOS, ob LittleBrother Mitteilungen senden darf.")
        case .locationAlways: String(localized: "Danach fragt iOS nach. Wähle „Immer erlauben“.")
        }
    }

    private var deniedText: String {
        switch kind {
        case .locationWhenInUse: String(localized: "Standortzugriff ist nicht erlaubt. Du kannst ihn in den Einstellungen unter „Standort“ ändern.")
        case .notifications: String(localized: "Mitteilungen sind nicht erlaubt. Du kannst sie in den Einstellungen unter „Mitteilungen“ erlauben.")
        case .locationAlways: String(localized: "„Immer“ ist nicht erlaubt. Ohne diese Freigabe bleibt die passive Überwachung eingeschränkt. Du kannst es in den Einstellungen unter „Standort“ ändern.")
        }
    }

    private var settingsURL: URL? {
        kind == .notifications ? SystemSettingsLink.notifications : SystemSettingsLink.app
    }
}

#Preview("Standort") {
    WarningPermissionPrimer(kind: .locationWhenInUse, isDenied: false, onContinue: {}, onBack: {})
}

#Preview("Immer, verweigert") {
    WarningPermissionPrimer(kind: .locationAlways, isDenied: true, onContinue: {}, onBack: {})
}
