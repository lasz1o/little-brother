import Foundation
import LBAppCore
import LBData
import LBDomain

/// Kameradatenquelle des Fixture-Modus für Startfehler und „Jetzt prüfen“ (`-LBFixtureLaunchFailure`,
/// `-LBFixtureUpdates`). Liefert den Beispiel-Datenstand ohne Datei und ohne Netz.
actor FixturePackProvider: PackProviding {
    private var info: PackInfo
    private var failure: PackError?
    private let failsOnce: Bool
    private let updateOutcome: FixtureUpdateOutcome?
    private var lastCheck: Date?

    init(info: PackInfo, failure: PackError?, failsOnce: Bool, updateOutcome: FixtureUpdateOutcome?) {
        self.info = info
        self.failure = failure
        self.failsOnce = failsOnce
        self.updateOutcome = updateOutcome
    }

    func bootstrap() async throws -> PackInfo {
        if let failure {
            if failsOnce { self.failure = nil }
            throw failure
        }
        return info
    }

    func checkForUpdate(force: Bool) async throws -> PackUpdateResult {
        guard force else { return .skipped }
        try? await Task.sleep(for: .milliseconds(800))
        switch updateOutcome {
        case .updated:
            info = .fixture(recordCount: info.recordCount + 1)
            lastCheck = Date()
            return .updated(info)
        case .failed:
            throw PackError.network("fixture")
        case .appUpdateRequired:
            lastCheck = Date()
            return .appUpdateRequired
        case .upToDate, nil:
            lastCheck = Date()
            return .upToDate(info)
        }
    }

    func reinstallSeed() async throws -> PackInfo {
        failure = nil
        return info
    }

    func storageSizeBytes() async -> Int64 { 1_744_896 }
    func lastSuccessfulCheck() async -> Date? { lastCheck }
    func isRemoteUpdateConfigured() async -> Bool { updateOutcome != nil }
}
