import Foundation
import LBDomain
import Testing
@testable import LBAppCore

@Suite("WarningEngine")
@MainActor
struct WarningEngineTests {
    let origin = WarningFixtures.origin
    let clock = TestClock()
    let notifier = FakeNotifier()
    let cooldowns = InMemoryCooldownStore()

    private func engine(cameras: [Camera]) -> WarningEngine {
        engine(store: InMemoryCameraStore(cameras: cameras))
    }

    private func engine(store: any CameraQuerying) -> WarningEngine {
        WarningEngine(
            cameras: store,
            notifier: notifier,
            cooldownStore: cooldowns,
            clock: clock,
            calendar: WarningFixtures.calendar
        )
    }

    private func fix(_ coordinate: Coordinate, age: TimeInterval = 0) -> LocationFix {
        LocationFix(coordinate: coordinate, horizontalAccuracy: 10, timestamp: clock.now.addingTimeInterval(-age))
    }

    private var passiveSettings: WarningSettings {
        WarningSettings(passiveMonitoringEnabled: true, batteryMode: .economy)
    }

    // MARK: Koaleszenz

    @Test func latestFixWinsWhileAnEvaluationIsRunning() async {
        let a = WarningFixtures.camera(1, at: origin)
        let b = WarningFixtures.camera(2, at: WarningFixtures.offset(origin, north: 2_000))
        let c = WarningFixtures.camera(3, at: WarningFixtures.offset(origin, north: 4_000))
        let engine = engine(cameras: [a, b, c])
        await notifier.hold()

        await engine.submit(fix(a.coordinate), settings: .default, trigger: .session)
        #expect(await eventually { await notifier.attempts == 1 })

        clock.advance(by: 61)
        await engine.submit(fix(b.coordinate), settings: .default, trigger: .session)
        await engine.submit(fix(c.coordinate), settings: .default, trigger: .session)
        // Ein älterer Fix ersetzt nie einen neueren wartenden.
        await engine.submit(fix(b.coordinate, age: 5), settings: .default, trigger: .session)
        await notifier.release()
        await engine.waitUntilIdle()

        let delivered = await notifier.alerts.map { $0.hits.map(\.camera.id) }
        #expect(delivered == [[a.id], [c.id]])
        #expect(await notifier.attempts == 2)
    }

    @Test func evaluationsRunSeriallyWithoutDuplicateHints() async {
        // Viele Fixes am selben Ort, während die erste Zustellung hängt: genau ein Hinweis.
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        await notifier.hold()
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        #expect(await eventually { await notifier.attempts == 1 })
        for _ in 0..<20 {
            await engine.submit(fix(origin), settings: .default, trigger: .session)
        }
        await notifier.release()
        await engine.waitUntilIdle()
        #expect(await notifier.alerts.count == 1)
        #expect(await engine.lastRecord?.outcome == .coolingDown)
    }

    // MARK: Cooldown

    @Test func cooldownIsStoredOnlyAfterSuccessfulDelivery() async {
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        await notifier.failNext(1)

        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .deliveryFailed)
        #expect(cooldowns.load(now: clock.now).isEmpty)

        // Ohne Cooldown und ohne Drosselung wird beim nächsten Fix erneut zugestellt.
        clock.advance(by: 1)
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .delivered)
        #expect(await notifier.alerts.count == 1)
        let stored = cooldowns.load(now: clock.now)
        #expect(stored.expiries[camera.id] == clock.now.addingTimeInterval(WarningCooldown.default.seconds))

        clock.advance(by: 120)
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .coolingDown)
        #expect(await notifier.alerts.count == 1)
    }

    @Test func globalThrottleDelaysASecondCamera() async {
        let first = WarningFixtures.camera(1, at: origin)
        let secondPlace = WarningFixtures.offset(origin, north: 1_000)
        let second = WarningFixtures.camera(2, at: secondPlace)
        let engine = engine(cameras: [first, second])

        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        clock.advance(by: 30)
        await engine.submit(fix(secondPlace), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord == WarningEvaluationRecord(date: clock.now, outcome: .throttled, hitCount: 1))

        clock.advance(by: 31)
        await engine.submit(fix(secondPlace), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await notifier.alerts.map { $0.hits[0].camera.id } == [first.id, second.id])
    }

    @Test func excludedCategoriesNeverReachTheNotifier() async {
        let traffic = WarningFixtures.camera(1, at: origin, zone: .traffic)
        let alpr = WarningFixtures.camera(2, at: origin, alpr: .yes)
        let stale = WarningFixtures.camera(3, at: origin, status: .stale)
        let nearBlitzer = WarningFixtures.camera(4, at: origin, hintPolicy: .suppressedNearEnforcement)
        let engine = engine(cameras: [traffic, alpr, stale, nearBlitzer])
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .noHits)
        #expect(await notifier.attempts == 0)
    }

    @Test func unusableFixesSkipTheQuery() async {
        let engine = engine(store: FailingCameraStore())
        await engine.submit(fix(origin, age: 45), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .unusableFix(.stale))
    }

    @Test func missingDataIsReported() async {
        let engine = engine(store: FailingCameraStore())
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .dataUnavailable)
    }

    @Test func diagnosticsRecordsCarryNoLocation() async {
        let engine = engine(cameras: [WarningFixtures.camera(1, at: origin)])
        let records = engine.records
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        var iterator = records.makeAsyncIterator()
        let record = await iterator.next()
        #expect(record == WarningEvaluationRecord(date: clock.now, outcome: .delivered, hitCount: 1))
        // Der Snapshot besteht nur aus Zeit, Ergebnisart und Trefferzahl.
        let labels = Mirror(reflecting: record as Any).descendant("some").map { Mirror(reflecting: $0).children.compactMap(\.label) }
        #expect(labels == ["date", "outcome", "hitCount"])
    }

    // MARK: Reset

    @Test func clearingDuringDeliveryLeavesNoCooldown() async {
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        await notifier.hold()
        await engine.submit(fix(origin), settings: .default, trigger: .session)
        #expect(await eventually { await notifier.attempts == 1 })
        await engine.clearCooldowns()
        await notifier.release()
        await engine.waitUntilIdle()
        #expect(cooldowns.load(now: clock.now).isEmpty)

        await engine.submit(fix(origin), settings: .default, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await notifier.alerts.count == 2)
    }

    @Test func cancelledSessionJobDeliversNoLateHintDuringQuery() async {
        let camera = WarningFixtures.camera(1, at: origin)
        let store = HoldingCameraStore(cameras: [camera])
        let engine = engine(store: store)

        await engine.submit(fix(origin), settings: .default, trigger: .session)
        #expect(await eventually { await store.isHolding })
        await engine.cancelSessionJobs()
        await store.release()
        await engine.waitUntilIdle()

        #expect(await notifier.attempts == 0)
        #expect(await notifier.alerts.isEmpty)
        #expect(cooldowns.load(now: clock.now).isEmpty)
    }

    @Test func cancelSessionJobsKeepsPassiveWorkAlive() async {
        let camera = WarningFixtures.camera(1, at: origin)
        let store = HoldingCameraStore(cameras: [camera])
        let engine = engine(store: store)

        await engine.submit(fix(origin), settings: passiveSettings, trigger: .passive)
        #expect(await eventually { await store.isHolding })
        await engine.cancelSessionJobs()
        await store.release()
        await engine.waitUntilIdle()

        #expect(await notifier.alerts.count == 1)
    }

    // MARK: Ruhezeiten

    @Test func quietHoursOnlyAffectPassiveTrigger() async {
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        let local = WarningFixtures.calendar.dateComponents([.hour, .minute], from: clock.now)
        let minute = (local.hour ?? 0) * 60 + (local.minute ?? 0)
        var settings = passiveSettings
        settings.quietHours = QuietHours(startMinute: minute - 30, endMinute: minute + 30)

        await engine.submit(fix(origin), settings: settings, trigger: .passive)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .quietHours)

        await engine.submit(fix(origin), settings: settings, trigger: .session)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .delivered)
    }

    // MARK: Bereichshinweis (sparsam)

    @Test func areaEntryDeliversOneAreaHintAndCoolsDownMembers() async throws {
        let cameras = [
            WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 30)),
            WarningFixtures.camera(2, at: WarningFixtures.offset(origin, east: 60)),
            WarningFixtures.camera(3, at: WarningFixtures.offset(origin, east: 20), zone: .traffic),
            WarningFixtures.camera(4, at: WarningFixtures.offset(origin, north: -20), hintPolicy: .suppressedNearEnforcement),
        ]
        let engine = engine(cameras: cameras)
        let plan = try #require(RegionPlanner.plan(origin: origin, cameras: cameras.filter(passiveSettings.isWarnable), warningRadiusMeters: 100))
        let group = try #require(plan.groups.first)

        await engine.submitAreaEntry(group, fix: nil, settings: passiveSettings)
        await engine.waitUntilIdle()
        #expect(await notifier.areaHints == [2])
        #expect(await engine.lastRecord?.outcome == .areaHintDelivered)
        let stored = cooldowns.load(now: clock.now)
        #expect(Set(stored.expiries.keys) == [cameras[0].id, cameras[1].id])

        clock.advance(by: 120)
        await engine.submitAreaEntry(group, fix: nil, settings: passiveSettings)
        await engine.waitUntilIdle()
        #expect(await notifier.areaHints == [2])
        #expect(await engine.lastRecord?.outcome == .coolingDown)
        #expect(await engine.lastRecord?.hitCount == 0)
    }

    /// Ein wartender Bereichsauftrag wird beim Abschalten verworfen und nie ausgewertet.
    @Test func cancelledAreaJobsAreNotEvaluated() async throws {
        let cameras = [
            WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 30)),
            WarningFixtures.camera(2, at: WarningFixtures.offset(origin, east: 2_000)),
        ]
        let engine = engine(cameras: cameras)
        let plan = try #require(RegionPlanner.plan(origin: origin, cameras: cameras, warningRadiusMeters: 100))
        #expect(plan.groups.count == 2)

        // Der erste Bereichshinweis blockiert die Abarbeitung; dahinter wartet der zweite Auftrag.
        await notifier.hold()
        await engine.submitAreaEntry(plan.groups[0], fix: nil, settings: passiveSettings)
        #expect(await eventually { await notifier.attempts == 1 })
        await engine.submitAreaEntry(plan.groups[1], fix: nil, settings: passiveSettings)
        await engine.cancelAreaJobs()
        await notifier.release()
        await engine.waitUntilIdle()
        #expect(await notifier.areaHints.count == 1)
        // Ohne Abbruch würde der zweite Auftrag noch ausgewertet und als gedrosselt verbucht.
        #expect(await engine.lastRecord?.outcome != .throttled)
    }

    @Test func areaEntryWithPreciseHitDeliversOnlyThePreciseHint() async throws {
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        let group = try #require(RegionPlanner.plan(origin: origin, cameras: [camera], warningRadiusMeters: 100)?.groups.first)
        await engine.submitAreaEntry(group, fix: fix(WarningFixtures.offset(origin, north: 20)), settings: passiveSettings)
        await engine.waitUntilIdle()
        #expect(await notifier.alerts.count == 1)
        #expect(await notifier.areaHints.isEmpty)
    }

    @Test func failedAreaHintSetsNoCooldown() async throws {
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        let group = try #require(RegionPlanner.plan(origin: origin, cameras: [camera], warningRadiusMeters: 100)?.groups.first)
        await notifier.failNext(1)
        await engine.submitAreaEntry(group, fix: nil, settings: passiveSettings)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .deliveryFailed)
        #expect(cooldowns.load(now: clock.now).isEmpty)
    }

    @Test func areaEntryRequiresPassiveMonitoring() async throws {
        let camera = WarningFixtures.camera(1, at: origin)
        let engine = engine(cameras: [camera])
        let group = try #require(RegionPlanner.plan(origin: origin, cameras: [camera], warningRadiusMeters: 100)?.groups.first)
        await engine.submitAreaEntry(group, fix: nil, settings: .default)
        await engine.waitUntilIdle()
        #expect(await engine.lastRecord?.outcome == .disabled)
        #expect(await notifier.attempts == 0)
    }

    // MARK: Planung

    @Test func planUsesOnlyWarnableCameras() async throws {
        let cameras = [
            WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 600)),
            WarningFixtures.camera(2, at: WarningFixtures.offset(origin, north: -900), zone: .traffic),
            WarningFixtures.camera(3, at: WarningFixtures.offset(origin, east: 1_400), alpr: .yes),
            WarningFixtures.camera(4, at: WarningFixtures.offset(origin, east: -1_400), hintPolicy: .suppressedNearEnforcement),
        ]
        let engine = engine(cameras: cameras)
        let plan = try #require(try await engine.makePlan(origin: origin, settings: .default))
        #expect(plan.groups.count == 1)
        #expect(plan.groups[0].center == cameras[0].coordinate)
        await #expect(throws: FakeError.self) {
            try await self.engine(store: FailingCameraStore()).makePlan(origin: origin, settings: .default)
        }
    }
}

@Suite("CooldownStore")
struct CooldownStoreTests {
    let now = WarningFixtures.start

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "lb-cooldown-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "Warnings", directoryHint: .isDirectory)
    }

    @Test func roundTripDropsExpiredEntriesAndStoresOnlyIDAndExpiry() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = CooldownStore(directory: directory)
        let active = WarningFixtures.id(1)
        let expired = WarningFixtures.id(2)
        let state = CooldownState(
            expiries: [active: now.addingTimeInterval(600), expired: now.addingTimeInterval(-1)],
            lastAlertAt: now.addingTimeInterval(-10)
        )
        try store.save(state, now: now)

        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any]
        #expect(Set(json?.keys ?? [:].keys) == ["version", "cameras", "throttleUntil"])
        let entries = json?["cameras"] as? [[String: Any]]
        #expect(entries?.count == 1)
        #expect(Set(entries?.first?.keys ?? [:].keys) == ["id", "expiresAt"])

        let loaded = store.load(now: now)
        #expect(loaded.expiries == [active: now.addingTimeInterval(600)])
        #expect(loaded.isThrottled(now: now))
        // Beim Laden fallen abgelaufene Einträge weg.
        #expect(store.load(now: now.addingTimeInterval(601)).isEmpty)
    }

    @Test func directoryAndFileAreExcludedFromBackup() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = CooldownStore(directory: directory)
        try store.save(CooldownState(expiries: [WarningFixtures.id(1): now.addingTimeInterval(60)]), now: now)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try store.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func emptyStateRemovesTheFile() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = CooldownStore(directory: directory)
        try store.save(CooldownState(expiries: [WarningFixtures.id(1): now.addingTimeInterval(60)]), now: now)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        try store.save(CooldownState(), now: now)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        try store.removeAll()
    }

    /// Abgelaufene Sperrzeiten verschwinden auch aus der Datei, nicht nur beim Laden.
    @Test func purgeRemovesExpiredEntriesFromDisk() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = CooldownStore(directory: directory)
        let clock = TestClock(now)
        let engine = WarningEngine(
            cameras: InMemoryCameraStore(cameras: []),
            notifier: FakeNotifier(),
            cooldownStore: store,
            clock: clock,
            calendar: WarningFixtures.calendar
        )
        try store.save(
            CooldownState(expiries: [WarningFixtures.id(1): now.addingTimeInterval(60), WarningFixtures.id(2): now.addingTimeInterval(600)]),
            now: now
        )
        clock.advance(by: 120)
        await engine.purgeExpiredCooldowns()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any]
        #expect((json?["cameras"] as? [[String: Any]])?.count == 1)

        clock.advance(by: 600)
        await engine.purgeExpiredCooldowns()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test func corruptOrMissingFilesYieldAnEmptyState() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let store = CooldownStore(directory: directory)
        #expect(store.load(now: now).isEmpty)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("kein json".utf8).write(to: store.fileURL)
        #expect(store.load(now: now).isEmpty)
    }
}

@Suite("MonitoringDiff")
struct MonitoringDiffTests {
    private func region(_ id: String, kind: MonitoringPlan.Region.Kind = .cameraGroup(cameraCount: 1)) -> MonitoringPlan.Region {
        MonitoringPlan.Region(id: id, center: WarningFixtures.origin, radiusMeters: 150, kind: kind)
    }

    @Test func removesFirstThenAddsOnlyMissing() {
        let plan = MonitoringPlan(
            origin: WarningFixtures.origin,
            groups: [region("g.a"), region("g.c")],
            refreshRegion: region("r.new", kind: .refresh)
        )
        let diff = MonitoringDiff(current: ["g.a", "g.b", "fremd", "r.old"], plan: plan)
        #expect(diff.removals == ["fremd", "g.b", "r.old"])
        #expect(diff.additions.map(\.id) == ["g.c", "r.new"])
        #expect(!diff.isEmpty)
        #expect(MonitoringDiff(current: ["g.a", "g.c", "r.new"], plan: plan).isEmpty)
    }

    @Test func nilPlanRemovesEverything() {
        let diff = MonitoringDiff(current: ["g.a", "r.x"], plan: nil)
        #expect(diff.removals == ["g.a", "r.x"])
        #expect(diff.additions.isEmpty)
    }

    @Test func neverExceedsTwentyConditions() {
        let groups = (0..<30).map { region("g.\($0)") }
        let plan = MonitoringPlan(origin: WarningFixtures.origin, groups: groups, refreshRegion: region("r.x", kind: .refresh))
        let diff = MonitoringDiff(current: (0..<20).map { "alt.\($0)" }, plan: plan)
        #expect(diff.removals.count == 20)
        #expect(diff.additions.count == MonitoringPlan.maxConditions)
        #expect(diff.additions.last?.id == "r.x")
    }
}

@Suite("WarningSessionStore")
struct WarningSessionStoreTests {
    @Test func roundTrip() {
        let store = WarningSessionStore(defaults: WarningFixtures.defaults())
        #expect(store.record == nil)
        let record = WarningSessionRecord(startedAt: WarningFixtures.start, travelMode: .cycling)
        store.record = record
        #expect(store.record == record)
        store.record = nil
        #expect(store.record == nil)
    }
}

private actor HoldingCameraStore: CameraQuerying {
    private let backing: InMemoryCameraStore
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    init(cameras: [Camera]) {
        self.backing = InMemoryCameraStore(cameras: cameras)
    }

    var isHolding: Bool { !waiters.isEmpty }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        try await backing.cameras(in: rect, filter: filter, limit: limit)
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        try await backing.count(in: rect, filter: filter)
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        try await backing.aggregates(in: rect, cellSizeDegrees: cellSizeDegrees, filter: filter)
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        if !released {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        return try await backing.cameras(near: center, radiusMeters: radiusMeters, filter: filter, limit: limit)
    }

    func camera(id: CameraID) async throws -> Camera? {
        try await backing.camera(id: id)
    }
}
