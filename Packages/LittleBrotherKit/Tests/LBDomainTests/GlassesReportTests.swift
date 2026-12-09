import Foundation
import Testing
@testable import LBDomain

@Suite("Kamerabrillen: Anonymisierter Bericht")
struct GlassesReportTests {
    private let referenceDate = Date(timeIntervalSince1970: 1_764_756_000) // KW 49 in 2025/2026

    @Test("Gerätenamen werden auf Positivliste reduziert; persönliche Bestandteile entfallen")
    func nameMasking() {
        #expect(GlassesNameMasker.mask("Max's Ray-Ban") == "‹Text› Ray-Ban")
        #expect(GlassesNameMasker.mask("Max's Ray-Ban Meta") == "‹Text› Ray-Ban Meta")
        #expect(GlassesNameMasker.mask("Frame 4A") == "Frame ‹2Hex›")
        #expect(GlassesNameMasker.mask("Halo 0F") == "Halo ‹2Hex›")
        #expect(GlassesNameMasker.mask("MENTRA_LIVE_BLE_01") == "MENTRA_LIVE_BLE ‹Text›")
        #expect(GlassesNameMasker.mask("Lukas Brille") == "‹Text›")
        #expect(GlassesNameMasker.mask("   ") == nil)
        #expect(GlassesNameMasker.mask(nil) == nil)
    }

    @Test("Nutzdaten werden auf 8 Bytes gekürzt und fremde 128-Bit-UUIDs entfernt")
    func payloadAndUUIDRedaction() {
        let payload = Data((0..<16).map(UInt8.init))
        let redacted = GlassesPayloadRedactor.redact(payload)
        #expect(redacted?.totalLength == 16)
        #expect(redacted?.truncated == true)
        #expect(redacted?.prefixHex == "00 01 02 03 04 05 06 07 …")

        let filtered = GlassesUUIDFilter.filter(
            ["FD5F", "7A230001-5475-A6A4-654C-8431F6AD49C4", "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"],
            known128Bit: ["7A230001-5475-A6A4-654C-8431F6AD49C4"]
        )
        #expect(filtered == ["FD5F", "7A230001-5475-A6A4-654C-8431F6AD49C4", "<custom-128bit>"])
    }

    @Test("Bericht enthält keine verbotenen Felder, keinen Patch-Stand und rundet RSSI und Kalenderwoche")
    func reportRedactsSensitiveAndForbiddenFields() throws {
        var session = try GlassesScanSession(catalog: GlassesSignatureCatalog.bundled())
        session.start(at: referenceDate, includeUncertain: false)

        let peripheralID = UUID()
        let fullPayload = Data([
            0x02, 0x01, 0x02, 0x10, 0x27, 0x16, 0xE4, 0xAA,
            0xBE, 0xEF, 0xCA, 0xFE, 0x12, 0x34, 0x56, 0x78,
        ])
        _ = session.ingest(
            BLEAdvertisement(
                peripheralID: peripheralID,
                receivedAt: referenceDate.addingTimeInterval(3),
                rssi: -63,
                companyID: 0x01AB,
                manufacturerPayload: fullPayload,
                serviceUUIDs: ["FD5F", "11223344-5566-7788-99AA-BBCCDDEEFF00"],
                localName: "Lukas Privat Ray-Ban"
            ),
            includeUncertain: false
        )

        let summary = session.finish(reason: .userStopped, at: referenceDate.addingTimeInterval(125))
        let report = GlassesReport.make(
            from: summary,
            seen: .yes,
            reportedModel: .rayBanMeta,
            appVersion: "1.1.0 (42)",
            catalogVersion: "1.0.0",
            deviceModel: "iPhone18,1",
            iosVersion: "27.2.1",
            referenceDate: referenceDate
        )

        #expect(report.formatVersion == 1)
        #expect(report.appVersion == "1.1.0")
        #expect(report.iosVersion == "27.2")
        #expect(report.durationMinutes == 2)
        #expect(report.packetCountRounded == 10)
        // Die Zahl der empfangenen Geräte steht nur grob im Bericht (auf 5 gerundet, mindestens 5).
        #expect(report.distinctDeviceCount == 5)
        #expect(report.reportedModel == .rayBanMeta)
        #expect(report.calendarWeek == GlassesReport.isoCalendarWeek(for: referenceDate))
        #expect(report.calendarWeek.range(of: #"^\d{4}-W\d{2}$"#, options: .regularExpression) != nil)
        #expect(report.hits.count == 1)
        #expect(report.hits.first?.maxRSSIRoundedDB == -65)
        #expect(report.hits.first?.maskedName == "‹Text› Ray-Ban")
        #expect(report.hits.first?.payload?.totalLength == 16)
        #expect(report.hits.first?.payload?.prefixHex == "02 01 02 10 27 16 E4 AA …")
        #expect(report.unmatchedSignatures.isEmpty)

        let json = GlassesReportFormatter.json(for: report)
        let markdown = GlassesReportFormatter.markdown(for: report)
        #expect(markdown.contains("~5 Geräte"))
        for forbidden in [
            peripheralID.uuidString,
            "Lukas",
            "Privat",
            "BE EF CA FE",
            "27.2.1",
            "11223344-5566-7788-99AA-BBCCDDEEFF00",
        ] {
            #expect(!json.contains(forbidden), "Verbotener Inhalt im JSON: \(forbidden)")
            #expect(!markdown.contains(forbidden), "Verbotener Inhalt im Markdown: \(forbidden)")
        }
    }

    @Test("Unzugeordnete Signaturen erscheinen nur ohne Treffer bei „ja“ und werden bei 30 gekappt")
    func unmatchedSignaturesIncludedOnlyWithoutHitsAndWhenSeenYes() throws {
        var session = try GlassesScanSession(catalog: GlassesSignatureCatalog.bundled())
        session.start(at: referenceDate, includeUncertain: false)

        for i in 1...35 {
            _ = session.ingest(
                BLEAdvertisement(
                    peripheralID: UUID(),
                    receivedAt: referenceDate.addingTimeInterval(Double(i)),
                    rssi: -70,
                    companyID: UInt16(0x9000 + i),
                    localName: "Privates Gerät \(i)"
                ),
                includeUncertain: false
            )
        }
        let summary = session.finish(reason: .userStopped, at: referenceDate.addingTimeInterval(60))

        let whenNo = GlassesReport.make(
            from: summary,
            seen: .no,
            reportedModel: .rayBanMeta,
            appVersion: "1.1.0",
            catalogVersion: "1.0.0",
            deviceModel: "iPhone18,1",
            iosVersion: "27.2",
            referenceDate: referenceDate
        )
        #expect(whenNo.reportedModel == nil)
        #expect(whenNo.unmatchedSignatures.isEmpty)

        let whenYes = GlassesReport.make(
            from: summary,
            seen: .yes,
            reportedModel: .oakleyMeta,
            appVersion: "1.1.0",
            catalogVersion: "1.0.0",
            deviceModel: "iPhone18,1",
            iosVersion: "27.2",
            referenceDate: referenceDate
        )
        #expect(whenYes.reportedModel == .oakleyMeta)
        #expect(whenYes.unmatchedSignatures.count == 30)

        let issueURL = try #require(GlassesReportFormatter.githubIssueURL(for: whenYes))
        #expect(issueURL.absoluteString.contains("template=brillen-bericht.md"))
        #expect(issueURL.absoluteString.count <= GlassesReportFormatter.maxGitHubURLLength)

        let mailURL = try #require(GlassesReportFormatter.mailtoURL(for: whenYes))
        #expect(mailURL.absoluteString.hasPrefix("mailto:support@little-brother.de"))

        let englishMarkdown = GlassesReportFormatter.markdown(for: whenYes, language: .english)
        #expect(englishMarkdown.contains("### Technical Camera-Glasses Detection Report"))
        #expect(englishMarkdown.contains("- **Glasses seen:** yes"))
        #expect(englishMarkdown.contains("- **Reported model:** Oakley Meta"))
        #expect(!englishMarkdown.contains("Kalenderwoche"))
    }
}
