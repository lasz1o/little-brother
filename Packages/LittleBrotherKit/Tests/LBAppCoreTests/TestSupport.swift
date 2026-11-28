import Foundation
import LBData
import LBDomain
import Synchronization
@testable import LBAppCore

// MARK: Kameras

func cameraID(_ index: Int) -> CameraID {
    CameraID(rawValue: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index))!)
}

func makeCamera(
    _ index: Int,
    at coordinate: Coordinate,
    type: CameraType = .fixed,
    alpr: ALPRCapability = .unknown,
    status: CameraStatus = .imported
) -> Camera {
    Camera(
        id: cameraID(index),
        coordinate: coordinate,
        status: status,
        type: type,
        alpr: alpr,
        source: CameraSource(kind: .openStreetMap, reference: "node/\(index)")
    )
}

/// Quadratisches Raster aus `count` Kameras um `center`.
func cameraGrid(count: Int, around center: Coordinate, spacing: Double = 0.0005, firstIndex: Int = 1) -> [Camera] {
    let side = Int(Double(count).squareRoot().rounded(.up))
    return (0..<count).map { offset in
        let row = offset / side
        let column = offset % side
        return makeCamera(
            firstIndex + offset,
            at: Coordinate(
                latitude: center.latitude + Double(row - side / 2) * spacing,
                longitude: center.longitude + Double(column - side / 2) * spacing
            )
        )
    }
}

let berlin = Coordinate(latitude: 52.5200, longitude: 13.4050)

// MARK: Einstellungen

/// Eigene UserDefaults-Domäne je Test; wird beim Freigeben entfernt.
final class TestDefaults {
    let suiteName = "lb.tests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let preferences: PreferencesStore

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = PreferencesStore(defaults: defaults)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

// MARK: Entprellung und Uhr

/// Ohne Verzögerung; prüft nur auf Abbruch.
struct ImmediateDebouncer: Debouncing {
    func wait() async throws {
        try Task.checkCancellation()
    }
}

final class ModelTestClock: WallClock {
    private let current: Mutex<Date>

    init(_ date: Date = Date(timeIntervalSince1970: 1_760_700_000)) {
        current = Mutex(date)
    }

    var now: Date { current.withLock { $0 } }

    func advance(by interval: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}

// MARK: Kamera-Stores

/// Bestand zur Laufzeit änderbar (simuliert Packwechsel); protokolliert Zählabfragen.
final class MutableCameraStore: CameraQuerying {
    private struct State {
        var cameras: [Camera]
        var countRects: [GeoRect] = []
        var failing = false
    }

    private let state: Mutex<State>

    init(cameras: [Camera]) {
        state = Mutex(State(cameras: cameras))
    }

    var countRects: [GeoRect] { state.withLock { $0.countRects } }

    func replace(with cameras: [Camera]) {
        state.withLock { $0.cameras = cameras }
    }

    func setFailing(_ failing: Bool) {
        state.withLock { $0.failing = failing }
    }

    private func base() throws -> InMemoryCameraStore {
        let snapshot = state.withLock { $0 }
        if snapshot.failing { throw PackError.databaseInvalid("test") }
        return InMemoryCameraStore(cameras: snapshot.cameras)
    }

    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        try await base().cameras(in: rect, filter: filter, limit: limit)
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        state.withLock { $0.countRects.append(rect) }
        return try await base().count(in: rect, filter: filter)
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        try await base().aggregates(in: rect, cellSizeDegrees: cellSizeDegrees, filter: filter)
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        try await base().cameras(near: center, radiusMeters: radiusMeters, filter: filter, limit: limit)
    }

    func camera(id: CameraID) async throws -> Camera? {
        try await base().camera(id: id)
    }
}

/// Hält jede Zählabfrage an, bis der Test sie freigibt – so lässt sich die Reihenfolge
/// konkurrierender Kartenabfragen deterministisch steuern.
actor GatedModelCameraStore: CameraQuerying {
    private let base: InMemoryCameraStore
    private(set) var countRects: [GeoRect] = []
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<Int> = []
    private var callWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(cameras: [Camera]) {
        base = InMemoryCameraStore(cameras: cameras)
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        let index = countRects.count
        countRects.append(rect)
        let ready = callWaiters.filter { $0.count <= countRects.count }
        callWaiters.removeAll { $0.count <= countRects.count }
        ready.forEach { $0.continuation.resume() }
        if !released.contains(index) {
            await withCheckedContinuation { gates[index] = $0 }
        }
        return try await base.count(in: rect, filter: filter)
    }

    func release(_ index: Int) {
        released.insert(index)
        gates.removeValue(forKey: index)?.resume()
    }

    func waitForCalls(_ count: Int) async {
        guard countRects.count < count else { return }
        await withCheckedContinuation { callWaiters.append((count, $0)) }
    }

    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        try await base.cameras(in: rect, filter: filter, limit: limit)
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        try await base.aggregates(in: rect, cellSizeDegrees: cellSizeDegrees, filter: filter)
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        try await base.cameras(near: center, radiusMeters: radiusMeters, filter: filter, limit: limit)
    }

    func camera(id: CameraID) async throws -> Camera? {
        try await base.camera(id: id)
    }
}

// MARK: Standort

/// Simuliert die Systemabfrage: `notDetermined` wird beim Anfragen zu erteilt oder verweigert.
@MainActor
final class PromptingLocationProvider: LocationAccessProviding {
    var access: LocationAccess
    let grantsAccess: Bool
    let fix: LocationFix?
    private(set) var requestCount = 0

    init(authorization: LocationAuthorization = .notDetermined, grantsAccess: Bool, fix: LocationFix?) {
        access = LocationAccess(authorization: authorization, isFullAccuracy: true)
        self.grantsAccess = grantsAccess
        self.fix = fix
    }

    func requestWhenInUse() async -> LocationAccess {
        requestCount += 1
        if access.authorization == .notDetermined {
            access.authorization = grantsAccess ? .whenInUse : .denied
        }
        return access
    }

    func currentFix(timeout: Duration) async -> LocationFix? {
        access.authorization.allowsForegroundUse ? fix : nil
    }
}

func fix(at coordinate: Coordinate, accuracy: Double = 10) -> LocationFix {
    LocationFix(coordinate: coordinate, horizontalAccuracy: accuracy, timestamp: Date())
}

// MARK: Pack

actor FakePackProvider: PackProviding {
    private var bootstrapResults: [Result<PackInfo, PackError>]
    private var updateResults: [Result<PackUpdateResult, PackError>]
    private let reinstallResult: Result<PackInfo, PackError>
    private(set) var bootstrapCalls = 0
    private(set) var updateCalls: [Bool] = []
    private(set) var reinstallCalls = 0
    private let remoteConfigured: Bool

    init(
        bootstrap: [Result<PackInfo, PackError>],
        updates: [Result<PackUpdateResult, PackError>] = [],
        reinstall: Result<PackInfo, PackError> = .failure(.seedMissing),
        remoteConfigured: Bool = true
    ) {
        self.remoteConfigured = remoteConfigured
        bootstrapResults = bootstrap
        updateResults = updates
        reinstallResult = reinstall
    }

    func bootstrap() async throws -> PackInfo {
        bootstrapCalls += 1
        return try (bootstrapResults.isEmpty ? .failure(.noActivePack) : bootstrapResults.removeFirst()).get()
    }

    func checkForUpdate(force: Bool) async throws -> PackUpdateResult {
        updateCalls.append(force)
        return try (updateResults.isEmpty ? .success(.skipped) : updateResults.removeFirst()).get()
    }

    func reinstallSeed() async throws -> PackInfo {
        reinstallCalls += 1
        return try reinstallResult.get()
    }

    func storageSizeBytes() async -> Int64 { 4_096 }

    func lastSuccessfulCheck() async -> Date? { nil }

    func isRemoteUpdateConfigured() async -> Bool { remoteConfigured }
}

func packInfo(generation: Int64, snapshot: Date = Date(timeIntervalSince1970: 1_760_690_000)) -> PackInfo {
    PackInfo(
        countryCode: "DE",
        generation: generation,
        packSchemaVersion: 1,
        createdAt: snapshot,
        sourceSnapshotAt: snapshot,
        recordCount: 42,
        license: "ODbL-1.0",
        attribution: "© OpenStreetMap-Mitwirkende",
        sizeBytes: 1_024,
        origin: .bundled
    )
}

// MARK: Ortssuche

@MainActor
final class RecordingPlaceSearch: PlaceSearching {
    private(set) var queries: [String] = []
    var failing = false
    let place = ManualPlace(name: "Alexanderplatz", coordinate: Coordinate(latitude: 52.5219, longitude: 13.4132))

    func suggestions(for query: String) async throws -> [PlaceSuggestion] {
        queries.append(query)
        if failing { throw URLError(.notConnectedToInternet) }
        return query.localizedStandardContains("alex")
            ? [PlaceSuggestion(id: "alex", title: place.name, subtitle: "Berlin")]
            : []
    }

    func resolve(_ suggestion: PlaceSuggestion) async throws -> ManualPlace? {
        if failing { throw URLError(.notConnectedToInternet) }
        return suggestion.id == "alex" ? place : nil
    }
}
