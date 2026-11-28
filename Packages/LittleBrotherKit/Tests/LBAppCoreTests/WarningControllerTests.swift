import Foundation
import LBDomain
import Testing
@testable import LBAppCore

@MainActor
final class ControllerHarness {
    let clock = TestClock()
    let preferences: PreferencesStore
    let sessionStore: WarningSessionStore
    let location: FakeLocation
    let monitor = PreviewRegionMonitor()
    let notifier: FakeNotifier
    let system = PreviewSystemConditions()
    let cooldowns = InMemoryCooldownStore()
    let sleeper = TestSleeper()
    let controller: WarningController

    init(
        cameras: [Camera],
        settings: WarningSettings = .default,
        access: LocationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: true),
        position: Coordinate? = WarningFixtures.origin,
        notifications: NotificationAuthorization = .authorized,
        session: WarningSessionRecord? = nil,
        store: (any CameraQuerying)? = nil,
        prepareCameraData: @escaping @Sendable () async -> Bool = { true }
    ) {
        let defaults = WarningFixtures.defaults()
        preferences = PreferencesStore(defaults: defaults)
        preferences.warningSettings = settings
        sessionStore = WarningSessionStore(defaults: defaults)
        sessionStore.record = session
        location = FakeLocation(access: access, position: position, clock: clock)
        notifier = FakeNotifier(authorization: notifications)
        let sleeper = sleeper
        controller = WarningController(
            preferences: preferences,
            cameras: store ?? InMemoryCameraStore(cameras: cameras),
            platform: WarningPlatform(
                location: location,
                liveLocation: location,
                sessions: location,
                regionMonitor: monitor,
                notifier: notifier,
                system: system
            ),
            cooldownStore: cooldowns,
            sessionStore: sessionStore,
            prepareCameraData: prepareCameraData,
            clock: clock,
            calendar: WarningFixtures.calendar,
            sleep: { try await sleeper.sleep($0) }
        )
    }

    func settle() async {
        await controller.waitUntilIdle()
    }
}

@Suite("WarningController – Unterwegs-Sitzung")
@MainActor
struct WarningControllerSessionTests {
    let origin = WarningFixtures.origin

    @Test func startSessionHoldsSessionsPersistsFlagAndDeliversHints() async {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 40))
        let harness = ControllerHarness(cameras: [camera])
        let controller = harness.controller

        let result = await controller.startSession(travelMode: .cycling)
        #expect(result == .started)
        #expect(harness.location.held == [.travel])
        #expect(harness.location.requestedProfiles == [.session(.cycling)])
        #expect(harness.sessionStore.record == WarningSessionRecord(
            startedAt: harness.clock.now,
            travelMode: .cycling,
            duration: WarningSessionDuration.default.seconds
        ))
        #expect(harness.preferences.warningSettings.travelMode == .cycling)
        #expect(controller.sessionEndsAt == harness.clock.now.addingTimeInterval(WarningSessionDuration.default.seconds))
        #expect(controller.sessionState == .starting(travelMode: .cycling))
        #expect(await eventually {
            harness.sleeper.pendingDurations == [.seconds(WarningSessionDuration.default.seconds)]
        })

        harness.location.send(origin, to: .session(.cycling))
        #expect(await eventually { await harness.notifier.alerts.count == 1 })
        #expect(await eventually { controller.sessionState == .active(since: WarningFixtures.start, travelMode: .cycling) })
        #expect(await eventually { controller.lastEvaluation?.outcome == .delivered })
        #expect(controller.lastFixAccuracy == 10)
    }

    /// Mitteilungen im Hintergrund ausgeschaltet → der nächste gescheiterte Hinweis zeigt die Einschränkung.
    @Test func failedDeliveryRereadsNotificationPermission() async {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 40))
        let harness = ControllerHarness(cameras: [camera])
        let controller = harness.controller
        #expect(await controller.startSession(travelMode: .walking) == .started)

        await harness.notifier.setAuthorization(.denied)
        await harness.notifier.failNext(1)
        harness.location.send(origin, to: .session(.walking))
        #expect(await eventually { controller.lastEvaluation?.outcome == .deliveryFailed })
        #expect(await eventually { controller.notificationAuthorization == .denied })
        #expect(await eventually { controller.sessionState.limitations.contains(.notificationsDenied) })
    }

    @Test func startSessionRequestsMissingPermissions() async {
        let harness = ControllerHarness(
            cameras: [],
            access: LocationAccess(authorization: .notDetermined, isFullAccuracy: true),
            notifications: .notDetermined
        )
        #expect(await harness.controller.startSession(travelMode: .walking) == .started)
        #expect(harness.location.whenInUseRequests == 1)
        #expect(await harness.notifier.requestCount == 1)
        #expect(harness.controller.notificationAuthorization == .authorized)
    }

    @Test func deniedPermissionsPreventTheSession() async {
        let denied = ControllerHarness(cameras: [], access: LocationAccess(authorization: .denied, isFullAccuracy: true))
        #expect(await denied.controller.startSession(travelMode: .walking) == .locationDenied)
        #expect(denied.location.held.isEmpty)
        #expect(denied.sessionStore.record == nil)

        let noNotifications = ControllerHarness(cameras: [], notifications: .denied)
        #expect(await noNotifications.controller.startSession(travelMode: .walking) == .notificationsDenied)
        #expect(noNotifications.location.held.isEmpty)

        let disabled = ControllerHarness(cameras: [], settings: WarningSettings(isEnabled: false))
        #expect(await disabled.controller.startSession(travelMode: .walking) == .disabled)
    }

    @Test func stopSessionReleasesEverything() async {
        let harness = ControllerHarness(cameras: [])
        await harness.controller.startSession(travelMode: .walking)
        harness.controller.stopSession()
        #expect(harness.location.held.isEmpty)
        #expect(harness.sessionStore.record == nil)
        #expect(harness.controller.sessionState == .inactive)
        #expect(harness.controller.lastSessionEnd == .manual)
        #expect(await eventually { harness.location.terminatedStreams == 1 })
        #expect(await eventually { harness.sleeper.pendingDurations.isEmpty })
    }

    @Test func endSessionBeforeTerminationClearsSessionSoNextLaunchDoesNotResume() async {
        let harness = ControllerHarness(cameras: [])
        await harness.controller.startSession(travelMode: .walking)
        harness.sessionStore.hintCount = 3

        harness.controller.endSessionBeforeTermination()

        #expect(harness.sessionStore.record == nil)
        #expect(harness.sessionStore.hintCount == 0)
        #expect(harness.controller.sessionState == .inactive)
        #expect(harness.location.held.isEmpty)

        // Beim nächsten App-Start darf die zuvor weggewischte Sitzung nicht still wieder anlaufen.
        let relaunched = WarningController(
            preferences: harness.preferences,
            cameras: InMemoryCameraStore(cameras: []),
            platform: WarningPlatform(
                location: harness.location,
                liveLocation: harness.location,
                sessions: harness.location,
                regionMonitor: harness.monitor,
                notifier: harness.notifier,
                system: harness.system
            ),
            cooldownStore: harness.cooldowns,
            sessionStore: harness.sessionStore,
            clock: harness.clock,
            calendar: WarningFixtures.calendar
        )
        relaunched.resumeAfterLaunch()
        #expect(relaunched.sessionState == .inactive)
        #expect(harness.location.held.isEmpty)
    }

    @Test func endSessionBeforeTerminationKeepsPassiveMonitoringEnabled() async {
        let harness = ControllerHarness(
            cameras: [WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 50))],
            access: LocationAccess(authorization: .always, isFullAccuracy: true)
        )
        _ = await harness.controller.enablePassive()
        _ = await harness.controller.startSession(travelMode: .cycling)

        harness.controller.endSessionBeforeTermination()

        #expect(harness.controller.sessionState == .inactive)
        #expect(harness.sessionStore.record == nil)
        #expect(harness.controller.settings.passiveMonitoringEnabled)
        #expect(!harness.location.held.contains(.travel))
        #expect(harness.location.held.contains(.passive))
    }

    @Test func autoStopAfterSelectedDurationByTimer() async {
        let harness = ControllerHarness(cameras: [])
        await harness.controller.startSession(travelMode: .driving, duration: .hours1)
        #expect(harness.preferences.warningSettings.sessionDuration == .hours1)
        #expect(harness.controller.sessionEndsAt == WarningFixtures.start.addingTimeInterval(WarningSessionDuration.hours1.seconds))
        #expect(await eventually { harness.sleeper.pendingDurations == [.seconds(WarningSessionDuration.hours1.seconds)] })
        harness.sleeper.fire(.seconds(WarningSessionDuration.hours1.seconds))
        #expect(await eventually { harness.controller.sessionState == .inactive })
        #expect(harness.controller.sessionEndsAt == nil)
        #expect(harness.controller.lastSessionEnd == .timeLimit)
        #expect(harness.sessionStore.record == nil)
        #expect(harness.location.held.isEmpty)
    }

    @Test func autoStopAfterSelectedDurationOnNextFix() async {
        let harness = ControllerHarness(cameras: [])
        await harness.controller.startSession(travelMode: .walking, duration: .hours2)
        harness.clock.advance(by: WarningSessionDuration.hours2.seconds + 1)
        harness.location.send(origin, to: .session(.walking))
        #expect(await eventually { harness.controller.sessionState == .inactive })
        #expect(harness.controller.lastSessionEnd == .timeLimit)
    }

    @Test func legacySessionRecordWithoutDurationDecodesToMaximum() throws {
        let json = #"{"startedAt":0,"travelMode":"walking"}"#
        let decoded = try JSONDecoder().decode(WarningSessionRecord.self, from: Data(json.utf8))
        #expect(decoded.duration == WarningController.maximumSessionDuration)
    }

    @Test func revokedAuthorizationStopsTheSession() async {
        let harness = ControllerHarness(cameras: [])
        await harness.controller.startSession(travelMode: .walking)
        harness.location.change(LocationAccess(authorization: .denied, isFullAccuracy: true))
        #expect(await eventually { harness.controller.sessionState == .inactive })
        #expect(harness.controller.lastSessionEnd == .authorizationRevoked)

        let viaUpdate = ControllerHarness(cameras: [])
        await viaUpdate.controller.startSession(travelMode: .walking)
        viaUpdate.location.send(nil, to: .session(.walking), conditions: .authorizationDeniedGlobally)
        #expect(await eventually { viaUpdate.controller.sessionState == .inactive })
        #expect(viaUpdate.controller.lastSessionEnd == .authorizationRevoked)
    }

    @Test func limitedConditionsAreReported() async {
        let harness = ControllerHarness(cameras: [])
        await harness.controller.startSession(travelMode: .walking)
        harness.location.send(nil, to: .session(.walking), conditions: [.accuracyLimited, .locationUnavailable])
        #expect(await eventually {
            harness.controller.sessionState.limitations == [.approximateLocation, .locationUnavailable]
        })
        harness.location.send(origin, to: .session(.walking), conditions: .stationary)
        #expect(await eventually { harness.controller.sessionState == .active(since: WarningFixtures.start, travelMode: .walking) })
        #expect(harness.controller.isStationary)
    }

    @Test func missingCameraDataLimitsTheSession() async {
        let harness = ControllerHarness(cameras: [])
        let failing = WarningController(
            preferences: harness.preferences,
            cameras: FailingCameraStore(),
            platform: WarningPlatform(
                location: harness.location,
                liveLocation: harness.location,
                sessions: harness.location,
                regionMonitor: harness.monitor,
                notifier: harness.notifier,
                system: harness.system
            ),
            cooldownStore: harness.cooldowns,
            sessionStore: harness.sessionStore,
            clock: harness.clock,
            calendar: WarningFixtures.calendar
        )
        await failing.startSession(travelMode: .walking)
        harness.location.send(origin, to: .session(.walking))
        #expect(await eventually { failing.sessionState.limitations.contains(.dataUnavailable) })
    }

    @Test func policyExcludedCamerasProduceNoHints() async {
        let traffic = WarningFixtures.camera(1, at: origin, zone: .traffic)
        let alpr = WarningFixtures.camera(2, at: origin, alpr: .yes)
        let nearBlitzer = WarningFixtures.camera(3, at: origin, hintPolicy: .suppressedNearEnforcement)
        let harness = ControllerHarness(cameras: [traffic, alpr, nearBlitzer])
        await harness.controller.startSession(travelMode: .driving)
        harness.location.send(origin, to: .session(.driving))
        #expect(await eventually { harness.controller.lastEvaluation?.outcome == .noHits })
        #expect(await harness.notifier.attempts == 0)
    }

    // MARK: Wiederaufnahme

    @Test func resumeRejoinsTheSessionSynchronously() async {
        let record = WarningSessionRecord(startedAt: WarningFixtures.start.addingTimeInterval(-3_600), travelMode: .walking)
        let harness = ControllerHarness(cameras: [], session: record)
        harness.controller.resumeAfterLaunch()
        // Ohne vorheriges `await`: Die Sitzungen müssen beim Start sofort gehalten werden.
        #expect(harness.location.held == [.travel])
        #expect(harness.location.requestedProfiles == [.session(.walking)])
        #expect(harness.controller.sessionState == .starting(travelMode: .walking))
        #expect(await eventually {
            harness.sleeper.pendingDurations == [.seconds(WarningController.maximumSessionDuration - 3_600)]
        })

        harness.controller.resumeAfterLaunch()
        #expect(harness.location.beginCalls == [.travel])
    }

    @Test func resumeDropsExpiredOrUnauthorizedSessions() async {
        let expired = WarningSessionRecord(
            startedAt: WarningFixtures.start.addingTimeInterval(-WarningController.maximumSessionDuration - 1),
            travelMode: .walking
        )
        let old = ControllerHarness(cameras: [], session: expired)
        old.controller.resumeAfterLaunch()
        #expect(old.location.held.isEmpty)
        #expect(old.sessionStore.record == nil)
        #expect(old.controller.lastSessionEnd == .timeLimit)

        let expiredCustom = WarningSessionRecord(
            startedAt: WarningFixtures.start.addingTimeInterval(-WarningSessionDuration.hours1.seconds - 1),
            travelMode: .walking,
            duration: WarningSessionDuration.hours1.seconds
        )
        let customOld = ControllerHarness(cameras: [], session: expiredCustom)
        customOld.controller.resumeAfterLaunch()
        #expect(customOld.location.held.isEmpty)
        #expect(customOld.controller.lastSessionEnd == .timeLimit)

        let current = WarningSessionRecord(startedAt: WarningFixtures.start, travelMode: .walking)
        let denied = ControllerHarness(
            cameras: [],
            access: LocationAccess(authorization: .denied, isFullAccuracy: true),
            session: current
        )
        denied.controller.resumeAfterLaunch()
        #expect(denied.location.held.isEmpty)
        #expect(denied.sessionStore.record == nil)
        #expect(denied.controller.lastSessionEnd == .authorizationRevoked)

        let disabled = ControllerHarness(cameras: [], settings: WarningSettings(isEnabled: false), session: current)
        disabled.controller.resumeAfterLaunch()
        #expect(disabled.location.held.isEmpty)
        #expect(disabled.sessionStore.record == nil)
        #expect(disabled.controller.lastSessionEnd == .disabled)
    }

    @Test func resumeOpensCameraDataForBackgroundLaunches() async {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 40))
        let store = GatedCameraStore(cameras: [camera])
        let record = WarningSessionRecord(startedAt: WarningFixtures.start, travelMode: .walking)
        let harness = ControllerHarness(cameras: [], session: record, store: store, prepareCameraData: { store.open() })
        harness.controller.resumeAfterLaunch()
        #expect(await eventually { store.openCount == 1 })
        harness.location.send(origin, to: .session(.walking))
        #expect(await eventually { await harness.notifier.alerts.count == 1 })

        // Ohne Sitzung und passive Überwachung werden die Daten nicht angefasst.
        let idleStore = GatedCameraStore(cameras: [])
        let idle = ControllerHarness(cameras: [], store: idleStore, prepareCameraData: { idleStore.open() })
        idle.controller.resumeAfterLaunch()
        await idle.settle()
        #expect(idleStore.openCount == 0)
    }

    @Test func resumeBeforeFirstUnlockIsRepeatedWhenProtectedDataBecomesAvailable() async {
        // Vor der ersten Entsperrung liefert UserDefaults nur Standardwerte.
        let harness = ControllerHarness(cameras: [])
        harness.system.conditions = SystemConditions(
            isLowPowerModeEnabled: false,
            backgroundRefresh: .available,
            isProtectedDataAvailable: false
        )
        harness.controller.resumeAfterLaunch()
        #expect(harness.location.held.isEmpty)

        // Nach der Entsperrung sind Sitzungsflag und Einstellungen lesbar.
        harness.sessionStore.record = WarningSessionRecord(startedAt: WarningFixtures.start, travelMode: .cycling)
        harness.preferences.warningSettings = WarningSettings(passiveMonitoringEnabled: true, batteryMode: .economy)
        harness.system.conditions = .unrestricted
        #expect(await eventually { harness.location.held == [.travel, .passive] })
        #expect(harness.controller.sessionState.travelMode == .cycling)
        #expect(harness.controller.settings.passiveMonitoringEnabled)
        #expect(await eventually { await harness.monitor.isStarted })

        // Weitere Systemereignisse nehmen nichts doppelt auf.
        harness.system.conditions = .unrestricted
        await harness.settle()
        #expect(harness.location.beginCalls == [.travel, .passive])
    }

    // MARK: Test und Reset

    @Test func testHintUsesTheNotifier() async {
        let harness = ControllerHarness(cameras: [])
        #expect(await harness.controller.sendTestHint())
        #expect(await harness.notifier.testHints == 1)

        let denied = ControllerHarness(cameras: [], notifications: .denied)
        #expect(await !denied.controller.sendTestHint())
        #expect(await denied.notifier.testHints == 0)
    }
}

@Suite("WarningController – passive Überwachung")
@MainActor
struct WarningControllerPassiveTests {
    let origin = WarningFixtures.origin
    let always = LocationAccess(authorization: .always, isFullAccuracy: true)

    private func settings(_ mode: BatteryMode, passive: Bool = false) -> WarningSettings {
        WarningSettings(passiveMonitoringEnabled: passive, batteryMode: mode)
    }

    /// Kamera 130 m vom Ursprung: Der Ursprung liegt in ihrer Gruppe (≥ 150 m), aber außerhalb des Radius.
    private var nearbyCamera: Camera {
        WarningFixtures.camera(1, at: WarningFixtures.offset(origin, north: 130))
    }

    @Test func enablingRequestsAlwaysHoldsSessionAndAppliesPlan() async {
        let cameras = [
            nearbyCamera,
            WarningFixtures.camera(2, at: WarningFixtures.offset(origin, east: 1_500)),
            WarningFixtures.camera(3, at: WarningFixtures.offset(origin, north: -3_000)),
        ]
        let harness = ControllerHarness(cameras: cameras, settings: settings(.economy))
        let result = await harness.controller.enablePassive()
        #expect(result == .enabled)
        #expect(harness.location.alwaysRequests == 1)
        #expect(harness.location.held == [.passive])
        #expect(harness.preferences.warningSettings.passiveMonitoringEnabled)
        #expect(await harness.monitor.isStarted)
        await harness.settle()
        let regions = await harness.monitor.regions
        #expect(regions.count == 4)
        #expect(regions.count <= MonitoringPlan.maxConditions - 1)
        #expect(harness.controller.monitoredRegionCount == 4)
        #expect(harness.controller.passiveState == .active)
        // Für die Planung genügt ein Fix bis 500 m.
        #expect(harness.location.requestedFixAccuracies.contains(500))
    }

    @Test func enablingWithoutAlwaysIsLimited() async {
        let harness = ControllerHarness(cameras: [], settings: settings(.economy))
        harness.location.alwaysResult = LocationAccess(authorization: .whenInUse, isFullAccuracy: true)
        #expect(await harness.controller.enablePassive() == .enabledWithoutAlways)
        await harness.settle()
        #expect(harness.controller.passiveState == .limited([.alwaysNotGranted]))
    }

    @Test func economyGivesAnAreaHintWhenAlreadyInsideAGroup() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.economy), access: always)
        await harness.controller.enablePassive()
        #expect(await eventually { await harness.notifier.areaHints == [1] })
        #expect(harness.location.requestedProfiles.isEmpty)
    }

    @Test func balancedTracksInsideTheGroupAndStopsOutside() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.balanced), access: always)
        await harness.controller.enablePassive()
        #expect(await eventually { harness.controller.isPassiveTracking })
        #expect(harness.location.requestedProfiles == [.passive])
        #expect(await eventually { harness.sleeper.pendingDurations == [.seconds(WarningController.balancedTrackingLimit)] })

        // Präziser Hinweis bei Annäherung, dann Verlassen der Gruppe.
        harness.location.send(nearbyCamera.coordinate, to: .passive)
        #expect(await eventually { await harness.notifier.alerts.count == 1 })
        harness.location.send(WarningFixtures.offset(origin, north: 900), to: .passive)
        #expect(await eventually { !harness.controller.isPassiveTracking })
    }

    @Test func balancedTrackingEndsAfterTenMinutes() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.balanced), access: always)
        await harness.controller.enablePassive()
        #expect(await eventually { harness.controller.isPassiveTracking })
        #expect(await eventually { !harness.sleeper.pendingDurations.isEmpty })
        harness.sleeper.fire(.seconds(WarningController.balancedTrackingLimit))
        #expect(await eventually { !harness.controller.isPassiveTracking })
        #expect(await eventually { harness.location.terminatedStreams == 1 })
    }

    @Test func preciseTracksWithoutTimeLimit() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.precise), access: always)
        await harness.controller.enablePassive()
        #expect(await eventually { harness.controller.isPassiveTracking })
        #expect(harness.sleeper.pendingDurations.isEmpty)
    }

    @Test func leavingTheRefreshRegionReplans() async throws {
        let far = WarningFixtures.offset(origin, north: 4_000)
        let harness = ControllerHarness(
            cameras: [WarningFixtures.camera(1, at: WarningFixtures.offset(origin, east: 3_000))],
            settings: settings(.economy),
            access: always
        )
        await harness.controller.enablePassive()
        await harness.settle()
        let firstRegions = await harness.monitor.regions
        let refresh = try #require(firstRegions.values.first { $0.kind == .refresh })

        harness.location.position = far
        await harness.monitor.send(RegionMonitorEvent(regionID: refresh.id, region: refresh, transition: .exited))
        #expect(await eventually { await harness.monitor.appliedDiffs.count == 2 })
        let secondRegions = await harness.monitor.regions
        let newRefresh = try #require(secondRegions.values.first { $0.kind == .refresh })
        #expect(newRefresh.id != refresh.id)
        #expect(newRefresh.center == far)
        let diff = try #require(await harness.monitor.appliedDiffs.last)
        #expect(diff.removals.contains(refresh.id))
    }

    @Test func groupEntryEventTriggersEconomyAreaHint() async throws {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.offset(origin, east: 1_500))
        let harness = ControllerHarness(cameras: [camera], settings: settings(.economy), access: always)
        await harness.controller.enablePassive()
        await harness.settle()
        #expect(await harness.notifier.areaHints.isEmpty)
        let group = try #require(await harness.monitor.regions.values.first { $0.kind != .refresh })

        harness.location.position = WarningFixtures.offset(camera.coordinate, east: -140)
        await harness.monitor.send(RegionMonitorEvent(regionID: group.id, region: group, transition: .entered))
        #expect(await eventually { await harness.notifier.areaHints == [1] })
    }

    @Test func staleEventsAreIgnored() async {
        let harness = ControllerHarness(cameras: [], settings: settings(.economy), access: always)
        await harness.controller.enablePassive()
        await harness.settle()
        await harness.monitor.send(RegionMonitorEvent(regionID: "r.r300.deadbeef", region: nil, transition: .exited))
        try? await Task.sleep(for: .milliseconds(50))
        await harness.settle()
        #expect(await harness.monitor.appliedDiffs.count == 1)
    }

    @Test func radiusChangeAndDataChangeReplan() async {
        let harness = ControllerHarness(
            cameras: [WarningFixtures.camera(1, at: WarningFixtures.offset(origin, east: 2_000))],
            settings: settings(.economy),
            access: always
        )
        await harness.controller.enablePassive()
        await harness.settle()
        harness.controller.updateSettings { $0.radius = .m300 }
        #expect(await eventually { await harness.monitor.appliedDiffs.count == 2 })
        #expect(await harness.monitor.regions.keys.contains { $0.hasPrefix("g.") && $0.contains(".r350.") })

        // Ein Wechsel des Kamerapacks plant ebenfalls neu (gleiche Daten → leerer Diff).
        harness.controller.dataDidChange()
        #expect(await eventually { await harness.monitor.appliedDiffs.count == 3 })

        // Ton und Cooldown sind für den Plan unerheblich.
        harness.controller.updateSettings { $0.playsSound = false }
        await harness.settle()
        #expect(await harness.monitor.appliedDiffs.count == 3)
        #expect(!harness.preferences.warningSettings.playsSound)
    }

    @Test func systemLimitationsAreReported() async {
        let harness = ControllerHarness(cameras: [], settings: settings(.economy), access: always)
        await harness.controller.enablePassive()
        await harness.settle()
        harness.system.conditions = SystemConditions(
            isLowPowerModeEnabled: true,
            backgroundRefresh: .denied,
            isProtectedDataAvailable: true
        )
        #expect(await eventually { harness.controller.passiveState == .limited([.lowPowerMode, .backgroundRefreshOff]) })
        await harness.monitor.send(RegionMonitorEvent(regionID: "x", region: nil, transition: .unknown, issues: [.accuracyLimited]))
        #expect(await eventually { harness.controller.passiveState.limitations.contains(.approximateLocation) })
    }

    @Test func disablingRemovesRegionsSessionHintsAndCooldowns() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.economy), access: always)
        await harness.controller.enablePassive()
        #expect(await eventually { await harness.notifier.areaHints == [1] })
        #expect(!harness.cooldowns.load(now: harness.clock.now).isEmpty)

        await harness.controller.disablePassive()
        #expect(await harness.monitor.regions.isEmpty)
        #expect(harness.location.held.isEmpty)
        #expect(await harness.notifier.removeAllCount == 1)
        #expect(harness.cooldowns.load(now: harness.clock.now).isEmpty)
        #expect(harness.controller.passiveState == .off)
        #expect(harness.controller.monitoredRegionCount == 0)
        #expect(!harness.preferences.warningSettings.passiveMonitoringEnabled)
    }

    @Test func activeSessionSuppressesPassiveTrackingAndKeepsCooldowns() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.balanced), access: always)
        await harness.controller.startSession(travelMode: .walking)
        harness.location.send(nearbyCamera.coordinate, to: .session(.walking))
        #expect(await eventually { await harness.notifier.alerts.count == 1 })
        await harness.controller.enablePassive()
        await harness.settle()
        #expect(!harness.controller.isPassiveTracking)
        await harness.controller.disablePassive()
        #expect(!harness.cooldowns.load(now: harness.clock.now).isEmpty)
    }

    @Test func locationServicesOffIsReported() async {
        let harness = ControllerHarness(cameras: [], settings: settings(.economy), access: always)
        await harness.controller.enablePassive()
        await harness.settle()
        await harness.monitor.send(RegionMonitorEvent(regionID: "x", region: nil, transition: .unknown, issues: [.locationServicesOff]))
        #expect(await eventually { harness.controller.passiveState.limitations.contains(.locationServicesOff) })
    }

    @Test func resumePlansOnceCameraDataIsOpened() async {
        let store = GatedCameraStore(cameras: [WarningFixtures.camera(1, at: WarningFixtures.offset(origin, east: 2_000))])
        let harness = ControllerHarness(
            cameras: [],
            settings: settings(.economy, passive: true),
            access: always,
            store: store,
            prepareCameraData: {
                // Erst öffnen, nachdem die erste Planung an fehlenden Daten gescheitert ist.
                while store.failedQueries == 0 { try? await Task.sleep(for: .milliseconds(5)) }
                return store.open()
            }
        )
        harness.controller.resumeAfterLaunch()
        #expect(await eventually { await harness.monitor.regions.count == 2 })
        #expect(store.failedQueries >= 1)
        #expect(store.openCount == 1)
        #expect(await eventually { harness.controller.passiveState == .active })
    }

    @Test func resumeRetakesPassiveSessionImmediately() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.economy, passive: true), access: always)
        harness.controller.resumeAfterLaunch()
        #expect(harness.location.held == [.passive])
        #expect(await eventually { await harness.monitor.isStarted })
        #expect(await eventually { await harness.monitor.regions.count == 2 })
    }

    @Test func resetStopsEverythingAndClearsLocalState() async {
        let harness = ControllerHarness(cameras: [nearbyCamera], settings: settings(.economy), access: always)
        await harness.controller.startSession(travelMode: .walking)
        harness.location.send(nearbyCamera.coordinate, to: .session(.walking))
        #expect(await eventually { await harness.notifier.alerts.count == 1 })
        await harness.controller.enablePassive()
        await harness.settle()

        await harness.controller.resetLocalState()
        #expect(harness.controller.sessionState == .inactive)
        #expect(harness.controller.passiveState == .off)
        #expect(harness.location.held.isEmpty)
        #expect(harness.sessionStore.record == nil)
        #expect(await harness.monitor.regions.isEmpty)
        #expect(await harness.notifier.removeAllCount >= 1)
        #expect(harness.cooldowns.load(now: harness.clock.now).isEmpty)
        #expect(!harness.preferences.warningSettings.passiveMonitoringEnabled)
        #expect(harness.controller.lastEvaluation == nil)
    }
}
