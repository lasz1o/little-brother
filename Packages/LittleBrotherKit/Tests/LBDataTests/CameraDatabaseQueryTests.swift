import Foundation
import LBDomain
import Testing
@testable import LBData

/// Abfragen der SQLite/R*Tree-Datenbank gegen eine Brute-Force-Referenz aus
/// `GeoRect.contains`, `CameraFilter.matches` und `GeoMath.distance`.
@Suite("CameraDatabase: Abfragen")
final class CameraDatabaseQueryTests: Sendable {
    let directory = TemporaryDirectory()
    let rows: [TestCamera]
    let reference: [Camera]
    let database: CameraDatabase

    init() throws {
        var generator = SeededGenerator(seed: 42)
        var rows: [TestCamera] = []
        func add(_ latitude: ClosedRange<Double>, _ longitude: ClosedRange<Double>, count: Int) {
            for _ in 0..<count {
                var camera = TestCamera.synthetic(
                    rows.count + 1,
                    latitude: Double.random(in: latitude, using: &generator),
                    longitude: Double.random(in: longitude, using: &generator)
                )
                // Überwiegend bekannte Werte, gelegentlich unbekannte Zahlen aus „neueren“ Pipelines.
                camera.status = [0, 1, 1, 1, 2, 3, 4, 5, 6, 42].randomElement(using: &generator)!
                camera.cameraType = [0, 1, 2, 3, 17].randomElement(using: &generator)!
                camera.mountType = [0, 1, 2, 3, 4, 99, 77].randomElement(using: &generator)!
                camera.zone = [0, 1, 2, 3, 4, 5, 6, 99, 55].randomElement(using: &generator)!
                camera.area = [0, 1, 2, 3, 8].randomElement(using: &generator)!
                camera.alpr = [0, 0, 1, 2, 9].randomElement(using: &generator)!
                camera.sourceKind = [1, 1, 2, 5].randomElement(using: &generator)!
                camera.direction = Bool.random(using: &generator) ? Double.random(in: 0..<360, using: &generator) : nil
                camera.sourceVersion = Bool.random(using: &generator) ? Int.random(in: 1...20, using: &generator) : nil
                camera.confirmationCount = Int.random(in: 0...3, using: &generator)
                camera.lastConfirmedAt = Bool.random(using: &generator) ? 1_760_000_000 : nil
                camera.hintPolicy = [0, 0, 0, 1, 99, 7].randomElement(using: &generator)!
                rows.append(camera)
            }
        }
        add(52.3...52.7, 13.0...13.8, count: 1500)      // Berlin, dicht
        add(47.3...55.0, 5.9...15.0, count: 1200)       // Deutschland
        add(-34.2...(-33.6), -71.0...(-70.4), count: 150)  // negative Koordinaten
        add(-17.0...(-16.0), 179.6...180.0, count: 60)  // östlich des 180. Längengrads
        add(-17.0...(-16.0), -180.0...(-179.6), count: 60) // westlich davon
        self.rows = rows
        reference = rows.map(Self.expectedCamera)

        let meta = ["pack_schema": "2", "country_code": "DE", "generation": "1", "record_count": String(rows.count)]
        let url = directory.url.appending(path: "camera.sqlite")
        try TestPackBuilder.makeDatabase(cameras: rows, meta: meta).write(to: url)
        database = try CameraDatabase(url: url)
    }

    deinit {
        database.close()
    }

    static func expectedCamera(_ row: TestCamera) -> Camera {
        Camera(
            id: CameraID(string: row.id)!,
            coordinate: Coordinate(latitude: row.latitude, longitude: row.longitude),
            status: CameraStatus(packValue: row.status),
            type: CameraType(packValue: row.cameraType),
            mount: MountType(packValue: row.mountType),
            zone: SurveillanceZone(packValue: row.zone),
            area: SurveillanceArea(packValue: row.area),
            directionDegrees: row.direction,
            alpr: ALPRCapability(packValue: row.alpr),
            source: CameraSource(
                kind: SourceKind(packValue: row.sourceKind),
                reference: row.sourceRef,
                version: row.sourceVersion,
                updatedAt: row.sourceUpdatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ),
            confirmationCount: row.confirmationCount,
            lastConfirmedAt: row.lastConfirmedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            hintPolicy: HintPolicy(packValue: row.hintPolicy)
        )
    }

    private func referenceCameras(in rect: GeoRect, filter: CameraFilter) -> Set<Camera> {
        Set(reference.filter { rect.contains($0.coordinate) && filter.matches($0) })
    }

    static let rects: [GeoRect] = [
        GeoRect(minLatitude: 52.45, maxLatitude: 52.55, minLongitude: 13.30, maxLongitude: 13.45),
        germanyRect,
        GeoRect(minLatitude: 52.5, maxLatitude: 52.5005, minLongitude: 13.4, maxLongitude: 13.4008),
        GeoRect(minLatitude: 60, maxLatitude: 61, minLongitude: 20, maxLongitude: 21),
        GeoRect(minLatitude: -34, maxLatitude: -33.8, minLongitude: -70.9, maxLongitude: -70.5),
        GeoRect(minLatitude: -90, maxLatitude: 90, minLongitude: -180, maxLongitude: 180),
    ]

    static let filters: [CameraFilter] = [
        .default,
        unfiltered,
        CameraFilter(excludedTypes: [.dome, .unknown], excludedZones: [.traffic], alprMode: .exclude),
        CameraFilter(excludedZones: [.other], excludedStatuses: [.removed, .unknown, .stale], alprMode: .only),
        CameraFilter(excludedTypes: Set(CameraType.allCases), excludedStatuses: []),
    ]

    @Test("Rechteckabfragen entsprechen der Referenz (inkl. count und limit)")
    func rectangles() async throws {
        for rect in Self.rects {
            for filter in Self.filters {
                let expected = referenceCameras(in: rect, filter: filter)
                let actual = try await database.cameras(in: rect, filter: filter, limit: 100_000)
                #expect(actual.count == expected.count)
                #expect(Set(actual) == expected)
                #expect(try await database.count(in: rect, filter: filter) == expected.count)
            }
        }
        let limited = try await database.cameras(in: germanyRect, filter: unfiltered, limit: 10)
        #expect(limited.count == 10)
        #expect(Set(limited).isSubset(of: referenceCameras(in: germanyRect, filter: unfiltered)))
    }

    @Test("Rechteck über den 180. Längengrad")
    func antimeridian() async throws {
        let rect = GeoRect(minLatitude: -17, maxLatitude: -16, minLongitude: 179.8, maxLongitude: -179.8)
        #expect(rect.crossesAntimeridian)
        let expected = referenceCameras(in: rect, filter: unfiltered)
        #expect(expected.contains { $0.coordinate.longitude > 0 })
        #expect(expected.contains { $0.coordinate.longitude < 0 })
        let actual = try await database.cameras(in: rect, filter: unfiltered, limit: 1000)
        #expect(Set(actual) == expected)
        #expect(try await database.count(in: rect, filter: unfiltered) == expected.count)
        let limited = try await database.cameras(in: rect, filter: unfiltered, limit: 5)
        #expect(limited.count == 5)
    }

    @Test("Aggregation: stabile Zell-IDs, Anzahl, Schwerpunkt und Zellgrenzen")
    func aggregation() async throws {
        let cases: [(GeoRect, Double)] = [
            (germanyRect, 1.0 / 8),
            (germanyRect, 1),
            (Self.rects[0], 1.0 / 256),
            (GeoRect(minLatitude: -35, maxLatitude: -33, minLongitude: -72, maxLongitude: -70), 1.0 / 16),
            (GeoRect(minLatitude: -17, maxLatitude: -16, minLongitude: 179.5, maxLongitude: -179.5), 1.0 / 4),
        ]
        for (rect, cell) in cases {
            for filter in [CameraFilter.default, unfiltered] {
                var expected: [String: (count: Int, lat: Double, lon: Double, x: Double, y: Double)] = [:]
                for camera in reference where rect.contains(camera.coordinate) && filter.matches(camera) {
                    let y = (camera.coordinate.latitude / cell).rounded(.down)
                    let x = (camera.coordinate.longitude / cell).rounded(.down)
                    let key = "\(Int64(x)):\(Int64(y))"
                    var entry = expected[key] ?? (0, 0, 0, x, y)
                    entry.count += 1
                    entry.lat += camera.coordinate.latitude
                    entry.lon += camera.coordinate.longitude
                    expected[key] = entry
                }
                let actual = try await database.aggregates(in: rect, cellSizeDegrees: cell, filter: filter)
                #expect(actual.map(\.id) == expected.keys.sorted())
                #expect(actual.reduce(0) { $0 + $1.count } == referenceCameras(in: rect, filter: filter).count)
                for aggregate in actual {
                    let entry = try #require(expected[aggregate.id])
                    #expect(aggregate.count == entry.count)
                    #expect(abs(aggregate.coordinate.latitude - entry.lat / Double(entry.count)) < 1e-9)
                    #expect(abs(aggregate.coordinate.longitude - entry.lon / Double(entry.count)) < 1e-9)
                    #expect(aggregate.bounds.minLatitude == entry.y * cell)
                    #expect(aggregate.bounds.maxLatitude == (entry.y + 1) * cell)
                    #expect(aggregate.bounds.minLongitude == entry.x * cell)
                    #expect(aggregate.bounds.maxLongitude == (entry.x + 1) * cell)
                    #expect(aggregate.bounds.contains(aggregate.coordinate))
                }
            }
        }
        // Zell-IDs bleiben beim Verschieben des Ausschnitts stabil.
        let shifted = GeoRect(minLatitude: 47.2, maxLatitude: 55.3, minLongitude: 5.7, maxLongitude: 15.2)
        let a = try await database.aggregates(in: germanyRect, cellSizeDegrees: 1.0 / 8, filter: .default)
        let b = try await database.aggregates(in: shifted, cellSizeDegrees: 1.0 / 8, filter: .default)
        let inner = Dictionary(uniqueKeysWithValues: a.map { ($0.id, $0) })
        for aggregate in b where shifted.contains(aggregate.bounds.center) && germanyRect.contains(aggregate.bounds.center)
            && aggregate.bounds.minLatitude >= 47.2 && aggregate.bounds.maxLatitude <= 55.3
            && aggregate.bounds.minLongitude >= 5.7 && aggregate.bounds.maxLongitude <= 15.2
        {
            let same = try #require(inner[aggregate.id])
            #expect(same.count == aggregate.count)
            #expect(same.bounds == aggregate.bounds)
            #expect(abs(same.coordinate.latitude - aggregate.coordinate.latitude) < 1e-9)
            #expect(abs(same.coordinate.longitude - aggregate.coordinate.longitude) < 1e-9)
        }
    }

    @Test("Umkreis: exakte Distanz, aufsteigend sortiert, Radius inklusive, limit")
    func near() async throws {
        let centers = [
            Coordinate(latitude: 52.52, longitude: 13.405),
            Coordinate(latitude: 48.137, longitude: 11.576),
            Coordinate(latitude: -33.9, longitude: -70.7),
            Coordinate(latitude: -16.5, longitude: 179.99),
        ]
        for center in centers {
            for (radius, limit) in [(150.0, 50), (2_000.0, 25), (25_000.0, 100_000)] {
                for filter in Self.filters {
                    let expected = reference
                        .filter(filter.matches)
                        .map { CameraDistance(camera: $0, distanceMeters: GeoMath.distance(center, $0.coordinate)) }
                        .filter { $0.distanceMeters <= radius }
                        .sorted { ($0.distanceMeters, $0.camera.id.description) < ($1.distanceMeters, $1.camera.id.description) }
                    let actual = try await database.cameras(near: center, radiusMeters: radius, filter: filter, limit: limit)
                    #expect(actual == Array(expected.prefix(limit)))
                }
            }
        }

        // Radius genau auf der Distanz einer Kamera: eingeschlossen; minimal kleiner: ausgeschlossen.
        let center = Coordinate(latitude: 52.5, longitude: 13.4)
        let target = try #require(reference.filter(unfiltered.matches).min {
            abs(GeoMath.distance(center, $0.coordinate) - 300) < abs(GeoMath.distance(center, $1.coordinate) - 300)
        })
        let exact = GeoMath.distance(center, target.coordinate)
        let included = try await database.cameras(near: center, radiusMeters: exact, filter: unfiltered, limit: 10_000)
        #expect(included.last?.camera == target)
        let excluded = try await database.cameras(near: center, radiusMeters: exact.nextDown, filter: unfiltered, limit: 10_000)
        #expect(!excluded.contains { $0.camera == target })
    }

    @Test("Filterkombinationen entsprechen CameraFilter.matches")
    func filterCombinations() async throws {
        var generator = SeededGenerator(seed: 7)
        func subset<E: PackEnum>(_ type: E.Type) -> Set<E> {
            Set(E.allCases.filter { _ in Int.random(in: 0..<4, using: &generator) == 0 })
        }
        for _ in 0..<60 {
            let filter = CameraFilter(
                excludedTypes: subset(CameraType.self),
                excludedZones: subset(SurveillanceZone.self),
                excludedStatuses: subset(CameraStatus.self),
                alprMode: CameraFilter.ALPRMode.allCases.randomElement(using: &generator)!
            )
            let expected = referenceCameras(in: germanyRect, filter: filter)
            #expect(try await database.count(in: germanyRect, filter: filter) == expected.count)
            #expect(Set(try await database.cameras(in: germanyRect, filter: filter, limit: 100_000)) == expected)
        }
    }

    @Test("Unbekannte Enum-Zahlen → Fallback; Status 42 per Default-Filter ausgeblendet")
    func unknownEnumValues() async throws {
        var row = TestCamera.synthetic(1, latitude: 52.5, longitude: 13.4)
        row.status = 42
        row.cameraType = 17
        row.mountType = 77
        row.zone = 55
        row.area = 8
        row.alpr = 9
        row.sourceKind = 5
        row.hintPolicy = 7
        row.direction = 359.5
        var visible = TestCamera.synthetic(2, latitude: 52.5001, longitude: 13.4001)
        visible.zone = 3
        let url = directory.url.appending(path: "unknown.sqlite")
        try TestPackBuilder.makeDatabase(cameras: [row, visible], meta: [:]).write(to: url)
        let database = try CameraDatabase(url: url)
        defer { database.close() }

        let camera = try #require(try await database.camera(id: CameraID(string: row.id)!))
        #expect(camera.status == .unknown)
        #expect(camera.type == .unknown)
        #expect(camera.mount == .other)
        #expect(camera.zone == .other)
        #expect(camera.area == .unknown)
        #expect(camera.alpr == .unknown)
        #expect(camera.source.kind == .unknown)
        #expect(camera.hintPolicy == .suppressedOther)  // fail-safe: unbekannt sperrt Hinweise
        #expect(camera.directionDegrees == 359.5)

        let rect = GeoRect(minLatitude: 52, maxLatitude: 53, minLongitude: 13, maxLongitude: 14)
        let defaultIDs = try await database.cameras(in: rect, filter: .default, limit: 10).map(\.id.description)
        #expect(defaultIDs == [visible.id])
        #expect(try await database.count(in: rect, filter: unfiltered) == 2)
        let zoneOther = CameraFilter(excludedZones: [.other], excludedStatuses: [])
        #expect(try await database.cameras(in: rect, filter: zoneOther, limit: 10).map(\.id.description) == [visible.id])
        let alprOnly = CameraFilter(excludedStatuses: [], alprMode: .only)
        #expect(try await database.count(in: rect, filter: alprOnly) == 0)
        let alprExclude = CameraFilter(excludedStatuses: [], alprMode: .exclude)
        #expect(try await database.count(in: rect, filter: alprExclude) == 2)
    }

    @Test("Schema-1-Datei: hint_policy fehlt und gilt als allowed (pack-format-v1.md §8)")
    func schema1Database() async throws {
        var row = TestCamera.synthetic(1, latitude: 52.5, longitude: 13.4)
        row.zone = 3
        row.hintPolicy = 1  // wird bei Schema 1 nicht geschrieben
        let url = directory.url.appending(path: "schema1.sqlite")
        try TestPackBuilder.makeDatabase(cameras: [row], meta: [:], schema: 1).write(to: url)
        let legacy = try CameraDatabase(url: url, packSchema: 1)
        defer { legacy.close() }
        let camera = try #require(try await legacy.camera(id: CameraID(string: row.id)!))
        #expect(camera.hintPolicy == .allowed)
        #expect(camera.zone == .traffic)
        let center = Coordinate(latitude: 52.5, longitude: 13.4)
        #expect(try await legacy.cameras(near: center, radiusMeters: 10, filter: unfiltered, limit: 5).count == 1)

        // Dieselbe Datei als Schema 2 gelesen: Abfrage scheitert, statt still „allowed“ zu liefern.
        let mislabeled = try CameraDatabase(url: url, packSchema: 2)
        defer { mislabeled.close() }
        await #expect(throws: PackError.self) { try await mislabeled.camera(id: CameraID(string: row.id)!) }
    }

    @Test("Einzelabfrage per ID")
    func cameraByID() async throws {
        for row in rows.prefix(50) {
            #expect(try await database.camera(id: CameraID(string: row.id)!) == Self.expectedCamera(row))
        }
        #expect(try await database.camera(id: CameraID(rawValue: UUID())) == nil)
    }

    @Test("Ungültige Eingaben liefern leere Ergebnisse statt Fehler")
    func invalidInputs() async throws {
        let inverted = GeoRect(minLatitude: 53, maxLatitude: 52, minLongitude: 13, maxLongitude: 14)
        let nan = GeoRect(minLatitude: .nan, maxLatitude: 53, minLongitude: 13, maxLongitude: 14)
        #expect(try await database.cameras(in: inverted, filter: unfiltered, limit: 10).isEmpty)
        #expect(try await database.cameras(in: nan, filter: unfiltered, limit: 10).isEmpty)
        #expect(try await database.count(in: nan, filter: unfiltered) == 0)
        #expect(try await database.cameras(in: germanyRect, filter: unfiltered, limit: 0).isEmpty)
        #expect(try await database.aggregates(in: germanyRect, cellSizeDegrees: 0, filter: unfiltered).isEmpty)
        #expect(try await database.aggregates(in: germanyRect, cellSizeDegrees: .infinity, filter: unfiltered).isEmpty)
        let center = Coordinate(latitude: 52.5, longitude: 13.4)
        #expect(try await database.cameras(near: center, radiusMeters: -1, filter: unfiltered, limit: 10).isEmpty)
        #expect(try await database.cameras(near: center, radiusMeters: .nan, filter: unfiltered, limit: 10).isEmpty)
        #expect(try await database.cameras(near: Coordinate(latitude: 91, longitude: 0), radiusMeters: 10, filter: unfiltered, limit: 10).isEmpty)
    }

    @Test("Geschlossene Datenbank → noActivePack statt Absturz")
    func closedDatabase() async throws {
        let url = directory.url.appending(path: "closed.sqlite")
        try TestPackBuilder.makeDatabase(cameras: PackSpec.defaultCameras, meta: [:]).write(to: url)
        let database = try CameraDatabase(url: url)
        #expect(try await database.count(in: germanyRect, filter: unfiltered) == 4)
        database.close()
        await #expect(throws: PackError.noActivePack) { try await database.count(in: germanyRect, filter: unfiltered) }
    }
}
