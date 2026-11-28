import CryptoKit
import Foundation
import GRDB
import LBDomain
import Synchronization
@testable import LBData

/// Zugriff auf `contracts/` relativ zu dieser Datei (Repo-Root/contracts).
enum Contracts {
    static let root: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()  // Support
        .deletingLastPathComponent()  // LBDataTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // LittleBrotherKit
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // Repo-Root
        .appending(path: "contracts", directoryHint: .isDirectory)

    static func url(_ relativePath: String) -> URL {
        root.appending(path: relativePath, directoryHint: .notDirectory)
    }

    static func data(_ relativePath: String) throws -> Data {
        try Data(contentsOf: url(relativePath))
    }

    /// SQL eines Pack-Schemas aus `contracts/`; ohne Angabe das aktuelle.
    static func schemaSQL(_ version: Int = PackManifest.supportedPackSchema) throws -> String {
        try String(contentsOf: url("pack-schema-v\(version).sql"), encoding: .utf8)
    }

    static let testKeys: TestKeys = {
        do {
            return try JSONDecoder().decode(TestKeys.self, from: data("fixtures/test-keys.json"))
        } catch {
            fatalError("contracts/fixtures/test-keys.json nicht lesbar: \(error)")
        }
    }()
}

struct TestKeys: Decodable {
    static let trustedKeyID = "lb-test-vector-1"
    static let unknownKeyID = "lb-test-vector-unknown"

    let trusted: [String: String]
    let untrusted: [String: String]
    let privateSeeds: [String: String]
    let uuid5Examples: [String: String]

    enum CodingKeys: String, CodingKey {
        case trusted, untrusted
        case privateSeeds = "private_seeds_for_tests_only"
        case uuid5Examples = "uuid5_examples"
    }

    func trustStore(revoking revoked: Set<String> = []) -> TrustStore {
        TrustStore(trustedKeys: trusted.mapValues { Data(base64Encoded: $0)! }, revokedKeyIDs: revoked)
    }

    func signingKey(_ keyID: String = TestKeys.trustedKeyID) -> Curve25519.Signing.PrivateKey {
        try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: privateSeeds[keyID]!)!)
    }

    func cameraID(node: Int) -> CameraID {
        CameraID(string: uuid5Examples["osm:node:\(node)"]!)!
    }
}

/// Temporäres Verzeichnis, das beim Freigeben gelöscht wird.
final class TemporaryDirectory: Sendable {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appending(path: "LBDataTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func subdirectory(_ name: String) -> URL {
        let sub = url.appending(path: name, directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        return sub
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

final class TestClock: WallClock, Sendable {
    private let current: Mutex<Date>

    init(_ start: Date = Date(timeIntervalSince1970: 1_760_700_000)) {
        current = Mutex(start)
    }

    var now: Date { current.withLock { $0 } }

    func advance(by interval: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}

/// Deterministischer Zufallsgenerator (SplitMix64) für reproduzierbare Testdaten.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Test-Pack-Builder

/// Kamera-Zeile im Pack; Zahlenwerte roh wie in contracts/enums.json.
struct TestCamera: Sendable {
    var id: String
    var latitude: Double
    var longitude: Double
    var status = 1
    var cameraType = 0
    var mountType = 0
    var zone = 0
    var area = 1
    var direction: Double?
    var alpr = 0
    var sourceKind = 1
    var sourceRef = "node/1"
    var sourceVersion: Int? = 1
    var sourceUpdatedAt: Int64? = 1_760_000_000
    var confirmationCount = 0
    var lastConfirmedAt: Int64?
    /// Nur ab Schema 2 geschrieben.
    var hintPolicy = 0

    static func synthetic(_ index: Int, latitude: Double, longitude: Double) -> TestCamera {
        TestCamera(
            id: String(format: "00000000-0000-4000-8000-%012d", index),
            latitude: latitude,
            longitude: longitude,
            sourceRef: "node/\(index)"
        )
    }
}

struct PackSpec {
    var generation: Int64 = 2000
    var country = "DE"
    var cameras: [TestCamera] = PackSpec.defaultCameras
    var manifestVersion = 1
    var packSchema = PackManifest.supportedPackSchema
    /// Schema der SQLite-Datei, falls abweichend vom deklarierten `packSchema` (Fehlerfälle).
    var databaseSchema: Int?
    var format = "sqlite3+deflate-raw"
    var path: String?
    var keyID = TestKeys.trustedKeyID
    var sha256Override: String?
    var compressedSizeOverride: Int64?
    var uncompressedSizeOverride: Int64?
    var recordCountOverride: Int?
    /// `nil` als Wert entfernt den Schlüssel aus `pack_meta`.
    var metaOverrides: [String: String?] = [:]
    /// Ersetzt die SQLite-Bytes vor dem Komprimieren (z. B. Müll mit gültiger Signatur).
    var databaseBytes: Data?

    static let defaultCameras: [TestCamera] = [
        .synthetic(1, latitude: 52.5200, longitude: 13.4050),
        .synthetic(2, latitude: 52.5210, longitude: 13.4060),
        .synthetic(3, latitude: 48.1372, longitude: 11.5761),
        .synthetic(4, latitude: 50.9375, longitude: 6.9603),
    ]
}

struct BuiltPack {
    let envelope: Data
    let packData: Data
    let path: String
    let databaseBytes: Data
}

enum TestPackBuilder {
    static func build(_ spec: PackSpec) throws -> BuiltPack {
        let path = spec.path ?? "\(spec.country)-\(spec.generation).lbpack"
        var meta: [String: String] = [
            "pack_schema": String(spec.packSchema),
            "country_code": spec.country,
            "generation": String(spec.generation),
            "created_at": "2026-10-17T11:00:00Z",
            "source_snapshot_at": "2026-10-16T20:21:02Z",
            "record_count": String(spec.cameras.count),
            "license": "ODbL-1.0",
            "attribution": "© OpenStreetMap-Mitwirkende",
        ]
        for (key, value) in spec.metaOverrides {
            meta[key] = value
        }
        let database = try spec.databaseBytes
            ?? makeDatabase(cameras: spec.cameras, meta: meta, schema: spec.databaseSchema ?? spec.packSchema)
        let packed = try deflate(database)
        let sha = SHA256.hash(data: packed).map { String(format: "%02x", $0) }.joined()

        let payload: [String: Any] = [
            "manifest_version": spec.manifestVersion,
            "country": spec.country,
            "generation": spec.generation,
            "created_at": "2026-10-17T11:00:00Z",
            "source": [
                "name": "OpenStreetMap",
                "snapshot_at": "2026-10-16T20:21:02Z",
                "license": "ODbL-1.0",
                "attribution": "© OpenStreetMap-Mitwirkende",
                "snapshot_url": NSNull(),
            ] as [String: Any],
            "pack": [
                "path": path,
                "format": spec.format,
                "pack_schema": spec.packSchema,
                "sha256": spec.sha256Override ?? sha,
                "compressed_size": spec.compressedSizeOverride ?? Int64(packed.count),
                "uncompressed_size": spec.uncompressedSizeOverride ?? Int64(database.count),
                "record_count": spec.recordCountOverride ?? spec.cameras.count,
                "future_field": "wird ignoriert",
            ] as [String: Any],
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let envelope = try makeEnvelope(payload: payloadData, keyID: spec.keyID)
        return BuiltPack(envelope: envelope, packData: packed, path: path, databaseBytes: database)
    }

    static func makeEnvelope(
        payload: Data,
        purpose: String = "pack-manifest",
        signedPurpose: String? = nil,
        keyID: String = TestKeys.trustedKeyID,
        signingKeyID: String? = nil
    ) throws -> Data {
        let key = Contracts.testKeys.signingKey(signingKeyID ?? keyID)
        let signature = try key.signature(for: SignedEnvelope.message(purpose: signedPurpose ?? purpose, payload: payload))
        let envelope: [String: Any] = [
            "format": "lb-signed-envelope",
            "version": 1,
            "purpose": purpose,
            "key_id": keyID,
            "payload": payload.base64EncodedString(),
            "signature": signature.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    }

    /// SQLite nach contracts/pack-schema-v{schema}.sql, `journal_mode=DELETE`, nach dem Befüllen `VACUUM`.
    /// Schema 1 hat keine Spalte `hint_policy`; `TestCamera.hintPolicy` wird dann nicht geschrieben.
    static func makeDatabase(
        cameras: [TestCamera],
        meta: [String: String],
        schema: Int = PackManifest.supportedPackSchema
    ) throws -> Data {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LBDataPackBuilder-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "pack.sqlite")

        let schemaSQL = try Contracts.schemaSQL(schema)
        let hasHintPolicy = schema >= 2
        do {
            let queue = try DatabaseQueue(path: url.path(percentEncoded: false))
            try queue.writeWithoutTransaction { db in
                try db.execute(sql: schemaSQL)
            }
            try queue.write { db in
                for (offset, camera) in cameras.enumerated() {
                    let rowID = offset + 1
                    var arguments: StatementArguments = [
                        rowID, camera.id, camera.latitude, camera.longitude, camera.status, camera.cameraType,
                        camera.mountType, camera.zone, camera.area, camera.direction, camera.alpr, camera.sourceKind,
                        camera.sourceRef, camera.sourceVersion, camera.sourceUpdatedAt, camera.confirmationCount,
                        camera.lastConfirmedAt,
                    ]
                    if hasHintPolicy { arguments += [camera.hintPolicy] }
                    try db.execute(
                        sql: """
                            INSERT INTO camera (row_id, id, latitude, longitude, status, camera_type, mount_type, zone,
                                area, direction_degrees, alpr, source_kind, source_ref, source_version, source_updated_at,
                                confirmation_count, last_confirmed_at\(hasHintPolicy ? ", hint_policy" : ""))
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?\(hasHintPolicy ? ", ?" : ""))
                            """,
                        arguments: arguments
                    )
                    try db.execute(
                        sql: "INSERT INTO camera_rtree VALUES (?, ?, ?, ?, ?)",
                        arguments: [rowID, camera.latitude, camera.latitude, camera.longitude, camera.longitude]
                    )
                }
                for (key, value) in meta {
                    try db.execute(sql: "INSERT INTO pack_meta (key, value) VALUES (?, ?)", arguments: [key, value])
                }
            }
            try queue.writeWithoutTransaction { db in
                try db.execute(sql: "VACUUM")
            }
            try queue.close()
        }
        return try Data(contentsOf: url)
    }

    /// raw DEFLATE (RFC 1951) über das Compression-Framework.
    static func deflate(_ data: Data) throws -> Data {
        try (data as NSData).compressed(using: .zlib) as Data
    }
}

// MARK: - Netz-Attrappe

final class MockDownloader: PackDownloading, Sendable {
    struct ManifestRequest: Sendable {
        let url: URL
        let etag: String?
    }

    private struct State {
        var manifest: Data?
        var etag: String?
        var packs: [String: Data] = [:]
        var manifestRequests: [ManifestRequest] = []
        var downloadURLs: [URL] = []
        var downloadDelay: Duration?
        var downloadError: (any Error & Sendable)?
    }

    private let state = Mutex(State())

    /// Veröffentlicht Manifest und Pack-Datei wie ein statischer Host.
    func publish(_ pack: BuiltPack, etag: String? = nil) {
        state.withLock { state in
            state.manifest = pack.envelope
            state.etag = etag
            state.packs[pack.path] = pack.packData
        }
    }

    func publishManifest(_ envelope: Data, etag: String? = nil) {
        state.withLock { state in
            state.manifest = envelope
            state.etag = etag
        }
    }

    func setDownloadDelay(_ delay: Duration?) {
        state.withLock { $0.downloadDelay = delay }
    }

    /// Lässt Downloads mit `error` scheitern (z. B. Schreibfehler bei vollem Speicher).
    func setDownloadError(_ error: (any Error & Sendable)?) {
        state.withLock { $0.downloadError = error }
    }

    var manifestRequests: [ManifestRequest] { state.withLock { $0.manifestRequests } }
    var downloadURLs: [URL] { state.withLock { $0.downloadURLs } }

    func fetchManifest(from url: URL, etag: String?, maxBytes: Int) async throws -> ManifestFetchResult {
        let (manifest, currentETag) = state.withLock { state in
            state.manifestRequests.append(ManifestRequest(url: url, etag: etag))
            return (state.manifest, state.etag)
        }
        guard let manifest else { throw PackError.network("HTTP 404") }
        if let etag, etag == currentETag { return .notModified }
        guard manifest.count <= maxBytes else { throw PackError.limitExceeded("download") }
        return .fetched(data: manifest, etag: currentETag)
    }

    func download(from url: URL, maxBytes: Int64, to destination: URL) async throws {
        let (data, delay, error) = state.withLock { state in
            state.downloadURLs.append(url)
            return (state.packs[url.lastPathComponent], state.downloadDelay, state.downloadError)
        }
        if let delay { try await Task.sleep(for: delay) }
        if let error { throw error }
        guard let data else { throw PackError.network("HTTP 404") }
        guard Int64(data.count) <= maxBytes else { throw PackError.limitExceeded("download") }
        try data.write(to: destination)
    }
}

// MARK: - Aufbau eines PackManagers

/// Arbeitsumgebung mit Seed-Verzeichnis, Speicherort, Uhr und Netz-Attrappe.
final class PackHarness: Sendable {
    static let baseURL = URL(string: "https://packs.example.test/base")!

    let directory = TemporaryDirectory()
    let clock = TestClock()
    let downloader = MockDownloader()
    var storageURL: URL { directory.url.appending(path: "Packs", directoryHint: .isDirectory) }
    var seedURL: URL { directory.url.appending(path: "Seed", directoryHint: .isDirectory) }

    /// Legt `seed-<country>.manifest.json` und die Pack-Datei ins Seed-Verzeichnis (ersetzt vorhandene).
    func installSeed(_ pack: BuiltPack, country: String = "DE") throws {
        try? FileManager.default.removeItem(at: seedURL)
        try FileManager.default.createDirectory(at: seedURL, withIntermediateDirectories: true)
        try pack.envelope.write(to: seedURL.appending(path: "seed-\(country).manifest.json"))
        try pack.packData.write(to: seedURL.appending(path: pack.path))
    }

    /// Die Python-signierte Vertragsfixture (Generation 1000) als Seed.
    func installFixtureSeed() throws {
        try? FileManager.default.removeItem(at: seedURL)
        try FileManager.default.createDirectory(at: seedURL, withIntermediateDirectories: true)
        try Contracts.data("fixtures/pack/manifest.json").write(to: seedURL.appending(path: "seed-DE.manifest.json"))
        try Contracts.data("fixtures/pack/DE-1000.lbpack").write(to: seedURL.appending(path: "DE-1000.lbpack"))
    }

    func makeManager(
        remote: URL? = PackHarness.baseURL,
        limits: PackLimits = PackLimits(),
        trustStore: TrustStore = Contracts.testKeys.trustStore(),
        checkInterval: TimeInterval = 24 * 60 * 60,
        availableCapacity: @escaping @Sendable (URL) -> Int64? = { _ in nil }
    ) -> PackManager {
        let configuration = PackConfiguration(
            countryCode: "DE",
            storageDirectory: storageURL,
            seedDirectory: seedURL,
            remoteBaseURL: remote,
            trustStore: trustStore,
            limits: limits,
            automaticCheckInterval: checkInterval
        )
        return PackManager(
            configuration: configuration,
            downloader: downloader,
            clock: clock,
            availableCapacity: availableCapacity
        )
    }

    func state() throws -> PackState {
        try JSONDecoder().decode(PackState.self, from: Data(contentsOf: storageURL.appending(path: "state.json")))
    }

    func installedGenerations() -> [Int64] {
        PackStorage(root: storageURL).installedGenerations()
    }

    /// Ersetzt `state.json` durch ein nicht leeres Verzeichnis: Jeder Schreibversuch scheitert.
    func blockStateFile() throws {
        let url = storageURL.appending(path: "state.json", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url.appending(path: "blocker"))
    }

    func unblockStateFile() throws {
        try FileManager.default.removeItem(at: storageURL.appending(path: "state.json"))
    }

    func stagingContents() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: storageURL.appending(path: "staging").path(percentEncoded: false))) ?? []
    }
}

/// Rechteck über ganz Deutschland (und etwas mehr).
let germanyRect = GeoRect(minLatitude: 47, maxLatitude: 55.5, minLongitude: 5.5, maxLongitude: 15.5)

/// Filter ohne Ausschlüsse.
let unfiltered = CameraFilter(excludedTypes: [], excludedZones: [], excludedStatuses: [], alprMode: .include)

/// Erwarteten Fehler prüfen, ohne `Equatable` auf beliebigen Fehlern vorauszusetzen.
func packError(_ body: () async throws -> some Any) async -> PackError? {
    do {
        _ = try await body()
        return nil
    } catch let error as PackError {
        return error
    } catch {
        return nil
    }
}
