import Foundation
import LBDomain
import Testing
@testable import LBAppCore

/// Hinweis-Diagnosebericht. Im Paket-Test erscheinen die Texte
/// in der deutschen Quellform; die englischen Übersetzungen liegen im App-Katalog (`manual`).
@Suite("Hinweis-Diagnosebericht")
struct WarningDiagnosticsReportTests {
    private let createdAt = Date(timeIntervalSince1970: 1_760_700_000)
    private let snapshotAt = Date(timeIntervalSince1970: 1_760_600_000)

    @Test("Vollständiger Bericht enthält alle Abschnitte, sortierte Einschränkungen und Packstand")
    func fullReport() {
        let pack = PackInfo(
            countryCode: "DE",
            generation: 42,
            packSchemaVersion: 2,
            createdAt: snapshotAt,
            sourceSnapshotAt: snapshotAt,
            recordCount: 8_511,
            license: "ODbL-1.0",
            attribution: "© OpenStreetMap-Mitwirkende, ODbL 1.0",
            sizeBytes: 1_700_000,
            origin: .bundled
        )
        let evaluation = WarningEvaluationRecord(
            date: createdAt.addingTimeInterval(-30),
            outcome: .delivered,
            hitCount: 2
        )
        let report = WarningDiagnosticsReport.format(
            WarningDiagnosticsReport.Snapshot(
                createdAt: createdAt,
                locationAuthorization: "Immer",
                isFullAccuracy: true,
                notificationAuthorization: "Erlaubt",
                isLowPowerModeEnabled: true,
                backgroundRefresh: "Verfügbar",
                sessionState: "Aktiv (Zu Fuß)",
                passiveState: "Eingeschränkt",
                monitoredRegionCount: 14,
                isPassiveTracking: true,
                lastFixAccuracy: 12.6,
                limitations: [.lowPowerMode, .approximateLocation],
                lastEvaluation: evaluation,
                lastEvaluationOutcome: "Hinweis gesendet",
                pack: pack
            )
        )

        #expect(report.contains("LittleBrother – Hinweis-Diagnose"))
        #expect(report.contains("Erstellt: \(createdAt.formatted(.iso8601))"))
        #expect(report.contains("Standort: Immer, Genau"))
        #expect(report.contains("Mitteilungen: Erlaubt"))
        #expect(report.contains("Stromsparmodus: An"))
        #expect(report.contains("Hintergrundaktualisierung: Verfügbar"))
        #expect(report.contains("Unterwegs-Sitzung: Aktiv (Zu Fuß)"))
        #expect(report.contains("Passive Überwachung: Eingeschränkt"))
        #expect(report.contains("Überwachte Regionen: 14"))
        #expect(report.contains("Genaue Verfolgung: An"))
        #expect(report.contains("Letzte Genauigkeit: ± 13 m"))
        #expect(report.contains("Einschränkungen: approximateLocation, lowPowerMode"))
        #expect(report.contains("Letzte Auswertung: \(evaluation.date.formatted(.iso8601)) – Hinweis gesendet (neue Treffer: 2)"))
        #expect(report.contains("Kamerapack: Generation 42, Stand \(snapshotAt.formatted(.iso8601))"))
    }

    @Test("Leer- und Minimalzustand: ohne Auswertung, Einschränkungen, Genauigkeit und Pack")
    func minimalReport() {
        let report = WarningDiagnosticsReport.format(
            WarningDiagnosticsReport.Snapshot(
                createdAt: createdAt,
                locationAuthorization: "Aus",
                isFullAccuracy: false,
                notificationAuthorization: "Verweigert",
                isLowPowerModeEnabled: false,
                backgroundRefresh: "Aus",
                sessionState: "Aus",
                passiveState: "Aus",
                monitoredRegionCount: 0,
                isPassiveTracking: false,
                lastFixAccuracy: nil,
                limitations: [],
                lastEvaluation: nil,
                lastEvaluationOutcome: nil,
                pack: nil
            )
        )

        #expect(report.contains("Standort: Aus, Ungefähr"))
        #expect(report.contains("Stromsparmodus: Aus"))
        #expect(report.contains("Genaue Verfolgung: Aus"))
        #expect(report.contains("Letzte Genauigkeit: –"))
        #expect(!report.contains("Einschränkungen:"))
        #expect(report.contains("Letzte Auswertung: –"))
        #expect(report.contains("Kamerapack: keiner aktiv"))
    }

    @Test("Datenschutz: Bericht enthält weder Koordinaten noch Kamera-IDs")
    func privacyGuarantee() {
        let camera = WarningFixtures.camera(1, at: WarningFixtures.origin)
        let report = WarningDiagnosticsReport.format(
            WarningDiagnosticsReport.Snapshot(
                createdAt: createdAt,
                locationAuthorization: "Beim Verwenden",
                isFullAccuracy: true,
                notificationAuthorization: "Erlaubt",
                isLowPowerModeEnabled: false,
                backgroundRefresh: "Verfügbar",
                sessionState: "Aktiv",
                passiveState: "Aus",
                monitoredRegionCount: 3,
                isPassiveTracking: false,
                lastFixAccuracy: 18,
                limitations: [],
                lastEvaluation: WarningEvaluationRecord(date: createdAt, outcome: .delivered, hitCount: 1),
                lastEvaluationOutcome: "Hinweis gesendet",
                pack: PackInfo.fixture(recordCount: 60, now: snapshotAt)
            )
        )

        #expect(!report.contains("52."))
        #expect(!report.contains("13."))
        #expect(!report.contains("node/"))
        #expect(!report.lowercased().contains(camera.id.description.lowercased()))
    }
}
