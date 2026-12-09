import Foundation
import LBDomain
import Testing
@testable import LBAppCore

/// Datenschutz-Reset über alle lokalen Feature-Modelle.
@MainActor
@Suite("Datenschutz-Reset")
struct LocalStateResetTests {
    @Test("Reset löscht Einstellungen, Filter, Ort, Auswahl, Sitzung und Cooldowns – Kameradaten bleiben")
    func resetClearsLocalStateAndKeepsPack() async throws {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.origin)
        let cameras = InMemoryCameraStore(cameras: [camera])
        let harness = ControllerHarness(
            cameras: [camera],
            access: LocationAccess(authorization: .always, isFullAccuracy: true)
        )
        let preferences = harness.preferences
        let info = PackInfo.fixture(recordCount: 1, now: harness.clock.now)
        let app = AppModel(source: .fixture(info), preferences: preferences, clock: harness.clock)
        await app.start()
        app.completeOnboarding()

        let map = MapModel(
            cameras: cameras,
            preferences: preferences,
            location: FixedLocationProvider(fix: fix(at: berlin)),
            debouncer: ImmediateDebouncer()
        )
        var customFilter = CameraFilter.default
        customFilter.excludedTypes = [.dome]
        map.filter = customFilter
        map.select(camera)

        let nearby = NearbyModel(
            cameras: cameras,
            preferences: preferences,
            location: FixedLocationProvider(fix: fix(at: berlin)),
            mapCenter: { berlin }
        )
        nearby.setManualPlace(ManualPlace(name: "Berliner Dom", coordinate: berlin))
        nearby.radius = .m100

        _ = await harness.controller.enablePassive()
        _ = await harness.controller.startSession(travelMode: .cycling)
        harness.controller.updateSettings { $0.playsSound = false }
        try harness.cooldowns.save(
            CooldownState(expiries: [camera.id: harness.clock.now.addingTimeInterval(600)]),
            now: harness.clock.now
        )
        preferences.glassesPreferences = GlassesPreferences(
            hasCompletedIntro: true,
            showUncertainMatches: true,
            offerReports: true
        )

        var navigationResetCount = 0
        let scanner = IdleMockGlassesScanner()
        let glasses = GlassesScanModel(scanner: scanner, preferences: preferences)
        glasses.completeIntro(offerReports: true)
        glasses.startScan()
        #expect(glasses.keepsScreenAwake)

        await LocalStateReset.perform(
            preferences: preferences,
            warnings: harness.controller,
            map: map,
            nearby: nearby,
            app: app,
            glasses: glasses,
            onResetNavigation: { navigationResetCount += 1 }
        )

        #expect(!app.hasCompletedOnboarding)
        #expect(!glasses.hasCompletedIntro)
        #expect(!glasses.keepsScreenAwake)
        #expect(preferences.glassesPreferences == .default)
        #expect(app.phase == .ready(info))
        #expect(map.filter == .default)
        #expect(map.selection == nil)
        #expect(nearby.manualPlace == nil)
        #expect(nearby.radius == .default)
        #expect(navigationResetCount == 1)
        #expect(harness.controller.sessionState == .inactive)
        #expect(harness.controller.passiveState == .off)
        #expect(harness.controller.settings == .default)
        #expect(harness.sessionStore.record == nil)
        #expect(harness.location.held.isEmpty)
        #expect(harness.cooldowns.load(now: harness.clock.now).isEmpty)
    }
}

@MainActor
private final class IdleMockGlassesScanner: GlassesScanning {
    var authorization: BluetoothAuthorization = .allowed
    var radioState: BluetoothRadioState = .poweredOn
    var onStateChange: (@MainActor (BluetoothRadioState, BluetoothAuthorization) -> Void)?
    var onAdvertisement: (@MainActor (BLEAdvertisement) -> Void)?
    var recentRawLogs: [RawBLEAdvertisementLog] = []
    func startScanning() {}
    func stopScanning() {}
    func clearRawLogs() { recentRawLogs.removeAll() }
}
