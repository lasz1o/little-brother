import Foundation
import Testing
@testable import LBData

/// Python-signierte Vektoren aus contracts/fixtures werden in Swift verifiziert.
@Suite("Signierter Umschlag (Vertragsvektoren)")
struct EnvelopeContractTests {
    let trustStore = Contracts.testKeys.trustStore()

    private func verify(_ data: Data, trustStore: TrustStore? = nil, maxBytes: Int = 64 * 1024) throws -> Data {
        try SignedEnvelope.verify(
            data,
            purpose: SignedEnvelope.manifestPurpose,
            trustStore: trustStore ?? self.trustStore,
            maxBytes: maxBytes
        )
    }

    @Test("Fixture-Manifest ist gültig und vollständig dekodierbar")
    func fixtureManifestVerifies() throws {
        let payload = try verify(Contracts.data("fixtures/pack/manifest.json"))
        let manifest = try PackManifest.decode(payload, expectedCountry: "DE", limits: PackLimits())
        #expect(manifest.manifestVersion == 1)
        #expect(manifest.country == "DE")
        #expect(manifest.generation == 1000)
        #expect(manifest.createdAt == Date(timeIntervalSince1970: 1_792_234_800))
        #expect(manifest.source.snapshotAt == Date(timeIntervalSince1970: 1_792_182_062))
        #expect(manifest.source.license == "ODbL-1.0")
        #expect(manifest.source.attribution == "© OpenStreetMap-Mitwirkende")
        #expect(manifest.source.snapshotURL == nil)
        #expect(manifest.pack.path == "DE-1000.lbpack")
        #expect(manifest.pack.format == "sqlite3+deflate-raw")
        #expect(manifest.pack.packSchema == 2)
        #expect(manifest.pack.sha256 == "158fea66fa5879e0d342bf95b41630e79a3b5b8a64c4d62d2b7d8cc382a932c4")
        #expect(manifest.pack.compressedSize == 1555)
        #expect(manifest.pack.uncompressedSize == 28672)
        #expect(manifest.pack.recordCount == 3)
    }

    @Test("Fixture-Pack: SHA-256 und entpackte Größe passen zum Manifest")
    func fixturePackMatchesManifest() throws {
        let directory = TemporaryDirectory()
        let digest = try PackFileProcessing.sha256(of: Contracts.url("fixtures/pack/DE-1000.lbpack"))
        #expect(digest.hex == "158fea66fa5879e0d342bf95b41630e79a3b5b8a64c4d62d2b7d8cc382a932c4")
        #expect(digest.byteCount == 1555)
        let output = directory.url.appending(path: "camera.sqlite")
        let written = try PackFileProcessing.inflateRawDeflate(
            from: Contracts.url("fixtures/pack/DE-1000.lbpack"),
            to: output,
            maxOutputBytes: 28672
        )
        #expect(written == 28672)
    }

    @Test("Manipulierte Nutzlast → badSignature")
    func tamperedPayload() throws {
        #expect(throws: PackError.badSignature) {
            try verify(Contracts.data("fixtures/envelope-tampered-payload.json"))
        }
    }

    @Test("Für anderen Zweck signiert → badSignature")
    func signedForOtherPurpose() throws {
        #expect(throws: PackError.badSignature) {
            try verify(Contracts.data("fixtures/envelope-wrong-purpose.json"))
        }
    }

    @Test("Umschlag mit fremdem Zweck → purposeMismatch")
    func declaredOtherPurpose() throws {
        let envelope = try TestPackBuilder.makeEnvelope(payload: Data("{}".utf8), purpose: "config")
        #expect(throws: PackError.purposeMismatch) { try verify(envelope) }
    }

    @Test("Unbekannte Key-ID → untrustedKey")
    func unknownKey() throws {
        #expect(throws: PackError.untrustedKey(TestKeys.unknownKeyID)) {
            try verify(Contracts.data("fixtures/envelope-unknown-key.json"))
        }
    }

    @Test("Falscher Schlüssel unter vertrauter Key-ID → badSignature")
    func wrongKeySameID() throws {
        #expect(throws: PackError.badSignature) {
            try verify(Contracts.data("fixtures/envelope-wrong-key-same-id.json"))
        }
    }

    @Test("Widerrufener Schlüssel → untrustedKey")
    func revokedKey() throws {
        let revoked = Contracts.testKeys.trustStore(revoking: [TestKeys.trustedKeyID])
        #expect(throws: PackError.untrustedKey(TestKeys.trustedKeyID)) {
            try verify(Contracts.data("fixtures/pack/manifest.json"), trustStore: revoked)
        }
    }

    @Test(
        "Key-ID aus ungeprüfter Eingabe erscheint nur bereinigt im Fehler",
        arguments: [
            ("lb-pack-dev-2026-10", "lb-pack-dev-2026-10"),
            ("https://evil.example/k?id=1234", "ungültig"),
            (String(repeating: "a", count: 65), "ungültig"),
            ("", "ungültig"),
        ]
    )
    func sanitizedUnknownKeyID(keyID: String, expected: String) throws {
        let envelope = try TestPackBuilder.makeEnvelope(
            payload: Data("{}".utf8),
            keyID: keyID,
            signingKeyID: TestKeys.trustedKeyID
        )
        #expect(throws: PackError.untrustedKey(expected)) { try verify(envelope) }
    }

    @Test("Umschlag über der Größengrenze → limitExceeded")
    func oversizedEnvelope() throws {
        let data = try Contracts.data("fixtures/pack/manifest.json")
        #expect(throws: PackError.limitExceeded("envelope")) { try verify(data, maxBytes: data.count - 1) }
    }

    @Test("Formfehler im Umschlag")
    func malformedEnvelopes() throws {
        let valid = try JSONSerialization.jsonObject(with: Contracts.data("fixtures/pack/manifest.json")) as! [String: Any]

        func variant(_ change: (inout [String: Any]) -> Void) throws -> Data {
            var object = valid
            change(&object)
            return try JSONSerialization.data(withJSONObject: object)
        }

        #expect(throws: PackError.envelopeMalformed) { try verify(Data("kein json".utf8)) }
        #expect(throws: PackError.envelopeMalformed) { try verify(try variant { $0["format"] = "andere" }) }
        #expect(throws: PackError.envelopeMalformed) { try verify(try variant { $0["signature"] = "AAAA" }) }
        #expect(throws: PackError.envelopeMalformed) { try verify(try variant { $0["payload"] = "%%%" }) }
        #expect(throws: PackError.envelopeMalformed) { try verify(try variant { $0.removeValue(forKey: "key_id") }) }
        #expect(throws: PackError.unsupportedVersion) { try verify(try variant { $0["version"] = 2 }) }
    }

    @Test("Swift-signierter Umschlag mit Testschlüssel wird akzeptiert")
    func swiftSignedRoundTrip() throws {
        let payload = Data(#"{"hallo":"welt"}"#.utf8)
        let envelope = try TestPackBuilder.makeEnvelope(payload: payload)
        #expect(try verify(envelope) == payload)
    }
}
