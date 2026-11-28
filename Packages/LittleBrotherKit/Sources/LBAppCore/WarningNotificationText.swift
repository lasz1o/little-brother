import Foundation
import LBDomain

// Texte der Hinweis-Mitteilungen: ohne Ort, Adresse oder Kamera-ID, nur gerundete
// Entfernung und auf Wunsch die Bauform. Liegen im Paket, damit sie per Unit-Test geprüft werden;
// die Übersetzungen stehen im Katalog der App (`Bundle.main`, Extraktion „manual“).

public enum WarningNotificationText {
    /// „ca.“-Entfernung: auf 10 m gerundet, mindestens 10 m.
    public static func roundedMeters(_ meters: Double) -> Int {
        max(10, Int((meters / 10).rounded()) * 10)
    }

    public static func distanceTitle(meters: Double) -> String {
        let rounded = roundedMeters(meters)
        return String(localized: "Bekannte Kamera in ca. \(rounded) m")
    }

    public static func title(for alert: WarningAlert) -> String {
        let distance = alert.nearest?.distanceMeters ?? 0
        guard alert.hits.count > 1 else { return distanceTitle(meters: distance) }
        let rounded = roundedMeters(distance)
        return String(localized: "\(alert.hits.count) Kameras, nächste in ca. \(rounded) m")
    }

    public static func details(for alert: WarningAlert) -> String {
        guard let nearest = alert.nearest else { return "" }
        let type = cameraTypeName(nearest.camera.type)
        guard alert.hits.count > 1 else { return type }
        return String(localized: "Nächste: \(type)")
    }

    /// Titel des Bereichshinweises (Modus „sparsam“): ohne Anzahl, damit er neben der Zeitangabe passt.
    public static func areaTitle(cameraCount: Int) -> String {
        cameraCount == 1
            ? String(localized: "Bekannte Kamera in der Nähe")
            : String(localized: "Bekannte Kameras in der Nähe")
    }

    /// Text unter dem Bereichstitel: ungefähre Anzahl, ohne Entfernung.
    public static func areaBody(cameraCount: Int) -> String {
        cameraCount == 1
            ? String(localized: "Hinweis im Hintergrund, ohne genaue Entfernung.")
            : String(localized: "Etwa \(cameraCount) im Umkreis – Hinweis im Hintergrund, ohne genaue Entfernung.")
    }

    public static func cameraTypeName(_ type: CameraType) -> String {
        switch type {
        case .unknown: String(localized: "Kamera, Bauform unbekannt")
        case .fixed: String(localized: "Feste Kamera")
        case .dome: String(localized: "Kuppelkamera")
        case .panning: String(localized: "Schwenkkamera")
        }
    }
}
