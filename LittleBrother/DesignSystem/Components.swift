import LBAppCore
import LBData
import LBDomain
import SwiftUI

/// Symbol mit fester Breite für Attributzeilen.
struct AttributeIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .foregroundStyle(LBColor.secondaryText)
            .frame(width: 28)
            .accessibilityHidden(true)
    }
}

/// Titel und Wert nebeneinander, bei Bedienungshilfen-Schriftgrößen untereinander, damit lange
/// deutsche Wörter nicht abgeschnitten werden; der Wert in kontraststarkem Nebentext statt im
/// Systemgrau. Gilt app-weit über `RootView`.
struct AdaptiveLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        AdaptiveLabeledContent(configuration: configuration)
    }
}

private struct AdaptiveLabeledContent: View {
    let configuration: LabeledContentStyleConfiguration
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    configuration.label
                    configuration.content
                        .foregroundStyle(LBColor.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Mittig statt an der Grundlinie: Auch `Toggle` nutzt diesen Stil, und ein Schalter
                // ohne Text sank bei `.firstTextBaseline` unter seine Beschriftung.
                HStack(alignment: .center) {
                    configuration.label
                    Spacer(minLength: 12)
                    configuration.content
                        .foregroundStyle(LBColor.secondaryText)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension LabeledContentStyle where Self == AdaptiveLabeledContentStyle {
    static var adaptive: AdaptiveLabeledContentStyle { .init() }
}

extension View {
    /// Segmente bei normaler Schrift, bei Bedienungshilfen-Schriftgrößen ein Menü: Segmente wachsen
    /// mit Dynamic Type nicht mit.
    func adaptivePickerStyle() -> some View {
        modifier(AdaptivePickerStyle())
    }
}

private struct AdaptivePickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            content.pickerStyle(.menu)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

extension View {
    /// Knöpfe mit Rahmen (Glas, prominent): bei Bedienungshilfen-Schriftgrößen ein abgerundetes
    /// Rechteck statt der Kapsel, die bei mehrzeiligem Text zum Kreis wird und den Text überragt.
    /// Knöpfe mit eigener Form, etwa die runden Kartenknöpfe, behalten sie.
    func adaptiveButtonBorderShape() -> some View {
        modifier(AdaptiveButtonBorderShape())
    }
}

private struct AdaptiveButtonBorderShape: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.buttonBorderShape(
            dynamicTypeSize.isAccessibilitySize ? .roundedRectangle(radius: LBMetrics.chipCornerRadius) : .automatic
        )
    }
}

/// Kamera-Symbol in getönter Kreisfläche für Listen und Kurzinfo.
struct CameraBadge: View {
    let camera: Camera
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 36

    var body: some View {
        Image(systemName: CameraPresentation.markerSymbol(for: camera))
            .font(.body.weight(.semibold))
            .foregroundStyle(LBColor.onAccent)
            .frame(width: size, height: size)
            .background(camera.alpr == .yes ? LBColor.alpr : LBColor.camera, in: .circle)
            .accessibilityHidden(true)
    }
}

/// Nutzerverständliche Texte für Packfehler.
enum PackErrorText {
    static func title(for error: PackError) -> String {
        switch error {
        case .unsupportedVersion: String(localized: "App-Update nötig")
        case .insufficientStorage: String(localized: "Zu wenig Speicher")
        default: String(localized: "Kameradaten nicht verfügbar")
        }
    }

    static func message(for error: PackError) -> String {
        switch error {
        case .unsupportedVersion:
            String(localized: "Die Kameradaten haben ein neueres Format. Bitte aktualisiere die App. Es gehen keine Daten verloren.")
        case .insufficientStorage:
            String(localized: "Auf dem iPhone ist nicht genug Speicher frei, um die Kameradaten vorzubereiten.")
        case .seedMissing:
            String(localized: "Die mitgelieferten Kameradaten fehlen in dieser App-Version.")
        case .noActivePack:
            String(localized: "Es ist kein geprüfter Kameradatenbestand aktiv.")
        case .network, .updatesDisabled:
            String(localized: "Die Kameradaten konnten nicht geladen werden.")
        default:
            String(localized: "Die Prüfung der Kameradaten ist fehlgeschlagen. Die Daten werden nicht verwendet.")
        }
    }

    /// Ergebnis von „Jetzt prüfen“.
    static func updateFailure(_ error: PackError) -> String {
        switch error {
        case .network: String(localized: "Prüfung fehlgeschlagen. Bitte später erneut versuchen.")
        case .updatesDisabled: String(localized: "Updates sind in diesem Build deaktiviert.")
        case .unsupportedVersion: String(localized: "Für neue Kameradaten ist ein App-Update nötig.")
        default: String(localized: "Das angebotene Update war ungültig und wurde verworfen. Die bisherigen Daten bleiben aktiv.")
        }
    }
}

enum PackDateText {
    /// Datum des Datenstands, z. B. „16.10.2026“.
    static func short(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .omitted)
    }

    static func long(_ date: Date) -> String {
        date.formatted(date: .long, time: .shortened)
    }
}

extension PackInfo.Origin {
    var displayName: String {
        switch self {
        case .bundled: String(localized: "Mit der App ausgeliefert")
        case .downloaded: String(localized: "Heruntergeladen")
        }
    }
}

enum AppInfo {
    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }

    static var systemVersion: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }
}
