import Foundation
import LBDomain
import Synchronization
import Testing
@testable import LBAppCore

// Testdoubles für Engine- und Controller-Tests (keine Core-Location-Abhängigkeit).

enum WarningFixtures {
    static let origin = Coordinate(latitude: 52.5200, longitude: 13.4050)
    static let start = Date(timeIntervalSince1970: 1_792_000_000)

    static func id(_ number: Int) -> CameraID {
        CameraID(rawValue: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!)
    }

    static func camera(
        _ number: Int,
        at coordinate: Coordinate,
        zone: SurveillanceZone = .town,
        alpr: ALPRCapability = .no,
        status: CameraStatus = .verified,
        hintPolicy: HintPolicy = .allowed
    ) -> Camera {
        Camera(
            id: id(number),
            coordinate: coordinate,
            status: status,
            type: .dome,
            zone: zone,
            area: .public,
            alpr: alpr,
            source: CameraSource(kind: .openStreetMap, reference: "node/\(number)"),
            hintPolicy: hintPolicy
        )
    }

    static func offset(_ origin: Coordinate, north: Double = 0, east: Double = 0) -> Coordinate {
        Coordinate(
            latitude: origin.latitude + north / GeoMath.metersPerDegreeLatitude,
            longitude: origin.longitude
                + east / (GeoMath.metersPerDegreeLatitude * cos(origin.latitude * .pi / 180))
        )
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    static func defaults() -> UserDefaults {
        let name = "lb.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

final class TestClock: WallClock {
    private let value: Mutex<Date>

    init(_ date: Date = WarningFixtures.start) {
        value = Mutex(date)
    }

    var now: Date { value.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

enum FakeError: Error {
    case rejected
    case noData
}

/// Benachrichtigungen mit steuerbarer Autorisierung, Fehlschlägen und Blockade.
actor FakeNotifier: WarningNotifying {
    var authorizationValue: NotificationAuthorization
    var grantOnRequest: Bool
    private(set) var requestCount = 0
    private(set) var attempts = 0
    private(set) var alerts: [WarningAlert] = []
    private(set) var areaHints: [Int] = []
    private(set) var testHints = 0
    private(set) var removeAllCount = 0
    private var failuresRemaining = 0
    private var isHolding = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(authorization: NotificationAuthorization = .authorized, grantOnRequest: Bool = true) {
        authorizationValue = authorization
        self.grantOnRequest = grantOnRequest
    }

    func setAuthorization(_ value: NotificationAuthorization) { authorizationValue = value }
    func failNext(_ count: Int) { failuresRemaining = count }
    func hold() { isHolding = true }

    func release() {
        isHolding = false
        let continuations = waiting
        waiting.removeAll()
        for continuation in continuations { continuation.resume() }
    }

    func authorization() -> NotificationAuthorization { authorizationValue }

    func requestAuthorization() -> NotificationAuthorization {
        requestCount += 1
        if authorizationValue == .notDetermined {
            authorizationValue = grantOnRequest ? .authorized : .denied
        }
        return authorizationValue
    }

    func deliver(alert: WarningAlert, settings: WarningSettings) async throws {
        try await attempt()
        alerts.append(alert)
    }

    func deliverAreaHint(cameraCount: Int, settings: WarningSettings) async throws {
        try await attempt()
        areaHints.append(cameraCount)
    }

    func deliverTestHint(settings: WarningSettings) async throws {
        try await attempt()
        testHints += 1
    }

    func removeAll() {
        removeAllCount += 1
    }

    private func attempt() async throws {
        attempts += 1
        if isHolding {
            await withCheckedContinuation { waiting.append($0) }
        }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw FakeError.rejected
        }
    }
}

/// Kameradaten, die immer fehlschlagen (kein aktiver Pack).
struct FailingCameraStore: CameraQuerying {
    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] { throw FakeError.noData }
    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int { throw FakeError.noData }
    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        throw FakeError.noData
    }
    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        throw FakeError.noData
    }
    func camera(id: CameraID) async throws -> Camera? { throw FakeError.noData }
}

/// Kameradaten, die erst nach `open()` lesbar sind (wie `PackManager.cameras` vor `bootstrap()`).
final class GatedCameraStore: CameraQuerying {
    private let store: InMemoryCameraStore
    private let state = Mutex((isOpen: false, openCount: 0, failedQueries: 0))

    init(cameras: [Camera]) {
        store = InMemoryCameraStore(cameras: cameras)
    }

    var openCount: Int { state.withLock { $0.openCount } }
    var failedQueries: Int { state.withLock { $0.failedQueries } }

    func open() -> Bool {
        state.withLock { $0.isOpen = true; $0.openCount += 1 }
        return true
    }

    private func requireOpen() throws {
        let isOpen = state.withLock { state in
            if !state.isOpen { state.failedQueries += 1 }
            return state.isOpen
        }
        guard isOpen else { throw FakeError.noData }
    }

    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        try requireOpen()
        return try await store.cameras(in: rect, filter: filter, limit: limit)
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        try requireOpen()
        return try await store.count(in: rect, filter: filter)
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        try requireOpen()
        return try await store.aggregates(in: rect, cellSizeDegrees: cellSizeDegrees, filter: filter)
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        try requireOpen()
        return try await store.cameras(near: center, radiusMeters: radiusMeters, filter: filter, limit: limit)
    }

    func camera(id: CameraID) async throws -> Camera? {
        try requireOpen()
        return try await store.camera(id: id)
    }
}

/// Standort mit manuell eingespeisten Live-Updates.
@MainActor
final class FakeLocation: WarningLocationProviding, LiveLocationProviding, LocationSessionHolding {
    var access: LocationAccess
    var whenInUseResult = LocationAccess(authorization: .whenInUse, isFullAccuracy: true)
    var alwaysResult = LocationAccess(authorization: .always, isFullAccuracy: true)
    /// Ort für `currentFix`; der Zeitstempel kommt von der Testuhr.
    var position: Coordinate?
    var accuracy: Double = 10
    let clock: TestClock

    private(set) var whenInUseRequests = 0
    private(set) var alwaysRequests = 0
    private(set) var currentFixRequests = 0
    private(set) var held: Set<LocationSessionKind> = []
    private(set) var beginCalls: [LocationSessionKind] = []
    private(set) var requestedProfiles: [LiveTrackingProfile] = []
    private(set) var terminatedStreams = 0
    private var liveContinuations: [LiveTrackingProfile: AsyncStream<LiveLocationUpdate>.Continuation] = [:]
    private var accessContinuations: [AsyncStream<LocationAccess>.Continuation] = []

    init(access: LocationAccess, position: Coordinate?, clock: TestClock) {
        self.access = access
        self.position = position
        self.clock = clock
    }

    func requestWhenInUse() async -> LocationAccess {
        whenInUseRequests += 1
        if access.authorization == .notDetermined { change(whenInUseResult) }
        return access
    }

    func requestAlways() async -> LocationAccess {
        alwaysRequests += 1
        if access.authorization == .whenInUse { change(alwaysResult) }
        return access
    }

    /// Annehmbare Genauigkeit je Anfrage (`nil` = gewöhnlicher Fix).
    private(set) var requestedFixAccuracies: [Double?] = []

    func currentFix(timeout: Duration, acceptableAccuracy: Double) async -> LocationFix? {
        requestedFixAccuracies.append(acceptableAccuracy)
        return await fixForRequest()
    }

    func currentFix(timeout: Duration) async -> LocationFix? {
        requestedFixAccuracies.append(nil)
        return await fixForRequest()
    }

    private func fixForRequest() async -> LocationFix? {
        currentFixRequests += 1
        guard access.authorization.allowsForegroundUse, let position else { return nil }
        return LocationFix(coordinate: position, horizontalAccuracy: accuracy, timestamp: clock.now)
    }

    func accessChanges() -> AsyncStream<LocationAccess> {
        let (stream, continuation) = AsyncStream.makeStream(of: LocationAccess.self)
        accessContinuations.append(continuation)
        return stream
    }

    func change(_ newAccess: LocationAccess) {
        access = newAccess
        for continuation in accessContinuations { continuation.yield(newAccess) }
    }

    func liveUpdates(_ profile: LiveTrackingProfile) -> AsyncStream<LiveLocationUpdate> {
        requestedProfiles.append(profile)
        let (stream, continuation) = AsyncStream.makeStream(of: LiveLocationUpdate.self)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.terminatedStreams += 1 }
        }
        liveContinuations[profile] = continuation
        return stream
    }

    func hasLiveStream(_ profile: LiveTrackingProfile) -> Bool { liveContinuations[profile] != nil }

    /// Speist einen Fix am Ort `coordinate` (Zeitstempel = Testuhr) in den Stream `profile` ein.
    func send(_ coordinate: Coordinate?, to profile: LiveTrackingProfile, accuracy: Double = 10, conditions: LiveLocationConditions = []) {
        let fix = coordinate.map { LocationFix(coordinate: $0, horizontalAccuracy: accuracy, timestamp: clock.now) }
        liveContinuations[profile]?.yield(LiveLocationUpdate(fix: fix, conditions: conditions))
    }

    func beginSession(_ kind: LocationSessionKind) {
        beginCalls.append(kind)
        held.insert(kind)
    }

    func endSession(_ kind: LocationSessionKind) {
        held.remove(kind)
    }
}

/// Schlaf, der erst auf Anforderung endet; Abbruch beendet ihn mit `CancellationError`.
final class TestSleeper: Sendable {
    private struct State {
        var waiting: [UUID: (duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = [:]
        var cancelled: Set<UUID> = []
    }

    private let state = Mutex(State())

    var pendingDurations: [Duration] {
        state.withLock { $0.waiting.values.map(\.duration).sorted() }
    }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let alreadyCancelled = state.withLock { state -> Bool in
                    if state.cancelled.contains(id) { return true }
                    state.waiting[id] = (duration, continuation)
                    return false
                }
                if alreadyCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let entry = state.withLock { state in
                state.cancelled.insert(id)
                return state.waiting.removeValue(forKey: id)
            }
            entry?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Beendet alle wartenden Schlafaufrufe mit genau `duration`.
    func fire(_ duration: Duration) {
        let due = state.withLock { state in
            let ids = state.waiting.filter { $0.value.duration == duration }.map(\.key)
            return ids.compactMap { state.waiting.removeValue(forKey: $0)?.continuation }
        }
        for continuation in due { continuation.resume() }
    }
}

/// Wartet (mit Zeitlimit), bis `condition` erfüllt ist.
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
