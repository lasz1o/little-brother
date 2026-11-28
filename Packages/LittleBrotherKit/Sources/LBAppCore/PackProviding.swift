import Foundation
import LBData
import LBDomain

/// Packverwaltung aus Sicht der Oberfläche. `PackManager` ist die Produktivimplementierung;
/// Tests ersetzen sie durch ein Fake.
public protocol PackProviding: Sendable {
    func bootstrap() async throws -> PackInfo
    func checkForUpdate(force: Bool) async throws -> PackUpdateResult
    func reinstallSeed() async throws -> PackInfo
    func storageSizeBytes() async -> Int64
    func lastSuccessfulCheck() async -> Date?
    /// `false`, wenn keine Update-Adresse konfiguriert ist.
    func isRemoteUpdateConfigured() async -> Bool
}

extension PackManager: PackProviding {
    public func isRemoteUpdateConfigured() -> Bool {
        configuration.remoteBaseURL != nil
    }
}

extension PackError {
    /// Fehlerart ohne zugehörige Freitexte (die URLs oder Pfade enthalten könnten);
    /// geeignet für Logs und die kopierbare Diagnose. Bleibt auch bei neuen Fällen gültig.
    public var diagnosticCode: String {
        if case .downgrade(let current, let offered) = self {
            return "downgrade(\(current)->\(offered))"
        }
        let description = String(describing: self)
        return String(description.prefix { $0 != "(" })
    }
}

extension PackInfo {
    /// Synthetischer Datenstand für Fixture-Modus und Previews (kein PackManager beteiligt).
    public static func fixture(recordCount: Int, now: Date = Date()) -> PackInfo {
        let snapshot = now.addingTimeInterval(-6 * 60 * 60)
        return PackInfo(
            countryCode: "DE",
            generation: Int64(snapshot.timeIntervalSince1970.rounded(.down)),
            packSchemaVersion: 2,
            createdAt: snapshot,
            sourceSnapshotAt: snapshot,
            recordCount: recordCount,
            license: "ODbL-1.0",
            attribution: "© OpenStreetMap-Mitwirkende",
            sizeBytes: 0,
            origin: .bundled
        )
    }
}
