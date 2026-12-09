import Foundation

/// Maskiert Gerätenamen auf eine feste Positivliste von Modell-/Markenbegriffen,
/// damit niemals persönliche Gerätenamen (z. B. Vornamen) im Bericht landen.
public enum GlassesNameMasker: Sendable {
    private static let exactAllowedTokens: [(lowercase: String, canonical: String)] = [
        ("ray-ban", "Ray-Ban"),
        ("rb", "RB"),
        ("oakley", "Oakley"),
        ("meta", "Meta"),
        ("stories", "Stories"),
        ("frame", "Frame"),
        ("halo", "Halo"),
        ("mentra", "Mentra"),
        ("rokid", "Rokid"),
        ("spectacles", "Spectacles"),
        ("quest", "Quest"),
    ]

    private static let prefixAllowedTokens: [(lowercase: String, canonical: String)] = [
        ("mentra_live_ble", "MENTRA_LIVE_BLE"),
        ("mentra_live_bt", "MENTRA_LIVE_BT"),
        ("mentra_live", "mentra_live"),
    ]

    public static func mask(_ rawName: String?) -> String? {
        guard let rawName else { return nil }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rawTokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        var masked: [String] = []
        var previousWasBrilliantModel = false

        for token in rawTokens {
            let lower = token.lowercased()
            if let exact = exactAllowedTokens.first(where: { $0.lowercase == lower }) {
                append(exact.canonical, to: &masked)
                previousWasBrilliantModel = (exact.canonical == "Frame" || exact.canonical == "Halo")
                continue
            }
            if let prefix = prefixAllowedTokens.first(where: { lower.hasPrefix($0.lowercase) }) {
                append(prefix.canonical, to: &masked)
                if lower.count > prefix.lowercase.count {
                    append("‹Text›", to: &masked)
                }
                previousWasBrilliantModel = false
                continue
            }
            if previousWasBrilliantModel, token.count == 2, BLEUUID.isHexString(token) {
                append("‹2Hex›", to: &masked)
                previousWasBrilliantModel = false
                continue
            }
            append("‹Text›", to: &masked)
            previousWasBrilliantModel = false
        }

        let joined = masked.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    private static func append(_ token: String, to list: inout [String]) {
        if token == "‹Text›", list.last == "‹Text›" {
            return
        }
        list.append(token)
    }
}

public struct RedactedPayload: Codable, Hashable, Sendable {
    public let prefixHex: String
    public let totalLength: Int
    public let truncated: Bool

    public init(prefixHex: String, totalLength: Int, truncated: Bool) {
        self.prefixHex = prefixHex
        self.totalLength = totalLength
        self.truncated = truncated
    }
}

/// Kürzt Hersteller-Nutzdaten auf höchstens 8 Bytes Präfix plus Gesamtlänge.
public enum GlassesPayloadRedactor: Sendable {
    public static let maxPrefixBytes = 8

    public static func redact(_ payload: Data?) -> RedactedPayload? {
        guard let payload else { return nil }
        let prefix = Data(payload.prefix(maxPrefixBytes))
        let hex = BLEHex.formatData(prefix)
        let truncated = payload.count > maxPrefixBytes
        return RedactedPayload(
            prefixHex: truncated ? "\(hex) …" : hex,
            totalLength: payload.count,
            truncated: truncated
        )
    }
}

/// Filtert Service-UUIDs für Berichte auf 16-Bit-Standardwerte und bekannte Katalog-UUIDs.
public enum GlassesUUIDFilter: Sendable {
    public static func filter(_ normalizedUUIDs: [String], known128Bit: Set<String>) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in normalizedUUIDs {
            let uuid = BLEUUID.normalize(raw)
            let value: String
            if BLEUUID.isStandard16Bit(uuid) || known128Bit.contains(uuid) {
                value = uuid
            } else {
                value = "<custom-128bit>"
            }
            if seen.insert(value).inserted {
                result.append(value)
            }
        }
        return result
    }
}
