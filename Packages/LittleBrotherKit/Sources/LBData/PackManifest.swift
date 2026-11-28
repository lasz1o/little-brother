import Foundation

/// Geprüfte Manifest-Nutzlast nach contracts/pack-format-v1.md §3.
struct PackManifest: Hashable, Sendable {
    static let supportedManifestVersion = 1
    /// Höchstes lesbares Pack-Schema; gelesen werden 1 … supportedPackSchema (pack-format-v1.md §8).
    static let supportedPackSchema = 2
    static let packFormat = "sqlite3+deflate-raw"

    struct Source: Hashable, Sendable {
        var name: String
        var snapshotAt: Date
        var license: String
        var attribution: String
        var snapshotURL: String?
    }

    struct Pack: Hashable, Sendable {
        var path: String
        var format: String
        var packSchema: Int
        /// 64 Hex-Zeichen klein, über die komprimierten Bytes.
        var sha256: String
        var compressedSize: Int64
        var uncompressedSize: Int64
        var recordCount: Int
    }

    var manifestVersion: Int
    var country: String
    var generation: Int64
    var createdAt: Date
    var source: Source
    var pack: Pack

    /// Dekodiert und validiert eine bereits signaturgeprüfte Nutzlast streng.
    /// Neuere Manifest-/Pack-Versionen ergeben `.unsupportedVersion` (App-Update nötig).
    static func decode(_ payload: Data, expectedCountry: String, limits: PackLimits) throws -> PackManifest {
        let decoder = JSONDecoder()

        // Zuerst nur die Version lesen: Eine neuere Struktur darf nicht als „kaputt“ gelten.
        let probe: VersionProbe
        do {
            probe = try decoder.decode(VersionProbe.self, from: payload)
        } catch {
            throw PackError.payloadMalformed("manifest_version")
        }
        guard probe.manifestVersion == supportedManifestVersion else {
            if probe.manifestVersion > supportedManifestVersion { throw PackError.unsupportedVersion }
            throw PackError.payloadMalformed("manifest_version")
        }

        let wire: Wire
        do {
            wire = try decoder.decode(Wire.self, from: payload)
        } catch let error as DecodingError {
            throw PackError.payloadMalformed(Self.fieldPath(of: error))
        } catch {
            throw PackError.payloadMalformed("json")
        }

        guard wire.pack.format == packFormat else { throw PackError.unsupportedVersion }
        guard wire.pack.packSchema <= supportedPackSchema else { throw PackError.unsupportedVersion }
        guard wire.pack.packSchema >= 1 else { throw PackError.payloadMalformed("pack.pack_schema") }
        guard wire.country == expectedCountry else { throw PackError.countryMismatch }
        guard wire.generation > 0 else { throw PackError.payloadMalformed("generation") }
        guard let createdAt = PackTimestamp.parse(wire.createdAt) else {
            throw PackError.payloadMalformed("created_at")
        }
        guard let snapshotAt = PackTimestamp.parse(wire.source.snapshotAt) else {
            throw PackError.payloadMalformed("source.snapshot_at")
        }
        guard !wire.source.license.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PackError.payloadMalformed("source.license")
        }
        guard !wire.source.attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PackError.payloadMalformed("source.attribution")
        }
        guard isValidPackPath(wire.pack.path) else { throw PackError.invalidPath }
        guard isLowercaseSHA256Hex(wire.pack.sha256) else { throw PackError.payloadMalformed("pack.sha256") }

        guard wire.pack.compressedSize > 0 else { throw PackError.payloadMalformed("pack.compressed_size") }
        guard wire.pack.compressedSize <= limits.maxCompressedBytes else {
            throw PackError.limitExceeded("compressed_size")
        }
        guard wire.pack.uncompressedSize > 0 else { throw PackError.payloadMalformed("pack.uncompressed_size") }
        guard wire.pack.uncompressedSize <= limits.maxUncompressedBytes else {
            throw PackError.limitExceeded("uncompressed_size")
        }
        guard wire.pack.recordCount >= 0 else { throw PackError.payloadMalformed("pack.record_count") }
        guard wire.pack.recordCount <= limits.maxRecords else { throw PackError.limitExceeded("record_count") }

        return PackManifest(
            manifestVersion: wire.manifestVersion,
            country: wire.country,
            generation: wire.generation,
            createdAt: createdAt,
            source: Source(
                name: wire.source.name,
                snapshotAt: snapshotAt,
                license: wire.source.license,
                attribution: wire.source.attribution,
                snapshotURL: wire.source.snapshotURL
            ),
            pack: Pack(
                path: wire.pack.path,
                format: wire.pack.format,
                packSchema: wire.pack.packSchema,
                sha256: wire.pack.sha256,
                compressedSize: wire.pack.compressedSize,
                uncompressedSize: wire.pack.uncompressedSize,
                recordCount: wire.pack.recordCount
            )
        )
    }

    /// `pack.path`: nur `[A-Za-z0-9._-]`, kein `/`, kein `..`, Endung `.lbpack`.
    static func isValidPackPath(_ path: String) -> Bool {
        let suffix = ".lbpack"
        guard path.utf8.count > suffix.utf8.count, path.utf8.count <= 255,
              path.hasSuffix(suffix), !path.contains("..")
        else { return false }
        return path.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                true
            default:
                false
            }
        }
    }

    static func isLowercaseSHA256Hex(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }

    private static func fieldPath(of error: DecodingError) -> String {
        let path: [any CodingKey]
        switch error {
        case .keyNotFound(let key, let context): path = context.codingPath + [key]
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            path = context.codingPath
        @unknown default: path = []
        }
        let joined = path.map(\.stringValue).joined(separator: ".")
        return joined.isEmpty ? "json" : joined
    }

    private struct VersionProbe: Decodable {
        let manifestVersion: Int

        enum CodingKeys: String, CodingKey {
            case manifestVersion = "manifest_version"
        }
    }

    private struct Wire: Decodable {
        let manifestVersion: Int
        let country: String
        let generation: Int64
        let createdAt: String
        let source: WireSource
        let pack: WirePack

        enum CodingKeys: String, CodingKey {
            case manifestVersion = "manifest_version"
            case country, generation
            case createdAt = "created_at"
            case source, pack
        }
    }

    private struct WireSource: Decodable {
        let name: String
        let snapshotAt: String
        let license: String
        let attribution: String
        let snapshotURL: String?

        enum CodingKeys: String, CodingKey {
            case name
            case snapshotAt = "snapshot_at"
            case license, attribution
            case snapshotURL = "snapshot_url"
        }
    }

    private struct WirePack: Decodable {
        let path: String
        let format: String
        let packSchema: Int
        let sha256: String
        let compressedSize: Int64
        let uncompressedSize: Int64
        let recordCount: Int

        enum CodingKeys: String, CodingKey {
            case path, format
            case packSchema = "pack_schema"
            case sha256
            case compressedSize = "compressed_size"
            case uncompressedSize = "uncompressed_size"
            case recordCount = "record_count"
        }
    }
}

/// Zeitstempel exakt im Format `YYYY-MM-DDTHH:MM:SSZ` (UTC, ohne Sekundenbruchteile).
enum PackTimestamp {
    static func parse(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count == 20,
              bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"), bytes[10] == UInt8(ascii: "T"),
              bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"), bytes[19] == UInt8(ascii: "Z")
        else { return nil }

        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let byte = bytes[index]
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            return value
        }

        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              (1...12).contains(month), (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second),
              day >= 1, day <= daysInMonth(year: year, month: month)
        else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = Int64(days) * 86_400 + Int64(hour * 3600 + minute * 60 + second)
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Tage seit 1970-01-01 im proleptischen Gregorianischen Kalender (H. Hinnant).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let monthIndex = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * monthIndex + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
