import Foundation

/// Stabile öffentliche Kamera-ID. Für OSM-Objekte deterministisch als UUIDv5 aus
/// der Quellreferenz abgeleitet (siehe contracts/pack-format-v1.md).
public struct CameraID: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UUID

    public init(rawValue: UUID) { self.rawValue = rawValue }

    public init?(string: String) {
        guard let uuid = UUID(uuidString: string) else { return nil }
        self.rawValue = uuid
    }

    /// Kanonische Kleinschreibung wie im Pack.
    public var description: String { rawValue.uuidString.lowercased() }
}

/// Gemeinsame Basis für Pack-Enums: unbekannte Zahlenwerte werden zu `.unknown`
/// (bzw. `.other`), nie zu einem Absturz. Werte siehe contracts/enums.json.
public protocol PackEnum: RawRepresentable, CaseIterable, Hashable, Sendable, Codable where RawValue == Int {
    static var fallback: Self { get }
}

extension PackEnum {
    public init(packValue: Int) {
        self = Self(rawValue: packValue) ?? Self.fallback
    }
}

public enum CameraStatus: Int, PackEnum {
    case unknown = 0
    case imported = 1
    case provisional = 2
    case verified = 3
    case stale = 4
    case disputed = 5
    case removed = 6

    public static let fallback = CameraStatus.unknown
    /// Standard-Warnstatus („Alle bekannten“).
    public static let defaultWarnable: Set<CameraStatus> = [.imported, .provisional, .verified]
}

public enum CameraType: Int, PackEnum {
    case unknown = 0
    case fixed = 1
    case dome = 2
    case panning = 3

    public static let fallback = CameraType.unknown
}

public enum MountType: Int, PackEnum {
    case unknown = 0
    case wall = 1
    case pole = 2
    case ceiling = 3
    case streetLamp = 4
    case other = 99

    public static let fallback = MountType.other
}

/// `surveillance:zone` – was die Kamera überwacht.
public enum SurveillanceZone: Int, PackEnum {
    case unknown = 0
    case town = 1
    case parking = 2
    case traffic = 3
    case shop = 4
    case bank = 5
    case building = 6
    case other = 99

    public static let fallback = SurveillanceZone.other
}

/// `surveillance=*` – öffentlicher Raum oder privater Außenbereich.
/// Innenraumkameras werden nicht publiziert.
public enum SurveillanceArea: Int, PackEnum {
    case unknown = 0
    case `public` = 1
    case outdoor = 2
    case indoor = 3

    public static let fallback = SurveillanceArea.unknown
}

/// Automatische Kennzeichenerfassung ist eine Funktion, keine Bauform.
public enum ALPRCapability: Int, PackEnum {
    case unknown = 0
    case yes = 1
    case no = 2

    public static let fallback = ALPRCapability.unknown
}

/// Ob die Pipeline Hinweise für die Kamera aus Umgebungsgründen sperrt (`camera.hint_policy`, ab Pack-Schema 2,
/// ADR 0001). Nur `.allowed` lässt Hinweise zu; unbekannte Werte werden zu `.suppressedOther` (fail-safe).
/// Zone `traffic`, ALPR und Status sperren unabhängig davon (`WarningPolicy`).
public enum HintPolicy: Int, PackEnum {
    case allowed = 0
    /// ≤ 100 m an einem Blitzer bzw. Enforcement-Gerät (§ 23 Abs. 1c StVO).
    case suppressedNearEnforcement = 1
    /// Sammelwert für künftige Gründe und Fallback für unbekannte Werte.
    case suppressedOther = 99

    public static let fallback = HintPolicy.suppressedOther
}

public enum SourceKind: Int, PackEnum {
    case unknown = 0
    case openStreetMap = 1
    case community = 2

    public static let fallback = SourceKind.unknown
}

public struct CameraSource: Hashable, Sendable {
    public var kind: SourceKind
    /// Quellreferenz, bei OSM z. B. `node/123456`.
    public var reference: String
    public var version: Int?
    public var updatedAt: Date?

    public init(kind: SourceKind, reference: String, version: Int? = nil, updatedAt: Date? = nil) {
        self.kind = kind
        self.reference = reference
        self.version = version
        self.updatedAt = updatedAt
    }

    /// Öffentliche Detailseite der Quelle, sofern vorhanden. Nur `node|way|relation/<Nummer>`: Der
    /// Verweis landet im Link und im Text einer OSM-Meldung.
    public var publicURL: URL? {
        switch kind {
        case .openStreetMap:
            reference.wholeMatch(of: /(node|way|relation)\/[1-9][0-9]{0,15}/) != nil
                ? URL(string: "https://www.openstreetmap.org/\(reference)")
                : nil
        case .community, .unknown: nil
        }
    }
}

public struct Camera: Identifiable, Hashable, Sendable {
    public var id: CameraID
    public var coordinate: Coordinate
    public var status: CameraStatus
    public var type: CameraType
    public var mount: MountType
    public var zone: SurveillanceZone
    public var area: SurveillanceArea
    /// Blickrichtung in Grad [0, 360); `nil` wenn unbekannt oder mehrdeutig.
    public var directionDegrees: Double?
    public var alpr: ALPRCapability
    public var source: CameraSource
    public var confirmationCount: Int
    public var lastConfirmedAt: Date?
    /// Hinweissperre aus dem Pack; Packs mit Schema 1 liefern `.allowed` (pack-format-v1.md §8).
    public var hintPolicy: HintPolicy

    public init(
        id: CameraID,
        coordinate: Coordinate,
        status: CameraStatus,
        type: CameraType = .unknown,
        mount: MountType = .unknown,
        zone: SurveillanceZone = .unknown,
        area: SurveillanceArea = .unknown,
        directionDegrees: Double? = nil,
        alpr: ALPRCapability = .unknown,
        source: CameraSource,
        confirmationCount: Int = 0,
        lastConfirmedAt: Date? = nil,
        hintPolicy: HintPolicy = .allowed
    ) {
        self.id = id
        self.coordinate = coordinate
        self.status = status
        self.type = type
        self.mount = mount
        self.zone = zone
        self.area = area
        self.directionDegrees = directionDegrees
        self.alpr = alpr
        self.source = source
        self.confirmationCount = confirmationCount
        self.lastConfirmedAt = lastConfirmedAt
        self.hintPolicy = hintPolicy
    }
}

/// Kamera mit Entfernung zu einem Bezugspunkt.
public struct CameraDistance: Hashable, Sendable, Identifiable {
    public var camera: Camera
    public var distanceMeters: Double

    public var id: CameraID { camera.id }

    public init(camera: Camera, distanceMeters: Double) {
        self.camera = camera
        self.distanceMeters = distanceMeters
    }
}

/// Aggregierte Rasterzelle für weite Zoomstufen.
public struct CameraAggregate: Hashable, Sendable, Identifiable {
    /// Stabiler Zellschlüssel innerhalb einer Zellgröße.
    public var id: String
    /// Schwerpunkt der enthaltenen Kameras.
    public var coordinate: Coordinate
    public var count: Int
    public var bounds: GeoRect

    public init(id: String, coordinate: Coordinate, count: Int, bounds: GeoRect) {
        self.id = id
        self.coordinate = coordinate
        self.count = count
        self.bounds = bounds
    }
}
