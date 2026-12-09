import Foundation
import Testing
@testable import LBDomain

@Suite("Kamerabrillen: Scan-Sitzung")
struct GlassesScanSessionTests {
    private let start = Date(timeIntervalSince1970: 1_764_100_000)

    private func makeSession(maxDuration: TimeInterval = 30 * 60) throws -> GlassesScanSession {
        try GlassesScanSession(catalog: GlassesSignatureCatalog.bundled(), maxDuration: maxDuration)
    }

    @Test("Mehrere Meta-Geräte werden in eine Herstellerfamilie gebündelt und nur einmal signalisiert")
    func bundlesVendorFamilyAndSignalsOnce() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: false)

        let p1 = UUID()
        let p2 = UUID()

        let first = session.ingest(
            BLEAdvertisement(peripheralID: p1, receivedAt: start.addingTimeInterval(1), rssi: -72, companyID: 0x01AB),
            includeUncertain: false
        )
        #expect(first?.vendorFamily == .meta)
        #expect(first?.confidence == .possible)
        #expect(first?.proximityBand == .medium)

        // Zweites Gerät aus demselben Umfeld (näher, stärkeres Signal) aktualisiert die Karte ohne neues Signal.
        let second = session.ingest(
            BLEAdvertisement(peripheralID: p2, receivedAt: start.addingTimeInterval(2), rssi: -55, companyID: 0x0D53, localName: "Max Ray-Ban"),
            includeUncertain: false
        )
        #expect(second == nil)
        #expect(session.detections.count == 1)
        #expect(session.detections.first?.proximityBand == .near)
        #expect(session.detections.first?.matchedRuleIDs == ["meta-cid-01ab", "luxottica-cid-0d53"])

        let summary = session.finish(reason: .userStopped, at: start.addingTimeInterval(15))
        #expect(summary.totalPacketCount == 2)
        #expect(summary.distinctDeviceCount == 2)
        // Im Bericht steht niemals ein Vorname im Klartext.
        #expect(summary.anonymizedHits.allSatisfy { $0.maskedName?.contains("Max") != true })
    }

    @Test("Scan-Response mit Quest-Namen schließt zuvor als 0xFEB8 gesehenes Gerät nachträglich aus")
    func scanResponseQuestExclusionRemovesPriorUncertainDetection() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: true)

        let questID = UUID()
        let first = session.ingest(
            BLEAdvertisement(peripheralID: questID, receivedAt: start.addingTimeInterval(1), rssi: -58, serviceUUIDs: ["FEB8"]),
            includeUncertain: true
        )
        #expect(first?.vendorFamily == .meta)
        #expect(session.detections.count == 1)

        // Scan-Antwort liefert den Namen „Quest 3“ → Ausschluss greift nachträglich!
        let second = session.ingest(
            BLEAdvertisement(peripheralID: questID, receivedAt: start.addingTimeInterval(1.5), rssi: -58, localName: "Quest 3"),
            includeUncertain: true
        )
        #expect(second == nil)
        #expect(session.detections.isEmpty)

        let summary = session.finish(reason: .userStopped, at: start.addingTimeInterval(5))
        #expect(summary.anonymizedHits.isEmpty)
        #expect(summary.unmatchedSignatures.isEmpty)
    }

    @Test("30-Minuten-Zeitlimit beendet Sitzung automatisch über die Uhr")
    func maxDurationEndsSession() throws {
        var session = try makeSession(maxDuration: 1_800)
        session.start(at: start, includeUncertain: false)

        #expect(session.tick(at: start.addingTimeInterval(1_799)) == nil)
        let timedOut = session.tick(at: start.addingTimeInterval(1_800))
        let summary = try #require(timedOut)
        #expect(summary.endReason == .maxDurationReached)
        #expect(summary.durationSeconds == 1_800)
    }

    @Test("Nachträgliches Einschalten von „unsicher“ wertet vorhandene Pakete sofort aus")
    func enablingUncertainReevaluatesBufferedPackets() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: false)

        _ = session.ingest(
            BLEAdvertisement(peripheralID: UUID(), receivedAt: start.addingTimeInterval(2), rssi: -68, companyID: 0x058E),
            includeUncertain: false
        )
        #expect(session.detections.isEmpty)

        session.updateIncludeUncertain(true, at: start.addingTimeInterval(3))
        #expect(session.detections.count == 1)
        #expect(session.detections.first?.confidence == .uncertain)

        session.updateIncludeUncertain(false, at: start.addingTimeInterval(4))
        #expect(session.detections.isEmpty)
    }

    @Test("Nähe-Stufe stammt nur von zuletzt gesehenen Geräten, nicht von längst verschwundenen")
    func staleNearDeviceDoesNotKeepFamilyNear() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: false)

        let nearID = UUID()
        let farID = UUID()
        _ = session.ingest(
            BLEAdvertisement(peripheralID: nearID, receivedAt: start.addingTimeInterval(1), rssi: -50, companyID: 0x01AB),
            includeUncertain: false
        )
        #expect(session.detections.first?.proximityBand == .near)

        // Zwei Minuten später funkt nur noch ein fernes Gerät aus demselben Umfeld.
        _ = session.ingest(
            BLEAdvertisement(peripheralID: farID, receivedAt: start.addingTimeInterval(120), rssi: -85, companyID: 0x01AB),
            includeUncertain: false
        )
        #expect(session.detections.count == 1)
        #expect(session.detections.first?.proximityBand == .far)
        #expect(session.detections.first?.lastSeenAt == start.addingTimeInterval(120))
    }

    @Test("Ausgeschlossene Company IDs bleiben als unzugeordnete Signatur für den Bericht erhalten")
    func excludedCompanyIDsStayInUnmatchedList() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: true)

        _ = session.ingest(
            BLEAdvertisement(peripheralID: UUID(), receivedAt: start.addingTimeInterval(1), rssi: -60, companyID: 0x009E),
            includeUncertain: true
        )
        #expect(session.detections.isEmpty)

        let summary = session.finish(reason: .userStopped, at: start.addingTimeInterval(5))
        #expect(summary.anonymizedHits.isEmpty)
        #expect(summary.unmatchedSignatures.map(\.companyID) == ["0x009E"])
    }

    @Test("Von vielen unzugeordneten Kennungen kommen die nächsten zuerst, auch wenn sie spät auftauchen")
    func unmatchedSignaturesPreferNearOnes() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: false)

        // 40 ferne Kennungen zuerst …
        for i in 1...40 {
            _ = session.ingest(
                BLEAdvertisement(
                    peripheralID: UUID(),
                    receivedAt: start.addingTimeInterval(Double(i)),
                    rssi: -85,
                    companyID: UInt16(0x9000 + i)
                ),
                includeUncertain: false
            )
        }
        // … dann eine sehr nahe, unbekannte Kennung ganz am Ende.
        _ = session.ingest(
            BLEAdvertisement(peripheralID: UUID(), receivedAt: start.addingTimeInterval(50), rssi: -45, companyID: 0xA0A0),
            includeUncertain: false
        )

        let summary = session.finish(reason: .userStopped, at: start.addingTimeInterval(60))
        let reported = Array(summary.unmatchedSignatures.prefix(GlassesScanSession.maxReportedUnmatchedSignatures))
        #expect(reported.count == 30)
        #expect(reported.first?.companyID == "0xA0A0")
        #expect(reported.first?.proximityBand == .near)
    }

    @Test("Dauerfunker füllt das Median-Fenster nicht in Sekundenbruchteilen")
    func burstWithinOneSecondCountsOnce() throws {
        var session = try makeSession()
        session.start(at: start, includeUncertain: false)
        let id = UUID()

        // Zehn Sekunden lang mittlere Nähe, je Sekunde ein Paket.
        for second in 0..<10 {
            _ = session.ingest(
                BLEAdvertisement(peripheralID: id, receivedAt: start.addingTimeInterval(Double(second)), rssi: -70, companyID: 0x01AB),
                includeUncertain: false
            )
        }
        #expect(session.detections.first?.proximityBand == .medium)

        // 30 Ausreißer innerhalb derselben Sekunde dürfen die Stufe nicht kippen.
        for i in 0..<30 {
            _ = session.ingest(
                BLEAdvertisement(
                    peripheralID: id,
                    receivedAt: start.addingTimeInterval(10 + Double(i) * 0.02),
                    rssi: -45,
                    companyID: 0x01AB
                ),
                includeUncertain: false
            )
        }
        #expect(session.detections.first?.proximityBand == .medium)
    }
}
