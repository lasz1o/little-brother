import Foundation
import GRDB
import LBDomain
import OSLog
import Synchronization

/// Schreibgeschützt geöffneter Kamerapack (SQLite + R*Tree, contracts/pack-schema-v2.sql bzw. -v1.sql).
/// Rechteckabfragen filtern zuerst über den R*Tree (float32, nach außen gerundet) und prüfen
/// danach exakt gegen `camera.latitude/longitude`.
///
/// Gelesen werden alle Pack-Schemata von 1 bis `PackManifest.supportedPackSchema`. Spalten, die ein
/// älteres Schema nicht hat, liefern den Vertragswert (pack-format-v1.md §8): Schema 1 → `hint_policy = 0`.
final class CameraDatabase: CameraQuerying, Sendable {
    let url: URL
    /// Pack-Schema laut Manifest; bestimmt die abgefragten Spalten.
    let packSchema: Int
    private let columns: String
    private let queue: DatabaseQueue
    /// Laufende Leser und Schließwunsch: Geschlossen wird erst, wenn kein Leser mehr aktiv ist.
    private let lease = Mutex(Lease())

    private struct Lease {
        var readers = 0
        var closeRequested = false
        var closed = false
    }

    init(url: URL, packSchema: Int = PackManifest.supportedPackSchema) throws {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.label = "LBData.CameraDatabase"
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA trusted_schema = OFF")
            try db.execute(sql: "PRAGMA query_only = ON")
        }
        do {
            queue = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration)
        } catch {
            throw PackError.databaseInvalid("open")
        }
        self.url = url
        self.packSchema = packSchema
        self.columns = Self.columns(packSchema: packSchema)
    }

    /// Schließt die Verbindung, sobald laufende Abfragen beendet sind. Spätere Abfragen
    /// scheitern mit `PackError.noActivePack` (der `SwitchableCameraStore` wiederholt sie dann).
    func close() {
        let closeNow = lease.withLock { state -> Bool in
            state.closeRequested = true
            guard state.readers == 0, !state.closed else { return false }
            state.closed = true
            return true
        }
        if closeNow { closeConnection() }
    }

    // MARK: - Prüfung

    /// Vollprüfung vor der Aktivierung (contracts/pack-format-v1.md §5, Schritt 6).
    func verifyInstallation(against manifest: PackManifest) throws {
        guard manifest.pack.packSchema == packSchema else { throw PackError.metaMismatch("pack_schema") }
        try performValidation { db in
            let check = try String.fetchAll(db, sql: "PRAGMA quick_check")
            guard check == ["ok"] else { throw PackError.databaseInvalid("quick_check") }
            try Self.verifySchema(db, columns: columns)
            try Self.verifyMeta(db, against: manifest)

            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM camera") ?? -1
            guard count == manifest.pack.recordCount else { throw PackError.metaMismatch("record_count") }
            let indexed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM camera_rtree") ?? -1
            guard indexed == count else { throw PackError.databaseInvalid("camera_rtree") }
            guard try String.fetchOne(db, sql: "SELECT rtreecheck('camera_rtree')") == "ok" else {
                throw PackError.databaseInvalid("camera_rtree")
            }
            // Jede Kamera muss in ihrem R*Tree-Rechteck liegen, sonst fände der Vorfilter sie nicht.
            let covered = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM camera AS c JOIN camera_rtree AS r ON r.row_id = c.row_id
                WHERE c.latitude BETWEEN r.min_lat AND r.max_lat AND c.longitude BETWEEN r.min_lon AND r.max_lon
                """) ?? -1
            guard covered == count else { throw PackError.databaseInvalid("camera_rtree") }
        }
    }

    /// Schnelle Prüfung beim Öffnen einer bereits installierten Generation.
    func verifyOpened(against manifest: PackManifest) throws {
        guard manifest.pack.packSchema == packSchema else { throw PackError.metaMismatch("pack_schema") }
        try performValidation { db in
            try Self.verifySchema(db, columns: columns)
            try Self.verifyMeta(db, against: manifest)
        }
    }

    private func performValidation(_ body: (Database) throws -> Void) throws {
        do {
            try queue.read(body)
        } catch let error as PackError {
            throw error
        } catch {
            throw PackError.databaseInvalid("sqlite")
        }
    }

    private static func verifySchema(_ db: Database, columns: String) throws {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT name, type, sql FROM sqlite_master WHERE name IN ('camera', 'camera_rtree', 'pack_meta')"
        )
        var objects: [String: (type: String, sql: String)] = [:]
        for row in rows {
            guard let name = string(row[0]), let type = string(row[1]) else { continue }
            objects[name] = (type, string(row[2]) ?? "")
        }
        guard objects["camera"]?.type == "table", objects["pack_meta"]?.type == "table",
              let rtree = objects["camera_rtree"], rtree.type == "table",
              rtree.sql.lowercased().contains("using rtree")
        else { throw PackError.databaseInvalid("schema") }
        do {
            _ = try db.makeStatement(sql: "SELECT \(columns) FROM camera AS c LIMIT 0")
            _ = try db.makeStatement(sql: "SELECT row_id, min_lat, max_lat, min_lon, max_lon FROM camera_rtree LIMIT 0")
            _ = try db.makeStatement(sql: "SELECT key, value FROM pack_meta LIMIT 0")
        } catch {
            throw PackError.databaseInvalid("schema")
        }
    }

    private static func verifyMeta(_ db: Database, against manifest: PackManifest) throws {
        var meta: [String: String] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT key, value FROM pack_meta") {
            guard let key = string(row[0]), let value = string(row[1]) else { continue }
            meta[key] = value
        }
        guard meta["country_code"] == manifest.country else { throw PackError.metaMismatch("country_code") }
        guard meta["generation"].flatMap({ Int64($0) }) == manifest.generation else {
            throw PackError.metaMismatch("generation")
        }
        guard meta["pack_schema"].flatMap({ Int($0) }) == manifest.pack.packSchema else {
            throw PackError.metaMismatch("pack_schema")
        }
        guard meta["record_count"].flatMap({ Int($0) }) == manifest.pack.recordCount else {
            throw PackError.metaMismatch("record_count")
        }
        for key in ["created_at", "source_snapshot_at", "license", "attribution"] where (meta[key] ?? "").isEmpty {
            throw PackError.metaMismatch(key)
        }
    }

    // MARK: - CameraQuerying

    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        guard limit > 0, Self.isQueryable(rect) else { return [] }
        let filterClause = Self.filterClause(filter)
        let columns = self.columns
        return try await read { db in
            var result: [Camera] = []
            for part in rect.normalizedParts {
                let remaining = limit - result.count
                guard remaining > 0 else { break }
                let (whereSQL, arguments) = Self.whereClause(part, filterClause)
                let rows = try Row.fetchCursor(
                    db,
                    sql: "SELECT \(columns) FROM \(Self.joinedTables) WHERE \(whereSQL) LIMIT ?",
                    arguments: arguments + [remaining]
                )
                while let row = try rows.next() {
                    if let camera = Self.camera(from: row) { result.append(camera) }
                }
            }
            return result
        }
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        guard Self.isQueryable(rect) else { return 0 }
        let filterClause = Self.filterClause(filter)
        return try await read { db in
            var total = 0
            for part in rect.normalizedParts {
                let (whereSQL, arguments) = Self.whereClause(part, filterClause)
                total += try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM \(Self.joinedTables) WHERE \(whereSQL)",
                    arguments: arguments
                ) ?? 0
            }
            return total
        }
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        guard Self.isQueryable(rect), cellSizeDegrees.isFinite, cellSizeDegrees > 0 else { return [] }
        let filterClause = Self.filterClause(filter)
        let cells = try await read { db in
            var cells: [CellKey: CellSum] = [:]
            for part in rect.normalizedParts {
                let (whereSQL, arguments) = Self.whereClause(part, filterClause)
                // floor() ohne SQLite-Mathefunktionen: CAST schneidet zur Null hin ab, der Vergleich korrigiert negative Werte.
                let sql = """
                    SELECT cell_y, cell_x, COUNT(*), SUM(lat), SUM(lon) FROM (
                        SELECT lat, lon,
                            CAST(qy AS INTEGER) - (qy < CAST(qy AS INTEGER)) AS cell_y,
                            CAST(qx AS INTEGER) - (qx < CAST(qx AS INTEGER)) AS cell_x
                        FROM (
                            SELECT c.latitude AS lat, c.longitude AS lon, c.latitude / ? AS qy, c.longitude / ? AS qx
                            FROM \(Self.joinedTables) WHERE \(whereSQL)
                        )
                    ) GROUP BY cell_y, cell_x
                    """
                let rows = try Row.fetchCursor(
                    db,
                    sql: sql,
                    arguments: [cellSizeDegrees, cellSizeDegrees] + arguments
                )
                while let row = try rows.next() {
                    guard let y = Self.integer(row[0]), let x = Self.integer(row[1]), let count = Self.integer(row[2]),
                          let latitudeSum = Self.double(row[3]), let longitudeSum = Self.double(row[4])
                    else { continue }
                    let key = CellKey(x: x, y: y)
                    var sum = cells[key] ?? CellSum()
                    sum.count += Int(clamping: count)
                    sum.latitude += latitudeSum
                    sum.longitude += longitudeSum
                    cells[key] = sum
                }
            }
            return cells
        }
        return cells.map { key, sum in
            CameraAggregate(
                id: "\(key.x):\(key.y)",
                coordinate: Coordinate(
                    latitude: sum.latitude / Double(sum.count),
                    longitude: sum.longitude / Double(sum.count)
                ),
                count: sum.count,
                bounds: GeoRect(
                    minLatitude: Double(key.y) * cellSizeDegrees,
                    maxLatitude: (Double(key.y) + 1) * cellSizeDegrees,
                    minLongitude: Double(key.x) * cellSizeDegrees,
                    maxLongitude: (Double(key.x) + 1) * cellSizeDegrees
                )
            )
        }
        .sorted { $0.id < $1.id }
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        guard limit > 0, center.isValid, radiusMeters.isFinite, radiusMeters >= 0 else { return [] }
        let bounds = GeoMath.boundingRect(around: center, radiusMeters: radiusMeters)
        let filterClause = Self.filterClause(filter)
        let columns = self.columns
        let candidates = try await read { db in
            var result: [Camera] = []
            for part in bounds.normalizedParts {
                let (whereSQL, arguments) = Self.whereClause(part, filterClause)
                let rows = try Row.fetchCursor(
                    db,
                    sql: "SELECT \(columns) FROM \(Self.joinedTables) WHERE \(whereSQL)",
                    arguments: arguments
                )
                while let row = try rows.next() {
                    if let camera = Self.camera(from: row) { result.append(camera) }
                }
            }
            return result
        }
        let hits = candidates.compactMap { camera -> CameraDistance? in
            let distance = GeoMath.distance(center, camera.coordinate)
            return distance <= radiusMeters ? CameraDistance(camera: camera, distanceMeters: distance) : nil
        }
        .sorted { lhs, rhs in
            lhs.distanceMeters != rhs.distanceMeters
                ? lhs.distanceMeters < rhs.distanceMeters
                : lhs.camera.id.description < rhs.camera.id.description
        }
        return Array(hits.prefix(limit))
    }

    func camera(id: CameraID) async throws -> Camera? {
        let key = id.description
        let columns = self.columns
        return try await read { db in
            let row = try Row.fetchOne(
                db,
                sql: "SELECT \(columns) FROM camera AS c WHERE c.id = ? LIMIT 1",
                arguments: [key]
            )
            return row.flatMap(Self.camera(from:))
        }
    }

    // MARK: - Lesen mit Lease

    private func read<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        let acquired = lease.withLock { state -> Bool in
            guard !state.closeRequested else { return false }
            state.readers += 1
            return true
        }
        guard acquired else { throw PackError.noActivePack }
        defer { releaseReader() }
        do {
            return try await queue.read(body)
        } catch let error as DatabaseError {
            throw PackError.databaseInvalid("query \(error.resultCode.rawValue)")
        }
    }

    private func releaseReader() {
        let closeNow = lease.withLock { state -> Bool in
            state.readers -= 1
            guard state.closeRequested, state.readers == 0, !state.closed else { return false }
            state.closed = true
            return true
        }
        if closeNow { closeConnection() }
    }

    private func closeConnection() {
        do {
            try queue.close()
        } catch {
            // Bei Fehlern schließt GRDB die Verbindung spätestens beim Freigeben.
            Logger.pack.error("Pack-Datenbank ließ sich nicht sofort schließen")
        }
    }

    // MARK: - SQL-Bausteine

    /// Abgefragte Spalten in der Reihenfolge von `camera(from:)`. Schema 1 kennt `hint_policy` nicht;
    /// dort gilt der Vertragswert 0 (`allowed`), die alte Sperre steckt in `zone=traffic`.
    static func columns(packSchema: Int) -> String {
        let hintPolicy = packSchema >= 2 ? "c.hint_policy" : "0 AS hint_policy"
        return """
            c.id, c.latitude, c.longitude, c.status, c.camera_type, c.mount_type, c.zone, c.area, \
            c.direction_degrees, c.alpr, c.source_kind, c.source_ref, c.source_version, c.source_updated_at, \
            c.confirmation_count, c.last_confirmed_at, \(hintPolicy)
            """
    }

    /// R*Tree als äußere Schleife (CROSS JOIN legt die Reihenfolge fest), Kamera per `row_id`.
    private static let joinedTables = "camera_rtree AS r CROSS JOIN camera AS c ON c.row_id = r.row_id"

    private struct FilterClause: Sendable {
        var sql: String?
        var arguments: StatementArguments
    }

    private struct CellKey: Hashable, Sendable {
        var x: Int64
        var y: Int64
    }

    private struct CellSum: Sendable {
        var count = 0
        var latitude = 0.0
        var longitude = 0.0
    }

    private static func isQueryable(_ rect: GeoRect) -> Bool {
        [rect.minLatitude, rect.maxLatitude, rect.minLongitude, rect.maxLongitude].allSatisfy(\.isFinite)
            && rect.minLatitude <= rect.maxLatitude
    }

    /// Rechteck (nicht über den 180. Längengrad) plus Filter als WHERE-Klausel.
    private static func whereClause(_ rect: GeoRect, _ filter: FilterClause) -> (String, StatementArguments) {
        var sql = """
            r.min_lat <= ? AND r.max_lat >= ? AND r.min_lon <= ? AND r.max_lon >= ? \
            AND c.latitude >= ? AND c.latitude <= ? AND c.longitude >= ? AND c.longitude <= ?
            """
        var arguments: StatementArguments = [
            rect.maxLatitude, rect.minLatitude, rect.maxLongitude, rect.minLongitude,
            rect.minLatitude, rect.maxLatitude, rect.minLongitude, rect.maxLongitude,
        ]
        if let filterSQL = filter.sql {
            sql += " AND \(filterSQL)"
            arguments += filter.arguments
        }
        return (sql, arguments)
    }

    /// Bildet `CameraFilter.matches` exakt in SQL ab. Unbekannte Zahlenwerte (und NULL) zählen wie
    /// der jeweilige Fallback-Fall (`init(packValue:)`).
    private static func filterClause(_ filter: CameraFilter) -> FilterClause {
        var parts: [String] = []
        var arguments: StatementArguments = []

        func exclude<E: PackEnum>(_ column: String, _ excluded: Set<E>) {
            guard !excluded.isEmpty else { return }
            let expression = "IFNULL(\(column), -1)"
            if excluded.contains(E.fallback) {
                let allowed = E.allCases.filter { !excluded.contains($0) }.map(\.rawValue).sorted()
                guard !allowed.isEmpty else {
                    parts.append("0")
                    return
                }
                parts.append("\(expression) IN (\(placeholders(allowed.count)))")
                arguments += StatementArguments(allowed)
            } else {
                let values = excluded.map(\.rawValue).sorted()
                parts.append("\(expression) NOT IN (\(placeholders(values.count)))")
                arguments += StatementArguments(values)
            }
        }

        exclude("c.status", filter.excludedStatuses)
        exclude("c.camera_type", filter.excludedTypes)
        exclude("c.zone", filter.excludedZones)
        switch filter.alprMode {
        case .include:
            break
        case .only:
            parts.append("IFNULL(c.alpr, -1) = ?")
            arguments += [ALPRCapability.yes.rawValue]
        case .exclude:
            parts.append("IFNULL(c.alpr, -1) <> ?")
            arguments += [ALPRCapability.yes.rawValue]
        }
        return FilterClause(sql: parts.isEmpty ? nil : parts.joined(separator: " AND "), arguments: arguments)
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    // MARK: - Zeilen

    /// Defensive Umwandlung: Zeilen ohne gültige ID oder Koordinate werden übersprungen,
    /// unbekannte Enum-Zahlen werden über `init(packValue:)` zum Fallback.
    static func camera(from row: Row) -> Camera? {
        guard let idText = string(row[0]), let id = CameraID(string: idText),
              let latitude = double(row[1]), let longitude = double(row[2])
        else { return nil }
        let coordinate = Coordinate(latitude: latitude, longitude: longitude)
        guard coordinate.isValid else { return nil }

        func enumValue<E: PackEnum>(_ value: DatabaseValue, as type: E.Type) -> E {
            E(packValue: integer(value).map { Int(clamping: $0) } ?? -1)
        }
        let direction = double(row[8]).flatMap { $0.isFinite && $0 >= 0 && $0 < 360 ? $0 : nil }
        return Camera(
            id: id,
            coordinate: coordinate,
            status: enumValue(row[3], as: CameraStatus.self),
            type: enumValue(row[4], as: CameraType.self),
            mount: enumValue(row[5], as: MountType.self),
            zone: enumValue(row[6], as: SurveillanceZone.self),
            area: enumValue(row[7], as: SurveillanceArea.self),
            directionDegrees: direction,
            alpr: enumValue(row[9], as: ALPRCapability.self),
            source: CameraSource(
                kind: enumValue(row[10], as: SourceKind.self),
                reference: string(row[11]) ?? "",
                version: integer(row[12]).map { Int(clamping: $0) },
                updatedAt: integer(row[13]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ),
            confirmationCount: max(0, integer(row[14]).map { Int(clamping: $0) } ?? 0),
            lastConfirmedAt: integer(row[15]).map { Date(timeIntervalSince1970: TimeInterval($0)) },
            // NULL oder Nicht-Ganzzahl → -1 → `.suppressedOther`: im Zweifel kein Hinweis.
            hintPolicy: enumValue(row[16], as: HintPolicy.self)
        )
    }

    private static func integer(_ value: DatabaseValue) -> Int64? {
        if case .int64(let number) = value.storage { return number }
        return nil
    }

    private static func double(_ value: DatabaseValue) -> Double? {
        switch value.storage {
        case .double(let number): number
        case .int64(let number): Double(number)
        default: nil
        }
    }

    private static func string(_ value: DatabaseValue) -> String? {
        if case .string(let text) = value.storage { return text }
        return nil
    }
}

extension Logger {
    static let pack = Logger(subsystem: "LittleBrother", category: "Pack")
}
