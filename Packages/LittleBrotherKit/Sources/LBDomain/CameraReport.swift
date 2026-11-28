import Foundation

// Meldungen als anonyme OSM-Notes: „Kamera fehlt?“ am GPS-Standort und
// „Problem mit dieser Kamera“ an der Position des OSM-Objekts. Rein und ohne Plattformbezug; den
// Versand übernimmt LBData, den Ablauf LBAppCore.

/// Fertige Note: Position und exakter Text, so wie sie an OpenStreetMap gehen.
public struct OSMNoteDraft: Hashable, Sendable {
    public var coordinate: Coordinate
    public var text: String

    public init(coordinate: Coordinate, text: String) {
        self.coordinate = coordinate
        self.text = text
    }
}

/// Vorgeschlagenes OSM-Tag („Schlüssel=Wert“).
public struct OSMTag: Hashable, Sendable, CustomStringConvertible {
    public var key: String
    public var value: String

    public init(_ key: String, _ value: String) {
        self.key = key
        self.value = value
    }

    public var description: String { "\(key)=\(value)" }
}

/// Was die gemeldete Kamera laut Meldendem überwacht.
public enum MonitoredArea: String, Hashable, Sendable, CaseIterable {
    /// Straße, Platz, Bahnhof o. Ä.; schlägt `surveillance=public` vor.
    case publicSpace
    /// „weiß nicht“ lässt `surveillance` weg.
    case unknown
}

/// Meldung einer nicht verzeichneten Kamera am aktuellen Standort.
public struct MissingCameraReport: Hashable, Sendable {
    /// Ausschließlich aus Core Location, nie aus dem Kartenbild.
    public var position: LocationFix
    /// Nur `.publicSpace` schlägt `surveillance=public` vor; ohne diesen Wert übernimmt die Pipeline die Kamera nicht.
    public var area: MonitoredArea
    /// `.unknown` („weiß nicht“) lässt `camera:type` weg.
    public var type: CameraType
    /// Nur `.wall`, `.pole`, `.ceiling` werden als Tag vorgeschlagen; alles andere lässt `camera:mount` weg.
    public var mount: MountType
    /// Per Kompass übernommen, in Grad [0, 360).
    public var directionDegrees: Int?
    public var description: String

    public init(
        position: LocationFix,
        area: MonitoredArea = .unknown,
        type: CameraType = .unknown,
        mount: MountType = .unknown,
        directionDegrees: Int? = nil,
        description: String = ""
    ) {
        self.position = position
        self.area = area
        self.type = type
        self.mount = mount
        self.directionDegrees = directionDegrees
        self.description = description
    }
}

/// Problem mit einer bekannten Kamera aus den OSM-Daten.
public struct CameraProblemReport: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        /// Die Kamera existiert vor Ort nicht mehr.
        case removed
        /// Typ, Montage, Richtung o. Ä. stimmen nicht; Beschreibung ist Pflicht.
        case wrongDetails
    }

    public var camera: Camera
    public var kind: Kind
    public var description: String

    public init(camera: Camera, kind: Kind, description: String = "") {
        self.camera = camera
        self.kind = kind
        self.description = description
    }
}

public enum CameraReport: Hashable, Sendable {
    case missing(MissingCameraReport)
    case problem(CameraProblemReport)
}

public enum CameraReportIssue: Hashable, Sendable {
    /// Ungültige Koordinate.
    case invalidPosition
    /// Die Kamera hat keine öffentliche OSM-Referenz.
    case noOSMObject
    /// Beschreibung länger als `CameraReportPolicy.maxDescriptionLength`.
    case descriptionTooLong(length: Int)
    /// „Angaben falsch“ ohne Beschreibung, was falsch ist.
    case descriptionRequired
}

/// Grenzen für Meldungen.
public enum CameraReportPolicy {
    /// Höchste akzeptierte GPS-Genauigkeit in Metern.
    public static let maxAccuracyMeters: Double = 25
    /// Höchstes Alter eines Fixes.
    public static let maxFixAge: TimeInterval = 30
    /// Toleranz für Fixes aus der Zukunft (Uhrabweichung).
    public static let maxFutureSkew: TimeInterval = 5
    /// Bekannte Kameras in diesem Umkreis werden vor einer „Kamera fehlt?“-Meldung angeboten.
    public static let duplicateRadiusMeters: Double = 15
    /// Länge des Freitexts nach Normalisierung, in Zeichen.
    public static let maxDescriptionLength = 300
    /// Clientseitige Bremse gegen Spam: erfolgreiche Meldungen pro Kalendertag.
    public static let maxReportsPerDay = 10
    /// Grenze der OSM-API für Note-Texte (NoteComment, 2.000 Zeichen); der Text bleibt weit darunter.
    public static let osmTextLimit = 2_000

    /// Ein Fix ist nur frisch und genau genug für eine Meldung, wenn er höchstens 25 m ungenau
    /// und jünger als 30 s ist.
    public static func assess(_ fix: LocationFix, now: Date) -> FixAssessment {
        guard fix.coordinate.isValid, fix.horizontalAccuracy >= 0, fix.horizontalAccuracy.isFinite else { return .invalid }
        let age = now.timeIntervalSince(fix.timestamp)
        if age < -maxFutureSkew { return .inFuture }
        if age >= maxFixAge { return .stale }
        if fix.horizontalAccuracy > maxAccuracyMeters {
            return .tooInaccurate(accuracy: fix.horizontalAccuracy, required: maxAccuracyMeters)
        }
        return .usable
    }

    /// Freitext für die Note: Steuerzeichen entfernt, Zeilenumbrüche und Mehrfach-Leerzeichen
    /// zu einem Leerzeichen zusammengefasst, Ränder gekürzt. So bleibt der Note-Text strukturiert.
    public static func normalizedDescription(_ text: String) -> String {
        let scalars = text.unicodeScalars.map { scalar -> Character in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                ? " " : Character(scalar)
        }
        return String(scalars)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    /// Kompasswert als ganze Gradzahl in [0, 360).
    public static func normalizedDirection(_ degrees: Double) -> Int? {
        guard degrees.isFinite else { return nil }
        let rounded = Int(degrees.rounded()) % 360
        return rounded < 0 ? rounded + 360 : rounded
    }
}

extension CameraReport {
    /// Prüft die Meldung vor der Vorschau. Die Frische des Fixes prüft der Ablauf beim Erfassen.
    public var issues: [CameraReportIssue] {
        var issues: [CameraReportIssue] = []
        switch self {
        case .missing(let report):
            if !report.position.coordinate.isValid { issues.append(.invalidPosition) }
        case .problem(let report):
            if !report.camera.coordinate.isValid { issues.append(.invalidPosition) }
            if report.camera.source.publicURL == nil { issues.append(.noOSMObject) }
            if report.kind == .wrongDetails, normalizedDescription.isEmpty { issues.append(.descriptionRequired) }
        }
        let length = normalizedDescription.count
        if length > CameraReportPolicy.maxDescriptionLength { issues.append(.descriptionTooLong(length: length)) }
        return issues
    }

    public var isValid: Bool { issues.isEmpty }

    private var normalizedDescription: String {
        switch self {
        case .missing(let report): CameraReportPolicy.normalizedDescription(report.description)
        case .problem(let report): CameraReportPolicy.normalizedDescription(report.description)
        }
    }

    /// Note für OpenStreetMap; `nil`, wenn die Meldung ungültig ist.
    public var noteDraft: OSMNoteDraft? {
        guard isValid else { return nil }
        switch self {
        case .missing(let report):
            return OSMNoteDraft(coordinate: report.position.coordinate.roundedForNote, text: OSMNoteText.missing(report))
        case .problem(let report):
            return OSMNoteDraft(coordinate: report.camera.coordinate.roundedForNote, text: OSMNoteText.problem(report))
        }
    }
}

/// Note-Texte. Bewusst immer Deutsch (Zielgruppe ist die deutschsprachige OSM-Community),
/// unabhängig von der App-Sprache.
public enum OSMNoteText {
    static let attribution = "(gemeldet über die App LittleBrother)"
    static let hashtag = "#LittleBrother"

    public static func missing(_ report: MissingCameraReport) -> String {
        var lines = ["Fehlende Überwachungskamera \(attribution)."]
        lines.append("Vorschlag: " + suggestedTags(for: report).map(\.description).joined(separator: ", "))
        appendDescription(report.description, to: &lines)
        let accuracy = max(1, Int(report.position.horizontalAccuracy.rounded()))
        lines.append("Position per GPS, Genauigkeit ca. \(accuracy) m.")
        lines.append(hashtag)
        return lines.joined(separator: "\n")
    }

    public static func problem(_ report: CameraProblemReport) -> String {
        var lines: [String] = switch report.kind {
        case .removed: ["Überwachungskamera existiert nicht mehr \(attribution)."]
        case .wrongDetails: ["Angaben zu einer Überwachungskamera sind falsch \(attribution)."]
        }
        if let url = report.camera.source.publicURL {
            let version = report.camera.source.version.map { " (Version \($0))" } ?? ""
            lines.append("OSM-Objekt: \(url.absoluteString)\(version)")
        }
        appendDescription(report.description, to: &lines)
        lines.append(hashtag)
        return lines.joined(separator: "\n")
    }

    /// Tag-Vorschlag in fester Reihenfolge. Nur bekannte Werte; „weiß nicht“ lässt das Tag weg.
    /// Werte siehe contracts/enums.json und wiki.openstreetmap.org/wiki/Key:camera:type bzw. camera:mount.
    public static func suggestedTags(for report: MissingCameraReport) -> [OSMTag] {
        var tags = [
            OSMTag("man_made", "surveillance"),
        ]
        if report.area == .publicSpace { tags.append(OSMTag("surveillance", "public")) }
        tags.append(OSMTag("surveillance:type", "camera"))
        if let type = cameraTypeTag(report.type) { tags.append(OSMTag("camera:type", type)) }
        if let mount = cameraMountTag(report.mount) { tags.append(OSMTag("camera:mount", mount)) }
        if let direction = report.directionDegrees.flatMap({ CameraReportPolicy.normalizedDirection(Double($0)) }) {
            tags.append(OSMTag("camera:direction", String(direction)))
        }
        return tags
    }

    public static func cameraTypeTag(_ type: CameraType) -> String? {
        switch type {
        case .fixed: "fixed"
        case .dome: "dome"
        case .panning: "panning"
        case .unknown: nil
        }
    }

    /// Im Formular angeboten: Wand, Mast, Decke. Laterne und „andere“ sind Packwerte, keine Auswahl.
    public static func cameraMountTag(_ mount: MountType) -> String? {
        switch mount {
        case .wall: "wall"
        case .pole: "pole"
        case .ceiling: "ceiling"
        case .unknown, .streetLamp, .other: nil
        }
    }

    private static func appendDescription(_ text: String, to lines: inout [String]) {
        let description = CameraReportPolicy.normalizedDescription(text)
        guard !description.isEmpty else { return }
        lines.append("Beschreibung: \(description)")
    }
}

extension Coordinate {
    /// Sechs Nachkommastellen (≈ 0,1 m) genügen; mehr täuscht Genauigkeit nur vor.
    var roundedForNote: Coordinate {
        Coordinate(
            latitude: (latitude * 1_000_000).rounded() / 1_000_000,
            longitude: (longitude * 1_000_000).rounded() / 1_000_000
        )
    }
}
