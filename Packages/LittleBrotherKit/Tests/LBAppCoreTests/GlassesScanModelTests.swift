import Foundation
import LBDomain
import Testing
@testable import LBAppCore

@MainActor
private final class MockGlassesScanner: GlassesScanning {
    var authorization: BluetoothAuthorization
    var radioState: BluetoothRadioState
    var onStateChange: (@MainActor (BluetoothRadioState, BluetoothAuthorization) -> Void)?
    var onAdvertisement: (@MainActor (BLEAdvertisement) -> Void)?
    var recentRawLogs: [RawBLEAdvertisementLog] = []
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0

    init(authorization: BluetoothAuthorization = .allowed, radioState: BluetoothRadioState = .poweredOn) {
        self.authorization = authorization
        self.radioState = radioState
    }

    func startScanning() {
        startCallCount += 1
    }

    func stopScanning() {
        stopCallCount += 1
    }

    func clearRawLogs() {
        recentRawLogs.removeAll()
    }

    func emit(_ ad: BLEAdvertisement) {
        recentRawLogs.append(
            RawBLEAdvertisementLog(
                receivedAt: ad.receivedAt,
                companyIDHex: ad.companyID.map(BLEHex.formatCompanyID),
                payloadHex: ad.manufacturerPayload.map(BLEHex.formatData),
                serviceUUIDs: ad.serviceUUIDs,
                rssi: ad.rssi,
                outcomeSummary: "raw"
            )
        )
        onAdvertisement?(ad)
    }

    func updateState(radio: BluetoothRadioState, authorization: BluetoothAuthorization) {
        self.radioState = radio
        self.authorization = authorization
        onStateChange?(radio, authorization)
    }
}

@MainActor
@Suite("Kamerabrillen: GlassesScanModel")
struct GlassesScanModelTests {
    @Test("Erzeugung prüft Zustand, legt aber noch keinen Scan an")
    func initDoesNotStartScanning() {
        let testDefaults = TestDefaults()
        let scanner = MockGlassesScanner(authorization: .notDetermined, radioState: .unknown)
        let model = GlassesScanModel(scanner: scanner, preferences: testDefaults.preferences)

        #expect(model.phase == .idle)
        #expect(!model.hasCompletedIntro)
        #expect(scanner.startCallCount == 0)
        #expect(!model.keepsScreenAwake)
    }

    @Test("Einführung speichert Berichtswahl und lässt sich später umstellen")
    func introAndPreferencesPersist() {
        let testDefaults = TestDefaults()
        let scanner = MockGlassesScanner()
        let model = GlassesScanModel(scanner: scanner, preferences: testDefaults.preferences)

        model.completeIntro(offerReports: false)
        #expect(model.hasCompletedIntro)
        #expect(!model.offerReports)
        #expect(testDefaults.preferences.glassesPreferences.offerReports == false)

        model.setOfferReports(true)
        model.setShowUncertainMatches(true)
        #expect(testDefaults.preferences.glassesPreferences.offerReports)
        #expect(testDefaults.preferences.glassesPreferences.showUncertainMatches)
    }

    @Test("Scan meldet ersten Treffer je Umfeld nur einmal, hält Bildschirm wach und endet im Hintergrund")
    func scanDetectsAndStopsOnBackground() {
        let testDefaults = TestDefaults()
        let scanner = MockGlassesScanner()
        let clock = ModelTestClock()
        let model = GlassesScanModel(scanner: scanner, preferences: testDefaults.preferences, clock: clock)

        var signaledFamilies: [GlassesVendorFamily] = []
        model.onFirstFamilyDetected = { signaledFamilies.append($0.vendorFamily) }

        model.startScan()
        #expect(model.keepsScreenAwake)
        #expect(scanner.startCallCount == 1)

        scanner.emit(BLEAdvertisement(peripheralID: UUID(), receivedAt: clock.now.addingTimeInterval(1), rssi: -68, companyID: 0x01AB))
        scanner.emit(BLEAdvertisement(peripheralID: UUID(), receivedAt: clock.now.addingTimeInterval(2), rssi: -60, companyID: 0x0D53))

        #expect(signaledFamilies == [.meta])
        #expect(model.detections.count == 1)

        clock.advance(by: 12)
        model.handleDidEnterBackground()

        #expect(!model.keepsScreenAwake)
        #expect(scanner.stopCallCount >= 1)
        if case .finished(let summary) = model.phase {
            #expect(summary.endReason == .appBackgrounded)
        } else {
            Issue.record("Erwartet .finished nach Hintergrundwechsel, erhalten: \(model.phase)")
        }
    }

    @Test("Berechtigung verweigert und Bluetooth aus werden sauber gemeldet")
    func deniedAndPoweredOffStates() {
        let testDefaults = TestDefaults()

        let deniedScanner = MockGlassesScanner(authorization: .denied, radioState: .unauthorized)
        let deniedModel = GlassesScanModel(scanner: deniedScanner, preferences: testDefaults.preferences)
        #expect(deniedModel.phase == .unavailable(.unauthorized))
        deniedModel.startScan()
        #expect(deniedScanner.startCallCount == 0)

        let offScanner = MockGlassesScanner(authorization: .allowed, radioState: .poweredOff)
        let offModel = GlassesScanModel(scanner: offScanner, preferences: TestDefaults().preferences)
        #expect(offModel.phase == .unavailable(.poweredOff))
        offScanner.updateState(radio: .poweredOn, authorization: .allowed)
        #expect(offModel.phase == .idle)
    }

    @Test("Zeitlimit über Testuhr beendet laufende Suche")
    func timeoutEndsScan() {
        let testDefaults = TestDefaults()
        let scanner = MockGlassesScanner()
        let clock = ModelTestClock()
        let model = GlassesScanModel(scanner: scanner, preferences: testDefaults.preferences, maxDuration: 60, clock: clock)

        model.startScan()
        clock.advance(by: 60)
        model.tickNow()

        #expect(!model.keepsScreenAwake)
        if case .finished(let summary) = model.phase {
            #expect(summary.endReason == .maxDurationReached)
        } else {
            Issue.record("Erwartet .finished nach Ablauf von 60 s")
        }
    }

    @Test("Ergebnis bleibt stehen, wenn Bluetooth nach dem Ende aus- und wieder eingeschaltet wird")
    func finishedSummarySurvivesRadioChanges() {
        let scanner = MockGlassesScanner()
        let clock = ModelTestClock()
        let model = GlassesScanModel(scanner: scanner, preferences: TestDefaults().preferences, clock: clock)

        model.startScan()
        scanner.emit(BLEAdvertisement(peripheralID: UUID(), receivedAt: clock.now.addingTimeInterval(1), rssi: -68, companyID: 0x01AB))
        clock.advance(by: 5)
        model.stopScan()
        guard case .finished(let summary) = model.phase else {
            Issue.record("Erwartet .finished nach stopScan")
            return
        }

        scanner.updateState(radio: .poweredOff, authorization: .allowed)
        #expect(model.phase == .finished(summary))
        scanner.updateState(radio: .poweredOn, authorization: .allowed)
        #expect(model.phase == .finished(summary))

        // Eine neue Suche prüft die Verfügbarkeit selbst.
        scanner.updateState(radio: .poweredOff, authorization: .allowed)
        model.startScan()
        #expect(model.phase == .unavailable(.poweredOff))
    }

    @Test("Übergangszustand „unbekannt“ beendet die laufende Suche nicht; Ausschalten schon")
    func unknownRadioStateKeepsScanRunning() {
        let scanner = MockGlassesScanner()
        let clock = ModelTestClock()
        let model = GlassesScanModel(scanner: scanner, preferences: TestDefaults().preferences, clock: clock)

        model.startScan()
        scanner.updateState(radio: .unknown, authorization: .allowed)
        #expect(model.keepsScreenAwake)
        scanner.updateState(radio: .poweredOn, authorization: .allowed)
        #expect(model.keepsScreenAwake)

        scanner.emit(BLEAdvertisement(peripheralID: UUID(), receivedAt: clock.now.addingTimeInterval(1), rssi: -70, companyID: 0x004C))
        clock.advance(by: 3)
        scanner.updateState(radio: .poweredOff, authorization: .allowed)
        #expect(!model.keepsScreenAwake)
        if case .finished(let summary) = model.phase {
            #expect(summary.endReason == .bluetoothUnavailable)
        } else {
            Issue.record("Erwartet .finished mit Grund bluetoothUnavailable, erhalten: \(model.phase)")
        }
    }

    @Test("Pakete ohne Treffer ändern die beobachteten Werte nicht; Uhr und Rohprotokoll folgen dem Takt")
    func unrelatedPacketsDoNotTouchObservedState() {
        let scanner = MockGlassesScanner()
        let clock = ModelTestClock()
        let model = GlassesScanModel(scanner: scanner, preferences: TestDefaults().preferences, clock: clock)

        model.startScan()
        let startedNow = model.now
        for i in 0..<20 {
            scanner.emit(
                BLEAdvertisement(
                    peripheralID: UUID(),
                    receivedAt: clock.now.addingTimeInterval(Double(i) * 0.05),
                    rssi: -70,
                    companyID: 0x004C
                )
            )
        }
        #expect(model.detections.isEmpty)
        #expect(model.now == startedNow)
        #expect(model.recentRawLogs.isEmpty)

        clock.advance(by: 1)
        model.tickNow()
        #expect(model.now == clock.now)
        #expect(model.recentRawLogs.count == 20)
    }
}
