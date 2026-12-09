import Foundation
import LBDomain
import Observation

/// Zustand und Ablauf der experimentellen Kamerabrillen-Suche im Vordergrund.
@MainActor
@Observable
public final class GlassesScanModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case scanning(startedAt: Date, deadline: Date)
        case finished(GlassesScanSummary)
        case unavailable(BluetoothUnavailableReason)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var detections: [GlassesFamilyDetection] = []
    public private(set) var now: Date
    public private(set) var hasCompletedIntro: Bool
    public private(set) var showUncertainMatches: Bool
    public private(set) var offerReports: Bool
    public private(set) var recentRawLogs: [RawBLEAdvertisementLog] = []

    public let catalogVersion: String
    public var keepsScreenAwake: Bool {
        if case .scanning = phase { return true }
        return false
    }

    public var onFirstFamilyDetected: (@MainActor (GlassesFamilyDetection) -> Void)?

    private let scanner: any GlassesScanning
    private let preferences: PreferencesStore
    private let clock: any WallClock
    private let tickInterval: Duration
    private var session: GlassesScanSession
    private var timerTask: Task<Void, Never>?

    public init(
        scanner: any GlassesScanning,
        preferences: PreferencesStore,
        catalog: GlassesSignatureCatalog? = nil,
        maxDuration: TimeInterval = 30 * 60,
        tickInterval: Duration = .seconds(1),
        clock: any WallClock = SystemWallClock()
    ) {
        let resolvedCatalog = catalog ?? (try? GlassesSignatureCatalog.bundled()) ?? Self.fallbackCatalog()
        self.scanner = scanner
        self.preferences = preferences
        self.clock = clock
        self.tickInterval = tickInterval
        self.catalogVersion = resolvedCatalog.catalogVersion
        self.now = clock.now
        self.session = GlassesScanSession(catalog: resolvedCatalog, maxDuration: maxDuration)

        let prefs = preferences.glassesPreferences
        self.hasCompletedIntro = prefs.hasCompletedIntro
        self.showUncertainMatches = prefs.showUncertainMatches
        self.offerReports = prefs.offerReports
        self.recentRawLogs = scanner.recentRawLogs

        self.scanner.onStateChange = { [weak self] radio, auth in
            self?.handleScannerStateChange(radio: radio, authorization: auth)
        }
        self.scanner.onAdvertisement = { [weak self] ad in
            self?.handleAdvertisement(ad)
        }

        if let reason = Self.initialUnavailableReason(authorization: scanner.authorization, radio: scanner.radioState) {
            self.phase = .unavailable(reason)
        }
    }

    public func completeIntro(offerReports: Bool) {
        hasCompletedIntro = true
        self.offerReports = offerReports
        savePreferences()
    }

    public func setShowUncertainMatches(_ enabled: Bool) {
        showUncertainMatches = enabled
        savePreferences()
        now = clock.now
        session.updateIncludeUncertain(enabled, at: now)
        detections = session.detections
    }

    public func setOfferReports(_ enabled: Bool) {
        offerReports = enabled
        savePreferences()
    }

    public func startScan() {
        let auth = scanner.authorization
        let radio = scanner.radioState
        if let reason = Self.startBlockingReason(authorization: auth, radio: radio) {
            stopTimer()
            scanner.stopScanning()
            session.reset()
            detections = []
            phase = .unavailable(reason)
            return
        }

        now = clock.now
        session.start(at: now, includeUncertain: showUncertainMatches)
        detections = []
        if case .scanning(let startedAt, let deadline) = session.state {
            phase = .scanning(startedAt: startedAt, deadline: deadline)
        }
        scanner.startScanning()
        startTimer()
    }

    public func stopScan() {
        guard case .scanning = phase else { return }
        stopTimer()
        scanner.stopScanning()
        now = clock.now
        let summary = session.finish(reason: .userStopped, at: now)
        detections = summary.detections
        recentRawLogs = scanner.recentRawLogs
        phase = .finished(summary)
    }

    /// Beendet eine laufende Suche sofort beim echten Hintergrundwechsel der App.
    public func handleDidEnterBackground() {
        guard case .scanning = phase else { return }
        stopTimer()
        scanner.stopScanning()
        now = clock.now
        let summary = session.finish(reason: .appBackgrounded, at: now)
        detections = summary.detections
        recentRawLogs = scanner.recentRawLogs
        phase = .finished(summary)
    }

    /// Prüft nach Rückkehr aus Einstellungen oder Kontrollzentrum erneut, ob Bluetooth bereit ist.
    public func retryAvailabilityCheck() {
        guard case .unavailable = phase else { return }
        let auth = scanner.authorization
        let radio = scanner.radioState
        if let reason = Self.startBlockingReason(authorization: auth, radio: radio) {
            phase = .unavailable(reason)
            return
        }
        if radio == .poweredOn || auth == .allowed || auth == .notDetermined {
            phase = .idle
        }
    }

    public func tickNow() {
        now = clock.now
        if case .scanning = phase {
            let current = session.detections
            if current != detections {
                detections = current
            }
            let logs = scanner.recentRawLogs
            if logs.count != recentRawLogs.count || logs.first != recentRawLogs.first {
                recentRawLogs = logs
            }
        }
        if let summary = session.tick(at: now) {
            stopTimer()
            scanner.stopScanning()
            detections = summary.detections
            recentRawLogs = scanner.recentRawLogs
            phase = .finished(summary)
        }
    }

    public func clearRawLogs() {
        scanner.clearRawLogs()
        recentRawLogs = []
    }

    public func resetLocalState() {
        stopTimer()
        scanner.stopScanning()
        scanner.clearRawLogs()
        session.reset()
        detections = []
        recentRawLogs = []
        let prefs = preferences.glassesPreferences
        hasCompletedIntro = prefs.hasCompletedIntro
        showUncertainMatches = prefs.showUncertainMatches
        offerReports = prefs.offerReports
        if let reason = Self.initialUnavailableReason(authorization: scanner.authorization, radio: scanner.radioState) {
            phase = .unavailable(reason)
        } else {
            phase = .idle
        }
    }

    private func handleScannerStateChange(radio: BluetoothRadioState, authorization: BluetoothAuthorization) {
        if case .scanning = phase {
            if let reason = Self.runtimeBlockingReason(authorization: authorization, radio: radio) {
                stopTimer()
                scanner.stopScanning()
                now = clock.now
                let summary = session.finish(reason: .bluetoothUnavailable, at: now)
                detections = summary.detections
                recentRawLogs = scanner.recentRawLogs
                if summary.totalPacketCount > 0 || !summary.anonymizedHits.isEmpty {
                    phase = .finished(summary)
                } else {
                    phase = .unavailable(reason)
                }
            }
            return
        }

        // Ein abgeschlossenes Ergebnis bleibt stehen, auch wenn Bluetooth danach aus- oder
        // wieder eingeschaltet wird. Die nächste Suche prüft die Verfügbarkeit selbst.
        if case .finished = phase { return }

        if let reason = Self.initialUnavailableReason(authorization: authorization, radio: radio) {
            phase = .unavailable(reason)
        } else if case .unavailable = phase {
            phase = .idle
        }
    }

    private func handleAdvertisement(_ ad: BLEAdvertisement) {
        guard case .scanning = phase else { return }
        // Bei Dauerscan treffen hunderte Pakete je Sekunde ein. Beobachtete Werte nur ändern,
        // wenn sich wirklich etwas geändert hat; Uhr und Rohprotokoll aktualisiert der Takt.
        let newlyDetected = session.ingest(ad, includeUncertain: showUncertainMatches)
        let current = session.detections
        if current != detections {
            detections = current
        }
        if let newlyDetected {
            onFirstFamilyDetected?(newlyDetected)
        }
    }

    private func savePreferences() {
        preferences.glassesPreferences = GlassesPreferences(
            hasCompletedIntro: hasCompletedIntro,
            showUncertainMatches: showUncertainMatches,
            offerReports: offerReports
        )
    }

    private func startTimer() {
        stopTimer()
        let interval = tickInterval
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self?.tickNow()
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private static func initialUnavailableReason(
        authorization: BluetoothAuthorization,
        radio: BluetoothRadioState
    ) -> BluetoothUnavailableReason? {
        switch authorization {
        case .denied, .restricted: return .unauthorized
        case .notDetermined, .allowed: break
        }
        switch radio {
        case .unauthorized: return .unauthorized
        case .poweredOff: return .poweredOff
        case .unsupported: return .unsupported
        case .unknown, .resetting, .poweredOn: return nil
        }
    }

    private static func startBlockingReason(
        authorization: BluetoothAuthorization,
        radio: BluetoothRadioState
    ) -> BluetoothUnavailableReason? {
        switch authorization {
        case .denied, .restricted: return .unauthorized
        case .notDetermined:
            if radio == .unsupported { return .unsupported }
            if radio == .poweredOff { return .poweredOff }
            return nil
        case .allowed:
            return runtimeBlockingReason(authorization: authorization, radio: radio)
        }
    }

    private static func runtimeBlockingReason(
        authorization: BluetoothAuthorization,
        radio: BluetoothRadioState
    ) -> BluetoothUnavailableReason? {
        if authorization == .denied || authorization == .restricted || radio == .unauthorized {
            return .unauthorized
        }
        switch radio {
        case .poweredOff: return .poweredOff
        case .unsupported: return .unsupported
        case .resetting: return .resetting
        case .unknown, .poweredOn: return nil
        case .unauthorized: return .unauthorized
        }
    }

    private static func fallbackCatalog() -> GlassesSignatureCatalog {
        try! GlassesSignatureCatalog(
            schemaVersion: GlassesSignatureCatalog.supportedSchemaVersion,
            catalogVersion: "0.0.0",
            updatedAt: "2026-12-03",
            exclusions: GlassesSignatureExclusions(),
            rules: []
        )
    }
}
