import Foundation
import Testing
@testable import LBData

@Suite("Manifest-Nutzlast (strenge Validierung)")
struct ManifestValidationTests {
    private static func payload(
        changing change: (inout [String: Any], inout [String: Any], inout [String: Any]) -> Void = { _, _, _ in }
    ) throws -> Data {
        var root: [String: Any] = [
            "manifest_version": 1,
            "country": "DE",
            "generation": 1_792_234_800,
            "created_at": "2026-10-17T11:00:00Z",
        ]
        var source: [String: Any] = [
            "name": "OpenStreetMap",
            "snapshot_at": "2026-10-16T20:21:02Z",
            "license": "ODbL-1.0",
            "attribution": "© OpenStreetMap-Mitwirkende",
            "snapshot_url": NSNull(),
        ]
        var pack: [String: Any] = [
            "path": "DE-1792234800.lbpack",
            "format": "sqlite3+deflate-raw",
            "pack_schema": 1,
            "sha256": String(repeating: "ab", count: 32),
            "compressed_size": 1_234_567,
            "uncompressed_size": 7_654_321,
            "record_count": 54_321,
        ]
        change(&root, &source, &pack)
        root["source"] = source
        root["pack"] = pack
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func decode(_ data: Data, limits: PackLimits = PackLimits()) throws -> PackManifest {
        try PackManifest.decode(data, expectedCountry: "DE", limits: limits)
    }

    @Test("Gültige Nutzlast; unbekannte Felder werden ignoriert")
    func validPayload() throws {
        let manifest = try decode(try Self.payload { root, source, pack in
            root["future"] = ["x": 1]
            source["extra"] = true
            pack["delta"] = NSNull()
        })
        #expect(manifest.generation == 1_792_234_800)
        #expect(manifest.pack.recordCount == 54_321)
        #expect(manifest.pack.compressedSize == 1_234_567)
    }

    @Test("Neuere Manifest-/Pack-Versionen und Formate → unsupportedVersion")
    func newerVersions() throws {
        #expect(throws: PackError.unsupportedVersion) {
            try decode(try JSONSerialization.data(withJSONObject: ["manifest_version": 2, "ganz": "anders"]))
        }
        #expect(throws: PackError.unsupportedVersion) { try decode(try Self.payload { _, _, pack in pack["pack_schema"] = 3 }) }
        #expect(throws: PackError.unsupportedVersion) {
            try decode(try Self.payload { _, _, pack in pack["format"] = "sqlite3+zstd" })
        }
    }

    @Test("Pack-Schema 1 und 2 werden gelesen (pack-format-v1.md §8)")
    func supportedPackSchemas() throws {
        #expect(PackManifest.supportedPackSchema == 2)
        for schema in 1...PackManifest.supportedPackSchema {
            #expect(try decode(try Self.payload { _, _, pack in pack["pack_schema"] = schema }).pack.packSchema == schema)
        }
    }

    @Test("Feld- und Formatfehler → payloadMalformed")
    func malformedFields() throws {
        #expect(throws: PackError.payloadMalformed("manifest_version")) { try decode(Data("[]".utf8)) }
        #expect(throws: PackError.payloadMalformed("manifest_version")) {
            try decode(try Self.payload { root, _, _ in root["manifest_version"] = 0 })
        }
        #expect(throws: PackError.payloadMalformed("pack.sha256")) {
            try decode(try Self.payload { _, _, pack in pack.removeValue(forKey: "sha256") })
        }
        #expect(throws: PackError.payloadMalformed("pack.sha256")) {
            try decode(try Self.payload { _, _, pack in pack["sha256"] = String(repeating: "AB", count: 32) })
        }
        #expect(throws: PackError.payloadMalformed("generation")) {
            try decode(try Self.payload { root, _, _ in root["generation"] = 0 })
        }
        #expect(throws: PackError.payloadMalformed("generation")) {
            try decode(try Self.payload { root, _, _ in root["generation"] = "1000" })
        }
        #expect(throws: PackError.payloadMalformed("created_at")) {
            try decode(try Self.payload { root, _, _ in root["created_at"] = "2026-10-17T11:00:00.000Z" })
        }
        #expect(throws: PackError.payloadMalformed("source.snapshot_at")) {
            try decode(try Self.payload { _, source, _ in source["snapshot_at"] = "2026-10-16 20:21:02" })
        }
        #expect(throws: PackError.payloadMalformed("source.attribution")) {
            try decode(try Self.payload { _, source, _ in source["attribution"] = "  " })
        }
        #expect(throws: PackError.payloadMalformed("pack.compressed_size")) {
            try decode(try Self.payload { _, _, pack in pack["compressed_size"] = 0 })
        }
        #expect(throws: PackError.payloadMalformed("pack.uncompressed_size")) {
            try decode(try Self.payload { _, _, pack in pack["uncompressed_size"] = -5 })
        }
        #expect(throws: PackError.payloadMalformed("pack.record_count")) {
            try decode(try Self.payload { _, _, pack in pack["record_count"] = -1 })
        }
    }

    @Test("Falsches Land → countryMismatch")
    func wrongCountry() throws {
        #expect(throws: PackError.countryMismatch) { try decode(try Self.payload { root, _, _ in root["country"] = "AT" }) }
    }

    @Test("Client-Grenzen gelten unabhängig vom Manifest")
    func clientLimits() throws {
        let limits = PackLimits(maxCompressedBytes: 1_000_000, maxUncompressedBytes: 5_000_000, maxRecords: 50_000)
        #expect(throws: PackError.limitExceeded("compressed_size")) { try decode(try Self.payload(), limits: limits) }
        #expect(throws: PackError.limitExceeded("uncompressed_size")) {
            try decode(try Self.payload { _, _, pack in pack["compressed_size"] = 10 }, limits: limits)
        }
        #expect(throws: PackError.limitExceeded("record_count")) {
            try decode(
                try Self.payload { _, _, pack in
                    pack["compressed_size"] = 10
                    pack["uncompressed_size"] = 10
                },
                limits: limits
            )
        }
    }

    @Test(
        "Pfadregeln für pack.path",
        arguments: [
            ("DE-1000.lbpack", true),
            ("DE_2026.10.17-a.lbpack", true),
            ("../DE-1000.lbpack", false),
            ("packs/DE-1000.lbpack", false),
            ("DE..lbpack", false),
            (".lbpack", false),
            ("DE-1000.lbpak", false),
            ("DE-1000.LBPACK", false),
            ("DE 1000.lbpack", false),
            ("DE-1000.lbpack%00", false),
            ("Ü-1000.lbpack", false),
            ("", false),
        ]
    )
    func packPaths(path: String, valid: Bool) throws {
        #expect(PackManifest.isValidPackPath(path) == valid)
        if !valid {
            #expect(throws: PackError.invalidPath) { try decode(try Self.payload { _, _, pack in pack["path"] = path }) }
        }
    }

    @Test(
        "Zeitstempel exakt YYYY-MM-DDTHH:MM:SSZ",
        arguments: [
            ("2026-10-17T11:00:00Z", 1_792_234_800 as Int64?),
            ("2028-02-29T23:59:59Z", 1_835_481_599),
            ("1970-01-01T00:00:00Z", 0),
            ("1969-12-31T23:59:59Z", -1),
            ("2000-03-01T00:00:00Z", 951_868_800),
            ("2026-10-17T11:00:00.000Z", nil),
            ("2026-10-17T11:00:00+00:00", nil),
            ("2026-10-17 11:00:00Z", nil),
            ("2026-10-17T11:00:00z", nil),
            ("2026-02-29T00:00:00Z", nil),
            ("2026-13-01T00:00:00Z", nil),
            ("2026-10-32T00:00:00Z", nil),
            ("2026-10-17T24:00:00Z", nil),
            ("2026-10-17T11:60:00Z", nil),
            ("2026-10-17T11:00:60Z", nil),
            ("2026-1O-17T11:00:00Z", nil),
            ("+026-10-17T11:00:00Z", nil),
        ]
    )
    func timestamps(text: String, expected: Int64?) {
        #expect(PackTimestamp.parse(text) == expected.map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }
}
