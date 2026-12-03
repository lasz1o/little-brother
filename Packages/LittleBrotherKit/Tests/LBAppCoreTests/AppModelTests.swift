import Foundation
import LBData
import LBDomain
import Testing
@testable import LBAppCore

@MainActor
@Suite("AppModel")
struct AppModelTests {
    let defaults = TestDefaults()
    let clock = ModelTestClock()

    private func makeModel(_ pack: FakePackProvider) -> AppModel {
        AppModel(source: .live(pack), preferences: defaults.preferences, clock: clock)
    }

    @Test("Start installiert über den Packanbieter genau einmal")
    func startBootstrapsOnce() async {
        let info = packInfo(generation: 1)
        let pack = FakePackProvider(bootstrap: [.success(info)])
        let model = makeModel(pack)
        #expect(model.phase == .launching)
        await model.start()
        await model.start()
        #expect(model.phase == .ready(info))
        #expect(model.packGeneration == 1)
        #expect(await pack.bootstrapCalls == 1)
    }

    @Test("Fehler → Erneut versuchen bzw. Daten neu aufbauen")
    func failureRecovery() async {
        let info = packInfo(generation: 2)
        let pack = FakePackProvider(
            bootstrap: [.failure(.hashMismatch), .failure(.databaseInvalid("x")), .success(info)],
            reinstall: .success(info)
        )
        let model = makeModel(pack)
        await model.start()
        #expect(model.phase == .failed(.hashMismatch))

        await model.retry()
        #expect(model.phase == .failed(.databaseInvalid("x")))

        await model.reinstallSeed()
        #expect(model.phase == .ready(info))
        #expect(await pack.reinstallCalls == 1)
        #expect(await pack.bootstrapCalls == 2)
    }

    @Test("Fixture-Modus: synthetischer Datenstand ohne Packanbieter")
    func fixtureMode() async {
        let info = PackInfo.fixture(recordCount: 60, now: clock.now)
        let model = AppModel(source: .fixture(info), preferences: defaults.preferences, clock: clock)
        await model.start()
        #expect(model.phase == .ready(info))
        #expect(model.isFixture)
        #expect(!model.isDataStale)
        await model.checkForUpdatesNow()
        #expect(model.manualCheck == .finished(.disabled))
        await model.refreshStorageInfo()
        #expect(model.updatesConfigured == false)
    }

    @Test("Automatische Prüfung höchstens einmal pro Tag und nur mit aktivem Pack")
    func automaticCheckOncePerDay() async {
        let pack = FakePackProvider(bootstrap: [.success(packInfo(generation: 1))])
        let model = makeModel(pack)
        await model.automaticUpdateCheckIfDue()
        #expect(await pack.updateCalls.isEmpty)

        await model.start()
        await model.automaticUpdateCheckIfDue()
        await model.automaticUpdateCheckIfDue()
        #expect(await pack.updateCalls == [false])

        clock.advance(by: 25 * 60 * 60)
        await model.automaticUpdateCheckIfDue()
        #expect(await pack.updateCalls == [false, false])
    }

    @Test("Fehlgeschlagene automatische Prüfung wird nach kurzem Intervall erneut versucht")
    func failedAutomaticCheckRetriesSooner() async {
        let pack = FakePackProvider(
            bootstrap: [.success(packInfo(generation: 1))],
            updates: [.failure(.network("offline")), .success(.upToDate(packInfo(generation: 1)))]
        )
        let model = makeModel(pack)
        await model.start()

        await model.automaticUpdateCheckIfDue()
        await model.automaticUpdateCheckIfDue()
        #expect(await pack.updateCalls == [false])

        clock.advance(by: AppModel.failedCheckRetryInterval + 1)
        await model.automaticUpdateCheckIfDue()
        #expect(await pack.updateCalls == [false, false])

        // Nach dem Erfolg gilt wieder das 24-Stunden-Intervall.
        clock.advance(by: 60 * 60)
        await model.automaticUpdateCheckIfDue()
        #expect(await pack.updateCalls == [false, false])
    }

    @Test("Automatische Prüfung übernimmt eine neue Generation und meldet nötige App-Updates")
    func automaticCheckAppliesResult() async {
        let updated = packInfo(generation: 5)
        let pack = FakePackProvider(
            bootstrap: [.success(packInfo(generation: 1))],
            updates: [.success(.updated(updated)), .success(.appUpdateRequired)]
        )
        let model = makeModel(pack)
        await model.start()
        await model.automaticUpdateCheckIfDue()
        #expect(model.packGeneration == 5)
        clock.advance(by: 25 * 60 * 60)
        await model.automaticUpdateCheckIfDue()
        #expect(model.appUpdateRequired)
        #expect(model.packGeneration == 5)
    }

    @Test("Jeder Generationswechsel meldet sich genau einmal bei onPackChanged")
    func packChangeNotification() async {
        let pack = FakePackProvider(
            bootstrap: [.success(packInfo(generation: 1))],
            updates: [.success(.upToDate(packInfo(generation: 1))), .success(.updated(packInfo(generation: 2)))]
        )
        let model = makeModel(pack)
        var notifications = 0
        model.onPackChanged = { notifications += 1 }
        await model.start()
        #expect(notifications == 1)
        await model.checkForUpdatesNow()
        #expect(notifications == 1)
        await model.checkForUpdatesNow()
        #expect(notifications == 2)
    }

    @Test("Manuelle Prüfung erzwingt den Abruf und zeigt Ergebnis bzw. Fehler")
    func manualCheck() async {
        let updated = packInfo(generation: 9)
        let pack = FakePackProvider(
            bootstrap: [.success(packInfo(generation: 1))],
            updates: [.success(.updated(updated)), .failure(.network("offline")), .success(.upToDate(updated))]
        )
        let model = makeModel(pack)
        await model.start()

        await model.checkForUpdatesNow()
        #expect(model.manualCheck == .finished(.updated))
        #expect(model.phase == .ready(updated))
        #expect(model.storageBytes == 4_096)
        #expect(model.updatesConfigured)

        await model.checkForUpdatesNow()
        #expect(model.manualCheck == .failed(.network("offline")))
        #expect(model.phase == .ready(updated))

        await model.checkForUpdatesNow()
        #expect(model.manualCheck == .finished(.upToDate))
        #expect(await pack.updateCalls == [true, true, true])
    }

    @Test("Datenstand gilt nach sieben Tagen als veraltet")
    func staleness() async {
        let snapshot = clock.now
        let pack = FakePackProvider(bootstrap: [.success(packInfo(generation: 1, snapshot: snapshot))])
        let model = makeModel(pack)
        await model.start()
        #expect(!model.isDataStale)
        clock.advance(by: 7 * 24 * 60 * 60 + 1)
        #expect(model.isDataStale)
    }

    @Test("Ohne Netz-Updates gilt der Datenstand erst nach 60 Tagen als veraltet")
    func stalenessWithoutRemoteUpdates() async {
        let snapshot = clock.now
        let pack = FakePackProvider(bootstrap: [.success(packInfo(generation: 1, snapshot: snapshot))], remoteConfigured: false)
        let model = makeModel(pack)
        await model.start()
        #expect(!model.updatesConfigured)
        clock.advance(by: 30 * 24 * 60 * 60)
        #expect(!model.isDataStale)
        clock.advance(by: 30 * 24 * 60 * 60 + 1)
        #expect(model.isDataStale)
    }

    @Test("Onboarding-Flag wird gespeichert und nach Reset neu gelesen")
    func onboardingFlag() {
        let pack = FakePackProvider(bootstrap: [])
        let model = makeModel(pack)
        #expect(!model.hasCompletedOnboarding)
        model.completeOnboarding()
        #expect(defaults.preferences.hasCompletedOnboarding)
        #expect(makeModel(pack).hasCompletedOnboarding)

        model.replayOnboarding()
        #expect(model.isReplayingOnboarding)
        #expect(model.hasCompletedOnboarding)

        defaults.preferences.resetAll()
        model.reloadPreferences()
        #expect(!model.hasCompletedOnboarding)
        #expect(!model.isReplayingOnboarding)
    }

    @Test("Diagnose enthält Zustand und Fehlerart, aber keine Freitexte")
    func diagnostics() async {
        let pack = FakePackProvider(bootstrap: [.failure(.network("https://example.org/v1/packs/DE/manifest.json"))])
        let model = makeModel(pack)
        await model.start()
        let report = model.diagnosticsReport(appVersion: "0.1 (1)", systemVersion: "iOS 26.0")
        #expect(report.contains("Fehler (network)"))
        #expect(!report.contains("example.org"))
        #expect(report.contains("Enthält keine Standortdaten."))
        #expect(PackError.downgrade(current: 5, offered: 3).diagnosticCode == "downgrade(5->3)")
        #expect(PackError.limitExceeded("zu groß").diagnosticCode == "limitExceeded")
    }
}
