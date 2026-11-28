import Foundation
import LBAppCore
import LBDomain

// Anzeigenamen und SF Symbols für Pack-Enums. Status und Typ erscheinen immer als Text
// und Symbol, nie nur über Farbe.

nonisolated extension CameraType {
    var displayName: String {
        switch self {
        case .fixed: String(localized: "Feste Kamera")
        case .dome: String(localized: "Kuppelkamera")
        case .panning: String(localized: "Schwenkkamera")
        case .unknown: String(localized: "Kamera")
        }
    }

    /// Wert für die Attributliste („Bauform“).
    var attributeValue: String {
        switch self {
        case .fixed: String(localized: "fest")
        case .dome: String(localized: "Kuppel")
        case .panning: String(localized: "schwenkbar")
        case .unknown: String(localized: "unbekannt")
        }
    }

    var symbolName: String {
        switch self {
        case .fixed: "video.fill"
        case .dome: "circle.bottomhalf.filled"
        case .panning: "camera.rotate.fill"
        case .unknown: "video"
        }
    }
}

nonisolated extension MountType {
    var displayName: String {
        switch self {
        case .wall: String(localized: "Wand")
        case .pole: String(localized: "Mast")
        case .ceiling: String(localized: "Decke")
        case .streetLamp: String(localized: "Straßenlaterne")
        case .other: String(localized: "sonstige")
        case .unknown: String(localized: "unbekannt")
        }
    }

    var symbolName: String {
        switch self {
        case .wall: "rectangle.portrait"
        case .pole: "signpost.right"
        case .ceiling: "lamp.ceiling"
        case .streetLamp: "lamp.floor"
        case .other: "ellipsis.circle"
        case .unknown: "questionmark.circle"
        }
    }
}

nonisolated extension SurveillanceZone {
    var displayName: String {
        switch self {
        case .town: String(localized: "Öffentlicher Raum")
        case .parking: String(localized: "Parkplatz")
        case .traffic: String(localized: "Verkehr")
        case .shop: String(localized: "Geschäft")
        case .bank: String(localized: "Bank")
        case .building: String(localized: "Gebäude")
        case .other: String(localized: "Sonstiges")
        case .unknown: String(localized: "unbekannt")
        }
    }

    var symbolName: String {
        switch self {
        case .town: "building.2"
        case .parking: "parkingsign"
        case .traffic: "car"
        case .shop: "storefront"
        case .bank: "building.columns"
        case .building: "building"
        case .other: "ellipsis.circle"
        case .unknown: "questionmark.circle"
        }
    }
}

nonisolated extension SurveillanceArea {
    var displayName: String {
        switch self {
        case .public: String(localized: "Öffentlicher Bereich")
        case .outdoor: String(localized: "Privater Außenbereich")
        case .indoor: String(localized: "Innenraum")
        case .unknown: String(localized: "unbekannt")
        }
    }

    var symbolName: String {
        switch self {
        case .public: "person.2"
        case .outdoor: "house"
        case .indoor: "door.left.hand.open"
        case .unknown: "questionmark.circle"
        }
    }
}

nonisolated extension ALPRCapability {
    var displayName: String {
        switch self {
        case .yes: String(localized: "ja")
        case .no: String(localized: "nein")
        case .unknown: String(localized: "keine Angabe")
        }
    }

    var symbolName: String {
        switch self {
        case .yes: "licenseplate"
        case .no: "minus.circle"
        case .unknown: "questionmark.circle"
        }
    }
}

/// Warum eine Kamera nie einen Hinweis auslöst (`WarningPolicy`); Detail und Kurzinfo nennen den Grund aus
/// `WarningPolicy.disclosedExclusion(for:)`. Die Blitzer-Nähe bekommt bewusst denselben neutralen Text wie eine
/// sonstige Sperre im Datenstand, damit die App nie zeigt, wo ein Blitzer steht.
nonisolated extension WarningPolicy.Exclusion {
    /// Kurzer Grund, z. B. „Kennzeichenerfassung“.
    var reason: String {
        switch self {
        case .trafficZone: String(localized: "Verkehrsüberwachung")
        case .licensePlateRecognition: String(localized: "Kennzeichenerfassung")
        case .nearSpeedEnforcement, .suppressedByData: String(localized: "im Datenstand ausgeschlossen")
        case .status: String(localized: "unsicherer Status")
        }
    }

    /// Ein bis zwei Sätze Begründung für die Detailansicht.
    var explanation: String {
        switch self {
        case .trafficZone:
            String(localized: "Kameras zur Verkehrsüberwachung lösen keine Hinweise aus, weil die Rechtslage nach § 23 Abs. 1c StVO für sie ungeklärt ist.")
        case .licensePlateRecognition:
            String(localized: "Kameras mit Kennzeichenerfassung lösen keine Hinweise aus, weil die Rechtslage nach § 23 Abs. 1c StVO für sie ungeklärt ist.")
        case .nearSpeedEnforcement, .suppressedByData:
            String(localized: "Der Datenstand schließt diese Kamera von Hinweisen aus, zum Beispiel aus rechtlichen Gründen.")
        case .status:
            String(localized: "Kameras mit unsicherem Status (veraltet, umstritten, entfernt) lösen keine Hinweise aus.")
        }
    }
}

nonisolated extension CameraFilter.ALPRMode {
    var displayName: String {
        switch self {
        case .include: String(localized: "Alle Kameras")
        case .only: String(localized: "Nur mit Kennzeichenerfassung")
        case .exclude: String(localized: "Ohne Kennzeichenerfassung")
        }
    }
}

nonisolated extension SourceKind {
    var displayName: String {
        switch self {
        case .openStreetMap: String(localized: "OpenStreetMap")
        case .community: String(localized: "Community")
        case .unknown: String(localized: "unbekannte Quelle")
        }
    }

    var symbolName: String {
        switch self {
        case .openStreetMap: "map"
        case .community: "person.2"
        case .unknown: "questionmark.circle"
        }
    }
}

nonisolated enum CameraPresentation {
    /// Marker-Symbol: Kennzeichenerfassung hat Vorrang vor der Bauform, damit ALPR unterscheidbar bleibt.
    static func markerSymbol(for camera: Camera) -> String {
        camera.alpr == .yes ? ALPRCapability.yes.symbolName : camera.type.symbolName
    }

    /// Kurzer Titel für Listen und Kurzinfo.
    static func title(for camera: Camera) -> String {
        camera.alpr == .yes
            ? String(localized: "\(camera.type.displayName) mit Kennzeichenerfassung")
            : camera.type.displayName
    }

    /// VoiceOver-Gesamtlabel, z. B. „Kuppelkamera, ungefähr 120 Meter, OpenStreetMap“.
    static func accessibilityLabel(for camera: Camera, distanceMeters: Double?) -> String {
        var parts = [title(for: camera)]
        if let distanceMeters {
            parts.append(DistanceText.spoken(distanceMeters))
        }
        parts.append(camera.source.kind.displayName)
        return parts.joined(separator: ", ")
    }

    /// Blickrichtung als Himmelsrichtung mit Gradzahl, z. B. „Nordost (45°)“.
    static func directionText(_ degrees: Double?) -> String {
        guard let degrees, degrees.isFinite else { return String(localized: "unbekannt") }
        let names = [
            String(localized: "Nord"), String(localized: "Nordost"), String(localized: "Ost"),
            String(localized: "Südost"), String(localized: "Süd"), String(localized: "Südwest"),
            String(localized: "West"), String(localized: "Nordwest"),
        ]
        let normalized = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let index = Int((normalized / 45).rounded()) % names.count
        return String(localized: "\(names[index]) (\(Int(normalized.rounded()))°)")
    }

    /// „OpenStreetMap · zuletzt geändert am 3. Oktober 2026“.
    static func sourceLine(for source: CameraSource) -> String {
        guard let updated = source.updatedAt else { return source.kind.displayName }
        let date = updated.formatted(date: .long, time: .omitted)
        return String(localized: "\(source.kind.displayName) · zuletzt geändert am \(date)")
    }
}
