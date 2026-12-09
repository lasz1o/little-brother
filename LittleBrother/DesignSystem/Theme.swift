import SwiftUI
import UIKit

/// Semantische Farben; alle passen sich Dark Mode und erhöhtem Kontrast an. Destruktive Knöpfe in
/// Listen setzen `failure` ausdrücklich, weil SwiftUI sonst Systemrot (3,6:1 auf Weiß) nimmt.
///
/// Farben für Text erreichen auf allen Listen- und Sheet-Hintergründen mindestens 4,5:1 (WCAG AA).
/// Sie nehmen Apples Werte für erhöhten Kontrast schon im Normalfall, weil die
/// Standardwerte (`.secondary`, Systemrot, Systemorange) auf Weiß darunter bleiben.
///
/// Farbthema „Iris“ nach dem App-Icon: Akzent ist dessen obere Farbe #763DFE (5,4:1 auf Weiß), im
/// Dunkelmodus #A97BFF (5,6:1 auf #1C1C1E). Einzelkameras tragen das Iris-Violett, Gruppen ein dunkles
/// Tintenviolett, Kennzeichenerfassung und Warnhinweise einheitlich Bernstein (#A85B00 / #FFB340),
/// Stopp- und Fehleraktionen ein kühles Karminrot (#C81D4E / #FF5C7A).
enum LBColor {
    static let cameraMarker = dynamicUIColor(light: 0x763DFE, dark: 0x8E5BFF, lightHigh: 0x5E2BD9, darkHigh: 0xA97BFF)
    static let alprMarker = dynamicUIColor(light: 0xA85B00, dark: 0xFFB340, lightHigh: 0x8A4900, darkHigh: 0xFFC466)
    /// Weiße Anzahl auf dem Cluster-Marker (MapKit zeichnet sie immer weiß): 14,3:1 hell, 9,3:1 dunkel.
    static let clusterMarker = dynamicUIColor(light: 0x2E2547, dark: 0x4B3E78, lightHigh: 0x231C38, darkHigh: 0x3D3266)
    static let aggregateFill = UIColor.secondarySystemBackground
    static let aggregateStroke = dynamicUIColor(light: 0x763DFE, dark: 0xA97BFF, lightHigh: 0x5E2BD9, darkHigh: 0xB49CFF)

    static let camera = Color(uiColor: cameraMarker)
    static let alpr = Color(uiColor: alprMarker)
    /// Nebentext statt `.secondary`: Apples systemGray für erhöhten Kontrast, bei aktivem
    /// „Kontrast erhöhen“ noch eine Stufe kräftiger.
    static let secondaryText = dynamic(light: 0x59595E, dark: 0xAEAEB2, lightHigh: 0x48484C, darkHigh: 0xC7C7CC)
    static let warning = dynamic(light: 0xA85B00, dark: 0xFFB340, lightHigh: 0x8A4900, darkHigh: 0xFFC466)
    static let failure = dynamic(light: 0xC81D4E, dark: 0xFF5C7A, lightHigh: 0xA8143F, darkHigh: 0xFF8298)
    /// Schrift auf gefüllten Akzentknöpfen: weiß, im Dunkelmodus dunkles Violett. Weiß auf dem hellen
    /// Akzent des Dunkelmodus käme nur auf 3,1:1, so sind es 6,3:1.
    static let onAccentUI = dynamicUIColor(light: 0xFFFFFF, dark: 0x120B24, lightHigh: 0xFFFFFF, darkHigh: 0x120B24)
    static let onAccent = Color(uiColor: onAccentUI)
    /// Hintergrund von Startbild und Startanimation, wie das Icon: Iris hell, fast Schwarz dunkel.
    static let launchBackground = dynamic(light: 0x763DFE, dark: 0x0E0E0F, lightHigh: 0x763DFE, darkHigh: 0x0E0E0F)
    /// Logo auf diesem Hintergrund: weiß hell, Iris dunkel (wie das dunkle Icon).
    static let launchLogo = dynamic(light: 0xFFFFFF, dark: 0x8A55FF, lightHigh: 0xFFFFFF, darkHigh: 0x9A6BFF)
    /// Schriftzug der Startanimation.
    static let launchText = dynamic(light: 0xFFFFFF, dark: 0xF2EEFA, lightHigh: 0xFFFFFF, darkHigh: 0xFFFFFF)

    /// `nonisolated` und `@Sendable`: SwiftUI löst Farben auch beim asynchronen Rendern außerhalb des
    /// Hauptthreads auf; eine (per Modul-Standard) MainActor-isolierte Closure brach dort mit einem
    /// Isolationsfehler ab (Absturz in den UI-Tests).
    private nonisolated static func dynamic(light: Int, dark: Int, lightHigh: Int, darkHigh: Int) -> Color {
        Color(uiColor: dynamicUIColor(light: light, dark: dark, lightHigh: lightHigh, darkHigh: darkHigh))
    }

    private nonisolated static func dynamicUIColor(light: Int, dark: Int, lightHigh: Int, darkHigh: Int) -> UIColor {
        UIColor { @Sendable traits in
            let high = traits.accessibilityContrast == .high
            let hex = traits.userInterfaceStyle == .dark ? (high ? darkHigh : dark) : (high ? lightHigh : light)
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

enum LBMetrics {
    /// Mindestgröße für Tippziele (Human Interface Guidelines).
    static let minimumTapTarget: CGFloat = 44
    /// Eckenradius der Glas-Chips auf der Karte: einzeilig wie eine Kapsel, mehrzeilig (große
    /// Schrift) ein abgerundetes Rechteck, damit der Text nicht über die Rundung hinausragt.
    static let chipCornerRadius: CGFloat = minimumTapTarget / 2
}

extension View {
    /// Erweitert die Trefferfläche auf mindestens 44 × 44 pt.
    func minimumTapTarget() -> some View {
        frame(minWidth: LBMetrics.minimumTapTarget, minHeight: LBMetrics.minimumTapTarget)
            .contentShape(.rect)
    }
}
