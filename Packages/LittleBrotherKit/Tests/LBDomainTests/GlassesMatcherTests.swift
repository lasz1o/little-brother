import Foundation
import Testing
@testable import LBDomain

@Suite("Kamerabrillen: Signaturkatalog und Matcher")
struct GlassesMatcherTests {
    private func catalog() throws -> GlassesSignatureCatalog {
        try GlassesSignatureCatalog.bundled()
    }

    private func matcher() throws -> GlassesMatcher {
        try GlassesMatcher(catalog: catalog())
    }

    @Test("Mitgelieferter Katalog lädt ohne Fehler und enthält erwarteten Startbestand")
    func bundledCatalogValidates() throws {
        let catalog = try catalog()
        #expect(catalog.schemaVersion == 1)
        #expect(catalog.rules.count == 15)
        #expect(catalog.exclusions.namePrefixes.contains("Quest"))
        #expect(catalog.exclusions.companyIDs.contains("0x10F9"))
        #expect(catalog.known128BitServiceUUIDs == ["7A230001-5475-A6A4-654C-8431F6AD49C4"])
    }

    @Test("Schema-Validierung lehnt doppelte IDs, falsche Schema-Version und ungültiges Hex ab")
    func catalogValidationRejectsInvalidInputs() throws {
        let valid = try catalog()
        #expect(throws: GlassesCatalogError.unsupportedSchemaVersion(2)) {
            _ = try GlassesSignatureCatalog(
                schemaVersion: 2,
                catalogVersion: "1.0.0",
                updatedAt: "2026-12-03",
                exclusions: valid.exclusions,
                rules: valid.rules
            )
        }
        #expect(throws: GlassesCatalogError.duplicateRuleID("dup")) {
            let rule = GlassesSignatureRule(
                id: "dup",
                vendorFamily: .meta,
                displayName: "Test",
                confidence: .possible,
                companyID: "0x01AB",
                evidence: "Test",
                evidenceURL: "https://example.invalid"
            )
            _ = try GlassesSignatureCatalog(
                schemaVersion: 1,
                catalogVersion: "1.0.0",
                updatedAt: "2026-12-03",
                exclusions: valid.exclusions,
                rules: [rule, rule]
            )
        }
        #expect(throws: GlassesCatalogError.invalidCompanyID("0xZZZ")) {
            let rule = GlassesSignatureRule(
                id: "bad-cid",
                vendorFamily: .meta,
                displayName: "Test",
                confidence: .possible,
                companyID: "0xZZZ",
                evidence: "Test",
                evidenceURL: "https://example.invalid"
            )
            _ = try GlassesSignatureCatalog(
                schemaVersion: 1,
                catalogVersion: "1.0.0",
                updatedAt: "2026-12-03",
                exclusions: valid.exclusions,
                rules: [rule]
            )
        }
    }

    @Test("Company ID wird als Little Endian aus Manufacturer Data gelesen")
    func littleEndianManufacturerData() throws {
        let raw = try #require(BLEHex.parseData("AB 01 02 01 02 10 27 16 E4"))
        let parsed = try #require(BLEAdvertisement.parseManufacturerData(raw))
        #expect(parsed.companyID == 0x01AB)
        #expect(parsed.payload == BLEHex.parseData("02 01 02 10 27 16 E4"))
    }

    @Test("Ban-Rays-Realvektor: 0x01AB + Nutzdaten + 0xFD5F, leerer Name → möglich")
    func banRaysRealVectorMatchesPossible() throws {
        let rawMfd = try #require(BLEHex.parseData("AB 01 02 01 02 10 27 16 E4"))
        let mfd = try #require(BLEAdvertisement.parseManufacturerData(rawMfd))
        let ad = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -68,
            companyID: mfd.companyID,
            manufacturerPayload: mfd.payload,
            serviceUUIDs: ["FD5F"],
            localName: nil
        )
        let result = try matcher().evaluate(ad, includeUncertain: false)
        guard case .matched(let match) = result else {
            Issue.record("Erwarteter Treffer für Ban-Rays-Vektor, stattdessen: \(result)")
            return
        }
        #expect(match.vendorFamily == .meta)
        #expect(match.confidence == .possible)
        // 0xFD5F ist nur einmal beim Einschalten gemessen und zählt als unsicher: ohne Schalter
        // trägt allein die Company ID den Treffer.
        #expect(match.matchedRuleIDs == ["meta-cid-01ab"])

        guard case .matched(let withUncertain) = try matcher().evaluate(ad, includeUncertain: true) else {
            Issue.record("Erwarteter Treffer mit eingeschaltetem Schalter")
            return
        }
        #expect(withUncertain.confidence == .possible)
        #expect(withUncertain.matchedRuleIDs == ["meta-cid-01ab", "meta-fd5f-uuid"])
    }

    @Test("Oakley Meta HSTN Realvektor: 0x01AB + Name Oakley Meta 099H → möglich")
    func oakleyMetaRealVector() throws {
        let ad = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -66,
            companyID: 0x01AB,
            manufacturerPayload: Data([0x01, 0x02]),
            localName: "Oakley Meta 099H"
        )
        let result = try matcher().evaluate(ad, includeUncertain: false)
        guard case .matched(let match) = result else {
            Issue.record("Erwarteter Treffer für Oakley Meta")
            return
        }
        #expect(match.vendorFamily == .meta)
        #expect(match.confidence == .possible)
        #expect(match.matchedRuleIDs.contains("meta-cid-01ab"))
        #expect(match.matchedRuleIDs.contains("meta-glasses-name"))
    }

    @Test("Brilliant Labs Frame und Halo: 128-Bit-UUID und exaktes Namensschema → eindeutig")
    func brilliantLabsDefiniteMatches() throws {
        let matcher = try matcher()

        let byUUID = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -58,
            serviceUUIDs: ["7a230001-5475-a6a4-654c-8431f6ad49c4"]
        )
        if case .matched(let match) = matcher.evaluate(byUUID, includeUncertain: false) {
            #expect(match.vendorFamily == .brilliantLabs)
            #expect(match.confidence == .definite)
        } else {
            Issue.record("Frame/Halo 128-Bit-UUID nicht erkannt")
        }

        let frameByName = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -60, localName: "Frame 4A")
        if case .matched(let match) = matcher.evaluate(frameByName, includeUncertain: false) {
            #expect(match.vendorFamily == .brilliantLabs)
            #expect(match.confidence == .definite)
            #expect(match.primaryRule.id == "brilliant-frame-name")
        } else {
            Issue.record("Frame 4A nicht erkannt")
        }

        let haloByName = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -60, localName: "Halo 0F")
        if case .matched(let match) = matcher.evaluate(haloByName, includeUncertain: false) {
            #expect(match.vendorFamily == .brilliantLabs)
            #expect(match.confidence == .definite)
            #expect(match.primaryRule.id == "brilliant-halo-name")
        } else {
            Issue.record("Halo 0F nicht erkannt")
        }

        let invalidFrame = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -60, localName: "Frame ZZ")
        #expect(matcher.evaluate(invalidFrame, includeUncertain: true) == .noMatch)
    }

    @Test("Mentra Live: Name und 0xB822-Payload-Struktur inklusive Little-Endian-Offset")
    func mentraLiveNameAndPayload() throws {
        let matcher = try matcher()

        let byName = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -61, localName: "MENTRA_LIVE_BLE_01")
        if case .matched(let match) = matcher.evaluate(byName, includeUncertain: false) {
            #expect(match.vendorFamily == .mentra)
            #expect(match.confidence == .definite)
        } else {
            Issue.record("MENTRA_LIVE_BLE_01 nicht erkannt")
        }

        // 2-Byte-CID (0xB822 LE -> 22 B8), danach Byte 5 = 0x01, Byte 6 = 0x03, Bytes 10..11 = 4D 50 ("MP").
        let rawMfd = try #require(BLEHex.parseData("22 B8 00 00 00 00 00 01 03 80 11 22 4D 50 07"))
        let parsed = try #require(BLEAdvertisement.parseManufacturerData(rawMfd))
        let byPayload = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -64,
            companyID: parsed.companyID,
            manufacturerPayload: parsed.payload
        )
        if case .matched(let match) = matcher.evaluate(byPayload, includeUncertain: false) {
            #expect(match.vendorFamily == .mentra)
            #expect(match.confidence == .definite)
            #expect(match.primaryRule.id == "mentra-live-mfd")
        } else {
            Issue.record("Mentra Payload 0xB822 nicht erkannt")
        }

        // Falscher Marker bei Offset 10..11 darf nicht matchen.
        let wrongMarkerRaw = try #require(BLEHex.parseData("22 B8 00 00 00 00 00 01 03 80 11 22 4D 51 07"))
        let wrongParsed = try #require(BLEAdvertisement.parseManufacturerData(wrongMarkerRaw))
        let wrongAd = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -64,
            companyID: wrongParsed.companyID,
            manufacturerPayload: wrongParsed.payload
        )
        #expect(matcher.evaluate(wrongAd, includeUncertain: true) == .noMatch)
    }

    @Test("Rokid Service-UUID 0x9100 matcht sowohl als Kurzform als auch als 128-Bit-Basis-UUID")
    func rokidShortAndFullUUID() throws {
        let matcher = try matcher()
        for uuid in ["9100", "0x9100", "00009100-0000-1000-8000-00805f9b34fb"] {
            let ad = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, serviceUUIDs: [uuid])
            guard case .matched(let match) = matcher.evaluate(ad, includeUncertain: false) else {
                Issue.record("Rokid UUID \(uuid) nicht erkannt")
                return
            }
            #expect(match.vendorFamily == .rokid)
            #expect(match.confidence == .definite)
        }
    }

    @Test("Negativfall Quest 3 Rohmitschnitt wird immer ausgeschlossen")
    func quest3RawCaptureExcluded() throws {
        let raw = try #require(BLEHex.parseData("0201020809517565737420330303B8FE"))
        let ad = BLEAdvertisement.parseRawADVPayload(raw)
        #expect(ad.localName == "Quest 3")
        #expect(ad.serviceUUIDs == ["FEB8"])

        let matcher = try matcher()
        #expect(matcher.evaluate(ad, includeUncertain: false) == .excluded(reason: "namePrefix:Quest"))
        #expect(matcher.evaluate(ad, includeUncertain: true) == .excluded(reason: "namePrefix:Quest"))
    }

    @Test("Negativfall Quest 2 (0x058E + Name Quest 2) wird immer ausgeschlossen")
    func quest2Excluded() throws {
        let ad = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -55,
            companyID: 0x058E,
            localName: "Quest 2"
        )
        let matcher = try matcher()
        #expect(matcher.evaluate(ad, includeUncertain: false) == .excluded(reason: "namePrefix:Quest"))
        #expect(matcher.evaluate(ad, includeUncertain: true) == .excluded(reason: "namePrefix:Quest"))
    }

    @Test("Unsichere Signaturen greifen nur mit eingeschaltetem Schalter")
    func uncertainRequiresToggle() throws {
        let matcher = try matcher()
        let samples = [
            BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, companyID: 0x058E),
            BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, serviceUUIDs: ["FEB8"]),
            BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, serviceUUIDs: ["FEB7"]),
            BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, serviceUUIDs: ["FD5F"]),
        ]
        for ad in samples {
            #expect(matcher.evaluate(ad, includeUncertain: false) == .noMatch)
            guard case .matched(let match) = matcher.evaluate(ad, includeUncertain: true) else {
                Issue.record("Unsicherer Treffer nicht geliefert für \(ad)")
                return
            }
            #expect(match.vendorFamily == .meta)
            #expect(match.confidence == .uncertain)
        }
    }

    @Test("Snap-Kennungen (registriert, ohne Feldbeleg) gelten als möglich, nicht als unsicher")
    func snapIdentifiersArePossible() throws {
        let matcher = try matcher()
        let samples = [
            BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, companyID: 0x03C2),
            BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, serviceUUIDs: ["FE45"]),
        ]
        for ad in samples {
            guard case .matched(let match) = matcher.evaluate(ad, includeUncertain: false) else {
                Issue.record("Snap-Kennung ohne Treffer: \(ad)")
                return
            }
            #expect(match.vendorFamily == .snap)
            #expect(match.confidence == .possible)
        }
    }

    @Test("Namensmuster: Ray-Ban, RB Meta, Meta RB und Oakley Meta treffen; fremde Namen nicht")
    func namePatternsFollowTheConcept() throws {
        let matcher = try matcher()
        for name in ["Ray-Ban Meta 01AB", "RB Meta 12", "Meta RB 0F", "Oakley Meta 099H", "  Ray-Ban Stories  "] {
            let ad = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, localName: name)
            guard case .matched(let match) = matcher.evaluate(ad, includeUncertain: false) else {
                Issue.record("Name „\(name)“ ohne Treffer")
                continue
            }
            #expect(match.vendorFamily == .meta)
            #expect(match.confidence == .possible)
        }
        for name in ["Metallica Box", "Meta Portal", "Rayban", "Bose Frames"] {
            let ad = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -70, localName: name)
            #expect(matcher.evaluate(ad, includeUncertain: true) == .noMatch, "Name „\(name)“ darf nicht treffen")
        }
    }

    @Test("Brilliant-Labs-Name mit Leerzeichen am Rand trifft weiterhin eindeutig")
    func brilliantNameIsTrimmedBeforeMatching() throws {
        let ad = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -60,
            serviceUUIDs: ["7A230001-5475-A6A4-654C-8431F6AD49C4"],
            localName: " Frame 4a "
        )
        guard case .matched(let match) = try matcher().evaluate(ad, includeUncertain: false) else {
            Issue.record("Frame mit Leerzeichen und Kleinbuchstaben ohne Treffer")
            return
        }
        #expect(match.vendorFamily == .brilliantLabs)
        #expect(match.confidence == .definite)
    }

    @Test("Ausschlüsse schlagen vor Treffern und ausgeschlossene Company IDs liefern keinen Treffer")
    func exclusionsBeatMatchesAndExcludeKnownFalsePositives() throws {
        let matcher = try matcher()

        // Name „Quest“ schlägt auch 0x01AB!
        let questWith01AB = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -60,
            companyID: 0x01AB,
            localName: "quest headset"
        )
        #expect(matcher.evaluate(questWith01AB, includeUncertain: true) == .excluded(reason: "namePrefix:Quest"))

        // Ausgeschlossene Firmenkennungen und Even Realities.
        for cid: UInt16 in [0x10F9, 0x0BC6, 0x05D6, 0x038F, 0x0157, 0x009E, 0x0820, 0x00A3] {
            let ad = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -60, companyID: cid)
            // Kein Treffer, aber auch kein harter Ausschluss: Die Kennung bleibt in der Liste der
            // unzugeordneten Signaturen und damit im Bericht sichtbar.
            #expect(
                matcher.evaluate(ad, includeUncertain: true) == .noMatch,
                "CID \(BLEHex.formatCompanyID(cid)) darf keinen Treffer liefern"
            )
        }

        let even = BLEAdvertisement(peripheralID: UUID(), receivedAt: Date(), rssi: -60, localName: "Even G1_L")
        #expect(matcher.evaluate(even, includeUncertain: true) == .excluded(reason: "namePrefix:Even G1"))

        // Erfundenes META_RB_GLASS darf nie als Treffer gelten.
        let fakePayload = "META_RB_GLASS".data(using: .utf8)!
        let fakeAd = BLEAdvertisement(
            peripheralID: UUID(),
            receivedAt: Date(),
            rssi: -60,
            companyID: 0x9999,
            manufacturerPayload: fakePayload,
            localName: "META_RB_GLASS"
        )
        #expect(matcher.evaluate(fakeAd, includeUncertain: true) == .noMatch)
    }
}
