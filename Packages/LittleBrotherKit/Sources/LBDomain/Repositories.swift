import Foundation

/// Uhr als Abhängigkeit, damit Zeitlogik deterministisch testbar ist.
/// (Bewusst nicht `Clock`, um nicht mit `Swift.Clock` zu kollidieren.)
public protocol WallClock: Sendable {
    var now: Date { get }
}

public struct SystemWallClock: WallClock {
    public init() {}
    public var now: Date { Date() }
}

/// Metadaten des aktiven Kamerapacks.
public struct PackInfo: Hashable, Sendable {
    public var countryCode: String
    /// Monoton steigende Generation; schützt vor Downgrades.
    public var generation: Int64
    public var packSchemaVersion: Int
    public var createdAt: Date
    /// Stand der Quelldaten (z. B. OSM-Replikationszeitpunkt).
    public var sourceSnapshotAt: Date
    public var recordCount: Int
    public var license: String
    public var attribution: String
    public var sizeBytes: Int64
    public var origin: Origin

    public enum Origin: String, Hashable, Sendable, Codable {
        /// Mit der App ausgelieferter Seed-Pack.
        case bundled
        /// Später heruntergeladene Generation.
        case downloaded
    }

    public init(
        countryCode: String,
        generation: Int64,
        packSchemaVersion: Int,
        createdAt: Date,
        sourceSnapshotAt: Date,
        recordCount: Int,
        license: String,
        attribution: String,
        sizeBytes: Int64,
        origin: Origin
    ) {
        self.countryCode = countryCode
        self.generation = generation
        self.packSchemaVersion = packSchemaVersion
        self.createdAt = createdAt
        self.sourceSnapshotAt = sourceSnapshotAt
        self.recordCount = recordCount
        self.license = license
        self.attribution = attribution
        self.sizeBytes = sizeBytes
        self.origin = origin
    }

    /// Hinweis „Daten veraltet“ nach sieben Tagen ohne Aktualisierung.
    public static let staleAfter: TimeInterval = 7 * 24 * 60 * 60
    /// Ohne Netz-Updates kommen neue Daten nur mit App-Updates; dann erst nach 60 Tagen. Sonst
    /// sähe jeder Nutzer den Hinweis eine Woche nach jedem Release.
    public static let staleAfterWithoutRemoteUpdates: TimeInterval = 60 * 24 * 60 * 60

    public func isStale(now: Date, remoteUpdates: Bool = true) -> Bool {
        now.timeIntervalSince(sourceSnapshotAt) > (remoteUpdates ? Self.staleAfter : Self.staleAfterWithoutRemoteUpdates)
    }
}

/// Lesender Zugriff auf lokale Kameradaten. Alle Abfragen laufen außerhalb des Main Thread.
public protocol CameraQuerying: Sendable {
    /// Kameras im Rechteck; höchstens `limit` Einträge, ohne garantierte Reihenfolge.
    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera]
    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int
    /// Aggregierte Rasterzellen der Kantenlänge `cellSizeDegrees` (Breite und Länge).
    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate]
    /// Kameras im Umkreis, aufsteigend nach exakter Distanz sortiert.
    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    func camera(id: CameraID) async throws -> Camera?
}
