import Foundation
import LBData
import LBDomain
import Observation
import OSLog

/// App-Lebenszyklus: Packstart, Onboarding-Flag und Datenstand.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable, Sendable {
        case launching
        case ready(PackInfo)
        case failed(PackError)

        var generation: Int64? {
            if case .ready(let info) = self { info.generation } else { nil }
        }
    }

    public enum PackSource: Sendable {
        case live(any PackProviding)
        /// Synthetischer Datenstand ohne PackManager-Aufruf (UI-Tests, Previews).
        case fixture(PackInfo)
    }

    public enum UpdateCheckOutcome: Equatable, Sendable {
        case upToDate
        case updated
        /// Keine Update-Adresse konfiguriert.
        case disabled
        /// Neueres Packformat verfügbar, nur per App-Update nutzbar.
        case appUpdateRequired
        case skipped
    }

    public enum UpdateCheckStatus: Equatable, Sendable {
        case idle
        case checking
        case finished(UpdateCheckOutcome)
        case failed(PackError)
    }

    /// Mindestabstand automatischer Prüfungen innerhalb eines Prozesses; der PackManager
    /// erzwingt denselben Abstand zusätzlich über Neustarts hinweg.
    public static let automaticCheckInterval: TimeInterval = 24 * 60 * 60
    /// Kürzeres Rückfallintervall nach einem fehlgeschlagenen automatischen Abruf.
    public static let failedCheckRetryInterval: TimeInterval = 15 * 60

    public private(set) var phase: Phase = .launching {
        didSet {
            if let generation = packGeneration, generation != oldValue.generation {
                onPackChanged?()
            }
        }
    }
    /// Wird aufgerufen, sobald eine andere Pack-Generation aktiv ist (Start, Update, Neuaufbau),
    /// z. B. damit die Hinweise ihre Planung erneuern.
    @ObservationIgnored public var onPackChanged: (@MainActor () -> Void)?
    public private(set) var hasCompletedOnboarding: Bool
    /// Einführung aus „Mehr“ erneut zeigen, ohne das Flag zurückzusetzen.
    public var isReplayingOnboarding = false
    public private(set) var manualCheck: UpdateCheckStatus = .idle
    public private(set) var appUpdateRequired = false
    public private(set) var storageBytes: Int64?
    public private(set) var lastSuccessfulCheck: Date?
    public private(set) var updatesConfigured = false

    @ObservationIgnored private let source: PackSource
    @ObservationIgnored private let preferences: PreferencesStore
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var lastAutomaticCheck: Date?
    @ObservationIgnored private var lastAutomaticCheckSucceeded = false
    @ObservationIgnored private let logger = Logger(subsystem: "app.littlebrother", category: "app")

    public init(source: PackSource, preferences: PreferencesStore, clock: any WallClock = SystemWallClock()) {
        self.source = source
        self.preferences = preferences
        self.clock = clock
        self.hasCompletedOnboarding = preferences.hasCompletedOnboarding
    }

    public var packInfo: PackInfo? {
        if case .ready(let info) = phase { info } else { nil }
    }

    /// Ändert sich bei jedem Packwechsel; Screens laden daraufhin neu.
    public var packGeneration: Int64? { packInfo?.generation }

    /// Grenze je nach Update-Weg: 7 Tage mit Netz-Updates, sonst 60 (`PackInfo.isStale`).
    public var isDataStale: Bool { packInfo?.isStale(now: clock.now, remoteUpdates: updatesConfigured) ?? false }

    public var isFixture: Bool {
        if case .fixture = source { true } else { false }
    }

    // MARK: Start

    /// Einmaliger Start: aktive Generation öffnen oder Seed installieren. Wartet nie auf das Netz.
    public func start() async {
        guard !didStart else { return }
        didStart = true
        await bootstrap()
    }

    public func retry() async {
        await bootstrap()
    }

    /// Verwirft heruntergeladene Generationen und installiert den Seed neu.
    public func reinstallSeed() async {
        switch source {
        case .fixture(let info):
            phase = .ready(info)
        case .live(let pack):
            phase = .launching
            do {
                phase = .ready(try await pack.reinstallSeed())
            } catch {
                fail(with: error)
            }
        }
    }

    private func bootstrap() async {
        switch source {
        case .fixture(let info):
            phase = .ready(info)
        case .live(let pack):
            phase = .launching
            do {
                let info = try await pack.bootstrap()
                updatesConfigured = await pack.isRemoteUpdateConfigured()
                phase = .ready(info)
            } catch {
                fail(with: error)
            }
        }
    }

    private func fail(with error: any Error) {
        let packError = (error as? PackError) ?? .noActivePack
        logger.error("Packstart fehlgeschlagen: \(packError.diagnosticCode, privacy: .public)")
        phase = .failed(packError)
    }

    // MARK: Onboarding und Einstellungen

    public func completeOnboarding() {
        preferences.hasCompletedOnboarding = true
        hasCompletedOnboarding = true
        isReplayingOnboarding = false
    }

    public func replayOnboarding() {
        isReplayingOnboarding = true
    }

    /// Nach einem Datenschutz-Reset neu aus dem `PreferencesStore` lesen.
    public func reloadPreferences() {
        hasCompletedOnboarding = preferences.hasCompletedOnboarding
        isReplayingOnboarding = false
    }

    // MARK: Updates

    /// Automatische Prüfung nach Anzeige der Oberfläche; höchstens einmal pro Tag (bei Fehler
    /// erneuter Versuch nach `failedCheckRetryInterval`) und still bei Fehlern.
    public func automaticUpdateCheckIfDue() async {
        guard case .live(let pack) = source, packInfo != nil else { return }
        let now = clock.now
        let interval = lastAutomaticCheckSucceeded ? Self.automaticCheckInterval : Self.failedCheckRetryInterval
        if let last = lastAutomaticCheck, now.timeIntervalSince(last) < interval { return }
        lastAutomaticCheck = now
        do {
            apply(try await pack.checkForUpdate(force: false))
            lastAutomaticCheckSucceeded = true
        } catch is CancellationError {
            lastAutomaticCheck = nil
        } catch {
            lastAutomaticCheckSucceeded = false
            let code = (error as? PackError)?.diagnosticCode ?? "unknown"
            logger.notice("Automatische Packprüfung fehlgeschlagen: \(code, privacy: .public)")
        }
    }

    /// „Jetzt prüfen“: erzwungene Prüfung mit sichtbarem Ergebnis.
    public func checkForUpdatesNow() async {
        guard manualCheck != .checking else { return }
        guard case .live(let pack) = source else {
            manualCheck = .finished(.disabled)
            return
        }
        manualCheck = .checking
        do {
            let result = try await pack.checkForUpdate(force: true)
            apply(result)
            manualCheck = .finished(Self.outcome(of: result))
        } catch {
            manualCheck = .failed((error as? PackError) ?? .network("unknown"))
        }
        await refreshStorageInfo()
    }

    public func refreshStorageInfo() async {
        guard case .live(let pack) = source else {
            storageBytes = nil
            lastSuccessfulCheck = nil
            updatesConfigured = false
            return
        }
        storageBytes = await pack.storageSizeBytes()
        lastSuccessfulCheck = await pack.lastSuccessfulCheck()
        updatesConfigured = await pack.isRemoteUpdateConfigured()
    }

    private func apply(_ result: PackUpdateResult) {
        switch result {
        case .updated(let info), .upToDate(let info):
            phase = .ready(info)
        case .appUpdateRequired:
            appUpdateRequired = true
        case .skipped, .disabled:
            break
        }
    }

    private static func outcome(of result: PackUpdateResult) -> UpdateCheckOutcome {
        switch result {
        case .upToDate: .upToDate
        case .updated: .updated
        case .disabled: .disabled
        case .appUpdateRequired: .appUpdateRequired
        case .skipped: .skipped
        }
    }

    // MARK: Diagnose

    /// Kopierbarer Diagnosetext. Enthält bewusst keine Koordinaten, Kamera-IDs oder URLs.
    public func diagnosticsReport(appVersion: String, systemVersion: String) -> String {
        let iso = ISO8601DateFormatter()
        let created = iso.string(from: clock.now)
        var lines = [
            String(localized: "LittleBrother – Diagnose"),
            String(localized: "App: \(appVersion)"),
            String(localized: "System: \(systemVersion)"),
            String(localized: "Erstellt: \(created)"),
        ]
        switch phase {
        case .launching:
            lines.append(String(localized: "Zustand: Start läuft"))
        case .ready(let info):
            lines.append(String(localized: "Zustand: bereit"))
            lines.append(contentsOf: Self.describe(info, iso: iso))
        case .failed(let error):
            lines.append(String(localized: "Zustand: Fehler (\(error.diagnosticCode))"))
        }
        lines.append(String(localized: "Enthält keine Standortdaten."))
        return lines.joined(separator: "\n")
    }

    /// Die Texte liegen wie alle `String(localized:)`-Aufrufe dieses Pakets im Katalog der App (`Bundle.main`).
    private static func describe(_ info: PackInfo, iso: ISO8601DateFormatter) -> [String] {
        let snapshot = iso.string(from: info.sourceSnapshotAt)
        return [
            String(localized: "Pack: \(info.countryCode), Generation \(info.generation), Schema \(info.packSchemaVersion)"),
            String(localized: "Datenstand: \(snapshot)"),
            String(localized: "Datensätze: \(info.recordCount)"),
            String(localized: "Herkunft: \(info.origin.rawValue)"),
        ]
    }
}
