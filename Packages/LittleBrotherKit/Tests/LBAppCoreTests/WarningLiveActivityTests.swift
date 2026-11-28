import Foundation
import LBDomain
import LBLiveActivity
import Testing
@testable import LBAppCore

typealias ContentState = WarningActivityAttributes.ContentState

/// ActivityKit-Attrappe: hält Activities im Speicher und protokolliert jeden Aufruf.
@MainActor
final class FakeLiveActivityManager: WarningLiveActivityManaging {
    struct Activity: Hashable {
        var id: String
        var attributes: WarningActivityAttributes
        var state: WarningActivityAttributes.ContentState
        var staleDate: Date?
    }

    struct RequestRefused: Error {}

    var areActivitiesEnabled: Bool
    /// Wirft bei `request`, z. B. weil die App im Hintergrund ist.
    var refusesRequests = false
    private(set) var activities: [Activity] = []
    private(set) var requestCount = 0
    private(set) var updates: [(id: String, state: WarningActivityAttributes.ContentState)] = []
    private(set) var endedIDs: [String] = []
    private var nextID = 1
    private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    init(enabled: Bool = true) {
        areActivitiesEnabled = enabled
    }

    /// Activity aus einem früheren Prozess (z. B. vor einem Absturz).
    func addExisting(sessionStartedAt: Date, travelMode: WarningActivityAttributes.TravelMode = .walking) -> String {
        let id = "alt-\(nextID)"
        nextID += 1
        activities.append(Activity(
            id: id,
            attributes: WarningActivityAttributes(
                sessionStartedAt: sessionStartedAt,
                sessionEndsAt: sessionStartedAt.addingTimeInterval(WarningController.maximumSessionDuration),
                travelMode: travelMode
            ),
            state: ContentState(status: .active, hintCount: 2),
            staleDate: nil
        ))
        return id
    }

    func setEnabled(_ isEnabled: Bool) {
        areActivitiesEnabled = isEnabled
        for continuation in continuations.values { continuation.yield(isEnabled) }
    }

    var only: Activity? { activities.count == 1 ? activities[0] : nil }

    func enablementChanges() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    func runningActivities() -> [WarningActivityRecord] {
        activities.map { WarningActivityRecord(id: $0.id, sessionStartedAt: $0.attributes.sessionStartedAt) }
    }

    func request(
        attributes: WarningActivityAttributes,
        state: WarningActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        requestCount += 1
        if refusesRequests { throw RequestRefused() }
        let id = "la-\(nextID)"
        nextID += 1
        activities.append(Activity(id: id, attributes: attributes, state: state, staleDate: staleDate))
        return id
    }

    func update(id: String, state: WarningActivityAttributes.ContentState, staleDate: Date?) async {
        updates.append((id, state))
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[index].state = state
        activities[index].staleDate = staleDate
    }

    func end(id: String) async {
        endedIDs.append(id)
        activities.removeAll { $0.id == id }
    }
}

@MainActor
private final class LiveActivityHarness {
    let warnings: ControllerHarness
    let manager: FakeLiveActivityManager
    let liveActivity: WarningLiveActivityController

    init(
        cameras: [Camera] = [],
        session: WarningSessionRecord? = nil,
        hintCount: Int = 0,
        enabled: Bool = true,
        configure: (FakeLiveActivityManager) -> Void = { _ in }
    ) {
        warnings = ControllerHarness(cameras: cameras, session: session)
        warnings.sessionStore.hintCount = hintCount
        manager = FakeLiveActivityManager(enabled: enabled)
        configure(manager)
        liveActivity = WarningLiveActivityController(warnings: warnings.controller, manager: manager)
    }

    var controller: WarningController { warnings.controller }

    /// Wie `AppDelegate`: erst die Sitzung wieder aufnehmen, dann die Activities abgleichen.
    func launch() async {
        controller.resumeAfterLaunch()
        liveActivity.start()
        await liveActivity.sync()
    }
}

// MARK: - Abbildung Sitzung → ContentState

@Suite("Live Activity – Abbildung des Sitzungszustands")
struct WarningActivityContentTests {
    let start = WarningFixtures.start

    @Test func noSessionHasNoActivity() {
        #expect(WarningActivityContent(sessionStartedAt: nil, sessionState: .inactive, hintCount: 0, lastHintAt: nil) == nil)
        #expect(WarningActivityContent(sessionStartedAt: start, sessionState: .inactive, hintCount: 0, lastHintAt: nil) == nil)
        #expect(WarningActivityContent(
            sessionStartedAt: nil,
            sessionState: .active(since: start, travelMode: .walking),
            hintCount: 0,
            lastHintAt: nil
        ) == nil)
    }

    @Test(arguments: [
        (TravelMode.walking, WarningActivityAttributes.TravelMode.walking),
        (.cycling, .cycling),
        (.driving, .driving),
    ])
    func startingSessionShowsModeAndEnd(mode: TravelMode, expected: WarningActivityAttributes.TravelMode) throws {
        let content = try #require(WarningActivityContent(
            sessionStartedAt: start,
            sessionState: .starting(travelMode: mode),
            hintCount: 0,
            lastHintAt: nil
        ))
        #expect(content.attributes == WarningActivityAttributes(
            sessionStartedAt: start,
            sessionEndsAt: start.addingTimeInterval(8 * 60 * 60),
            travelMode: expected
        ))
        #expect(content.state == ContentState(status: .starting))
    }

    @Test func activeSessionCountsHints() throws {
        let hint = start.addingTimeInterval(600)
        let content = try #require(WarningActivityContent(
            sessionStartedAt: start,
            sessionState: .active(since: start, travelMode: .cycling),
            hintCount: 3,
            lastHintAt: hint
        ))
        #expect(content.state == ContentState(status: .active, limitation: nil, hintCount: 3, lastHintAt: hint))
    }

    @Test func pausedUpdatesWinOverOtherReasons() throws {
        let content = try #require(WarningActivityContent(
            sessionStartedAt: start,
            sessionState: .limited(since: start, travelMode: .walking, reasons: [.notInUse, .approximateLocation]),
            hintCount: 1,
            lastHintAt: nil
        ))
        #expect(content.state == ContentState(status: .paused, limitation: nil, hintCount: 1))
    }

    @Test(arguments: [
        ([WarningLimitation.approximateLocation, .locationUnavailable, .notificationsDenied, .dataUnavailable], ContentState.Limitation?.some(.approximateLocation)),
        ([.locationUnavailable, .notificationsDenied, .dataUnavailable], .some(.locationUnavailable)),
        ([.notificationsDenied, .dataUnavailable], .some(.notificationsDenied)),
        ([.dataUnavailable], .some(.dataUnavailable)),
        ([.lowPowerMode], nil),
    ])
    func limitedSessionShowsTheMostImportantReason(reasons: [WarningLimitation], expected: ContentState.Limitation?) throws {
        let content = try #require(WarningActivityContent(
            sessionStartedAt: start,
            sessionState: .limited(since: start, travelMode: .driving, reasons: Set(reasons)),
            hintCount: 0,
            lastHintAt: nil
        ))
        #expect(content.state.status == .limited)
        #expect(content.state.limitation == expected)
    }

    @Test func negativeCountsAreClamped() throws {
        let content = try #require(WarningActivityContent(
            sessionStartedAt: start,
            sessionState: .active(since: start, travelMode: .walking),
            hintCount: -1,
            lastHintAt: nil
        ))
        #expect(content.state.hintCount == 0)
    }

    /// Vertrag (§ 23 Abs. 1c StVO): Die Activity kennt nur Sitzungsstatus. Ein neues Feld
    /// (etwa Entfernung, Richtung, Position oder Kameraname) muss hier bewusst ergänzt werden.
    @Test func activityCarriesNoCameraOrLocationData() throws {
        let attributes = WarningActivityAttributes(sessionStartedAt: start, sessionEndsAt: start, travelMode: .driving)
        let state = ContentState(status: .limited, limitation: .approximateLocation, hintCount: 4, lastHintAt: start)
        #expect(try jsonKeys(attributes) == ["sessionEndsAt", "sessionStartedAt", "travelMode"])
        #expect(try jsonKeys(state) == ["hintCount", "lastHintAt", "limitation", "status"])
        #expect(Mirror(reflecting: attributes).children.compactMap(\.label).sorted() == ["sessionEndsAt", "sessionStartedAt", "travelMode"])
        #expect(Mirror(reflecting: state).children.compactMap(\.label).sorted() == ["hintCount", "lastHintAt", "limitation", "status"])
    }

    @Test func contentSurvivesCoding() throws {
        let attributes = WarningActivityAttributes(sessionStartedAt: start, sessionEndsAt: start.addingTimeInterval(60), travelMode: .cycling)
        let state = ContentState(status: .paused, limitation: nil, hintCount: 7, lastHintAt: start)
        #expect(try JSONDecoder().decode(WarningActivityAttributes.self, from: JSONEncoder().encode(attributes)) == attributes)
        #expect(try JSONDecoder().decode(ContentState.self, from: JSONEncoder().encode(state)) == state)
    }

    private func jsonKeys(_ value: some Encodable) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
        return (object ?? [:]).keys.sorted()
    }
}

// MARK: - Lebenszyklus

@Suite("Live Activity – Starten, Aktualisieren, Beenden")
@MainActor
struct WarningLiveActivityControllerTests {
    let origin = WarningFixtures.origin

    @Test func sessionStartRequestsOneActivityAndHintsUpdateIt() async throws {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 40))
        let harness = LiveActivityHarness(cameras: [camera])
        await harness.launch()
        #expect(harness.manager.activities.isEmpty)

        await harness.controller.startSession(travelMode: .cycling)
        await harness.liveActivity.sync()
        let activity = try #require(harness.manager.only)
        let start = WarningFixtures.start
        let end = start.addingTimeInterval(WarningSessionDuration.default.seconds)
        #expect(activity.attributes == WarningActivityAttributes(sessionStartedAt: start, sessionEndsAt: end, travelMode: .cycling))
        #expect(activity.state == ContentState(status: .starting))
        #expect(activity.staleDate == end)
        #expect(harness.liveActivity.isShowingActivity)

        harness.warnings.location.send(origin, to: .session(.cycling))
        #expect(await eventually { harness.controller.sessionHintCount == 1 })
        await harness.liveActivity.sync()
        #expect(harness.manager.only?.state == ContentState(status: .active, hintCount: 1, lastHintAt: start))
        #expect(harness.warnings.sessionStore.hintCount == 1)
        #expect(harness.manager.requestCount == 1)
    }

    @Test func unchangedContentIsNotSentAgain() async {
        let harness = LiveActivityHarness()
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking)
        for _ in 0..<3 {
            harness.warnings.location.send(origin, to: .session(.walking))
            #expect(await eventually { harness.controller.lastEvaluation != nil })
            await harness.warnings.settle()
            await harness.liveActivity.sync()
        }
        #expect(harness.manager.requestCount == 1)
        // Nur der Wechsel „startet“ → „aktiv“; weitere Fixes ohne Treffer ändern nichts.
        #expect(harness.manager.updates.map(\.state) == [ContentState(status: .active)])
    }

    @Test func limitationsAndPausesAreShownWithoutLocation() async {
        let harness = LiveActivityHarness()
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking)

        harness.warnings.location.send(origin, to: .session(.walking), conditions: [.insufficientlyInUse])
        #expect(await eventually {
            await harness.liveActivity.sync()
            return harness.manager.only?.state == ContentState(status: .paused)
        })

        harness.warnings.location.send(nil, to: .session(.walking), conditions: [.locationUnavailable])
        #expect(await eventually {
            await harness.liveActivity.sync()
            return harness.manager.only?.state == ContentState(status: .limited, limitation: .locationUnavailable)
        })
    }

    @Test(arguments: [WarningSessionEndReason.manual, .timeLimit, .authorizationRevoked, .disabled])
    func everySessionEndEndsTheActivity(reason: WarningSessionEndReason) async {
        let harness = LiveActivityHarness()
        await harness.launch()
        await harness.controller.startSession(travelMode: .driving)
        await harness.liveActivity.sync()
        #expect(harness.manager.activities.count == 1)

        switch reason {
        case .manual:
            harness.controller.stopSession()
        case .timeLimit:
            #expect(await eventually { !harness.warnings.sleeper.pendingDurations.isEmpty })
            harness.warnings.sleeper.fire(.seconds(WarningSessionDuration.default.seconds))
        case .authorizationRevoked:
            harness.warnings.location.change(LocationAccess(authorization: .denied, isFullAccuracy: true))
        case .disabled:
            harness.controller.updateSettings { $0.isEnabled = false }
        }
        #expect(await eventually { harness.controller.lastSessionEnd == reason })
        await harness.liveActivity.sync()
        #expect(harness.manager.activities.isEmpty)
        #expect(harness.manager.endedIDs == ["la-1"])
        #expect(!harness.liveActivity.isShowingActivity)
    }

    @Test func customDurationSetsMatchingLiveActivityEndTime() async throws {
        let harness = LiveActivityHarness()
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking, duration: .hours1)
        await harness.liveActivity.sync()
        let activity = try #require(harness.manager.only)
        let expectedEnd = WarningFixtures.start.addingTimeInterval(WarningSessionDuration.hours1.seconds)
        #expect(activity.attributes.sessionEndsAt == expectedEnd)
        #expect(activity.staleDate == expectedEnd)
    }

    @Test func privacyResetEndsTheActivity() async {
        let harness = LiveActivityHarness()
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking)
        await harness.liveActivity.sync()
        await harness.controller.resetLocalState()
        await harness.liveActivity.sync()
        #expect(harness.manager.activities.isEmpty)
    }

    @Test func launchWithoutSessionEndsOrphanedActivities() async {
        let harness = LiveActivityHarness { manager in
            _ = manager.addExisting(sessionStartedAt: WarningFixtures.start.addingTimeInterval(-600))
            _ = manager.addExisting(sessionStartedAt: WarningFixtures.start.addingTimeInterval(-60))
        }
        await harness.launch()
        #expect(harness.manager.activities.isEmpty)
        #expect(harness.manager.endedIDs == ["alt-1", "alt-2"])
        #expect(harness.manager.requestCount == 0)
    }

    @Test func launchWithExpiredSessionEndsItsActivity() async {
        let startedAt = WarningFixtures.start.addingTimeInterval(-WarningController.maximumSessionDuration - 1)
        let harness = LiveActivityHarness(session: WarningSessionRecord(startedAt: startedAt, travelMode: .walking)) { manager in
            _ = manager.addExisting(sessionStartedAt: startedAt)
        }
        await harness.launch()
        #expect(harness.controller.lastSessionEnd == .timeLimit)
        #expect(harness.manager.activities.isEmpty)
    }

    @Test func relaunchAdoptsTheSessionsActivityAndKeepsTheCount() async throws {
        let startedAt = WarningFixtures.start.addingTimeInterval(-3_600)
        var adoptedID = ""
        let harness = LiveActivityHarness(
            session: WarningSessionRecord(startedAt: startedAt, travelMode: .cycling),
            hintCount: 2
        ) { manager in
            _ = manager.addExisting(sessionStartedAt: startedAt.addingTimeInterval(-7_200))
            adoptedID = manager.addExisting(sessionStartedAt: startedAt, travelMode: .cycling)
        }
        await harness.launch()
        let activity = try #require(harness.manager.only)
        #expect(activity.id == adoptedID)
        #expect(activity.state == ContentState(status: .starting, hintCount: 2))
        #expect(harness.manager.endedIDs == ["alt-1"])
        #expect(harness.manager.requestCount == 0)
        #expect(harness.controller.sessionHintCount == 2)
    }

    @Test func disabledLiveActivitiesLeaveTheSessionRunning() async {
        let harness = LiveActivityHarness(enabled: false)
        await harness.launch()
        #expect(await harness.controller.startSession(travelMode: .walking) == .started)
        await harness.liveActivity.sync()
        #expect(harness.manager.requestCount == 0)
        #expect(!harness.liveActivity.areActivitiesEnabled)
        #expect(harness.controller.sessionState.isRunning)

        harness.manager.setEnabled(true)
        #expect(await eventually {
            await harness.liveActivity.sync()
            return harness.manager.activities.count == 1
        })
        #expect(harness.liveActivity.areActivitiesEnabled)
    }

    @Test func refusedRequestIsRetriedOnlyInTheForeground() async {
        let harness = LiveActivityHarness { $0.refusesRequests = true }
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking)
        await harness.liveActivity.sync()
        #expect(harness.manager.requestCount == 1)

        // Weitere Zustandswechsel im Hintergrund fordern nicht erneut an.
        harness.warnings.location.send(origin, to: .session(.walking))
        #expect(await eventually { harness.controller.lastEvaluation != nil })
        await harness.liveActivity.sync()
        #expect(harness.manager.requestCount == 1)
        #expect(harness.controller.sessionState.isRunning)

        harness.manager.refusesRequests = false
        harness.liveActivity.appDidBecomeActive()
        await harness.liveActivity.sync()
        #expect(harness.manager.requestCount == 2)
        #expect(harness.manager.activities.count == 1)
    }

    @Test func endButtonStopsOnlyItsOwnSession() async {
        let harness = LiveActivityHarness()
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking)
        await harness.liveActivity.sync()

        // Knopf einer alten Activity: Die laufende Sitzung bleibt.
        await harness.liveActivity.endSession(startedAt: WarningFixtures.start.addingTimeInterval(-60))
        #expect(harness.controller.sessionState.isRunning)
        #expect(harness.manager.activities.count == 1)

        await harness.liveActivity.endSession(startedAt: WarningFixtures.start)
        #expect(harness.controller.sessionState == .inactive)
        #expect(harness.controller.lastSessionEnd == .manual)
        #expect(harness.warnings.sessionStore.record == nil)
        #expect(harness.manager.activities.isEmpty)
    }

    @Test func hintCountResetsWithTheNextSession() async {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 40))
        let harness = LiveActivityHarness(cameras: [camera])
        await harness.launch()
        await harness.controller.startSession(travelMode: .walking)
        harness.warnings.location.send(origin, to: .session(.walking))
        #expect(await eventually { harness.controller.sessionHintCount == 1 })
        harness.controller.stopSession()
        #expect(harness.controller.sessionHintCount == 0)
        #expect(harness.controller.lastSessionHintAt == nil)
        #expect(harness.warnings.sessionStore.hintCount == 0)

        await harness.controller.startSession(travelMode: .walking)
        await harness.liveActivity.sync()
        #expect(harness.manager.only?.state == ContentState(status: .starting))
    }
}
