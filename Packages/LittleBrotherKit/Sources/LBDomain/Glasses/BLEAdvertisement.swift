import Foundation

/// Werkzeuge zum Normieren von Bluetooth-UUIDs und Hex-Daten.
public enum BLEUUID: Sendable {
    private static let baseSuffix = "-0000-1000-8000-00805F9B34FB"

    /// Vereinheitlicht 16-, 32- und 128-Bit-UUIDs in Großbuchstaben.
    /// Bluetooth-Basis-UUIDs mit 16-Bit-Anteil (`0000XXXX-0000-1000-8000-00805F9B34FB`) werden auf die
    /// vierstellige Kurzform (`XXXX`) zurückgeführt.
    public static func normalize(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("0X") {
            cleaned.removeFirst(2)
        }
        if cleaned.count == 36, cleaned.hasPrefix("0000"), cleaned.hasSuffix(baseSuffix) {
            let start = cleaned.index(cleaned.startIndex, offsetBy: 4)
            let end = cleaned.index(cleaned.startIndex, offsetBy: 8)
            return String(cleaned[start..<end])
        }
        if cleaned.count == 8, cleaned.hasPrefix("0000"), isHexString(cleaned) {
            return String(cleaned.dropFirst(4))
        }
        return cleaned
    }

    public static func isStandard16Bit(_ normalized: String) -> Bool {
        normalized.count == 4 && isHexString(normalized)
    }

    public static func isValidUUIDFormat(_ normalized: String) -> Bool {
        if normalized.count == 4 || normalized.count == 8 {
            return isHexString(normalized)
        }
        return UUID(uuidString: normalized) != nil
    }

    public static func isHexString(_ string: String) -> Bool {
        !string.isEmpty && string.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value)
                || (65...70).contains(scalar.value)
                || (97...102).contains(scalar.value)
        }
    }
}

public enum BLEHex: Sendable {
    public static func parseCompanyID(_ text: String) -> UInt16? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("0x") {
            cleaned.removeFirst(2)
        }
        guard cleaned.count == 4, BLEUUID.isHexString(cleaned) else { return nil }
        return UInt16(cleaned, radix: 16)
    }

    public static func formatCompanyID(_ id: UInt16) -> String {
        String(format: "0x%04X", id)
    }

    public static func parseData(_ hex: String) -> Data? {
        let cleaned = hex.filter { !$0.isWhitespace }
        guard cleaned.count.isMultiple(of: 2), BLEUUID.isHexString(cleaned) || cleaned.isEmpty else {
            return nil
        }
        var data = Data()
        data.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    public static func formatData(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

/// Flüchtige Repräsentation eines empfangenen BLE-Advertising-Pakets.
/// `peripheralID` existiert nur zur Bündelung innerhalb einer laufenden Sitzung im RAM und wird
/// niemals gespeichert oder exportiert.
public struct BLEAdvertisement: Hashable, Sendable {
    public let peripheralID: UUID
    public let receivedAt: Date
    public let rssi: Int?
    public let companyID: UInt16?
    public let manufacturerPayload: Data?
    public let serviceUUIDs: [String]
    public let serviceData: [String: Data]
    public let localName: String?
    public let txPowerLevel: Int?
    public let isConnectable: Bool?

    public init(
        peripheralID: UUID,
        receivedAt: Date,
        rssi: Int?,
        companyID: UInt16? = nil,
        manufacturerPayload: Data? = nil,
        serviceUUIDs: [String] = [],
        serviceData: [String: Data] = [:],
        localName: String? = nil,
        txPowerLevel: Int? = nil,
        isConnectable: Bool? = nil
    ) {
        self.peripheralID = peripheralID
        self.receivedAt = receivedAt
        // Laut CoreBluetooth-Header bedeutet 127 „RSSI nicht verfügbar“.
        self.rssi = (rssi == 127) ? nil : rssi
        self.companyID = companyID
        self.manufacturerPayload = manufacturerPayload
        self.serviceUUIDs = Self.deduplicate(serviceUUIDs.map(BLEUUID.normalize))
        var normalizedServiceData: [String: Data] = [:]
        for (key, value) in serviceData {
            normalizedServiceData[BLEUUID.normalize(key)] = value
        }
        self.serviceData = normalizedServiceData
        self.localName = localName?.isEmpty == true ? nil : localName
        self.txPowerLevel = txPowerLevel
        self.isConnectable = isConnectable
    }

    /// Zerlegt iOS-`CBAdvertisementDataManufacturerDataKey`: die ersten 2 Bytes als
    /// Little-Endian-Company-ID, gefolgt von den Nutzdaten.
    public static func parseManufacturerData(_ raw: Data) -> (companyID: UInt16, payload: Data)? {
        guard raw.count >= 2 else { return nil }
        let first = raw[raw.startIndex]
        let second = raw[raw.index(after: raw.startIndex)]
        let companyID = UInt16(first) | (UInt16(second) << 8)
        let payload = Data(raw.dropFirst(2))
        return (companyID, payload)
    }

    /// Parst rohe AD-Strukturen (Länge, AD-Typ, Wert), wie sie im BLE-Advertising über die Luft
    /// gesendet werden. Dient Tests mit belegten Byte-Mitschnitten.
    public static func parseRawADVPayload(
        _ raw: Data,
        peripheralID: UUID = UUID(),
        receivedAt: Date = Date(),
        rssi: Int? = -65,
        isConnectable: Bool? = nil
    ) -> BLEAdvertisement {
        var companyID: UInt16?
        var manufacturerPayload: Data?
        var serviceUUIDs: [String] = []
        var serviceData: [String: Data] = [:]
        var localName: String?
        var txPowerLevel: Int?

        let bytes = Array(raw)
        var offset = 0
        while offset < bytes.count {
            let length = Int(bytes[offset])
            if length == 0 { break }
            let nextOffset = offset + 1 + length
            guard nextOffset <= bytes.count else { break }
            let adType = bytes[offset + 1]
            let value = Array(bytes[(offset + 2)..<nextOffset])

            switch adType {
            case 0x02, 0x03:
                serviceUUIDs.append(contentsOf: parse16BitUUIDList(value))
            case 0x04, 0x05:
                serviceUUIDs.append(contentsOf: parse32BitUUIDList(value))
            case 0x06, 0x07:
                serviceUUIDs.append(contentsOf: parse128BitUUIDList(value))
            case 0x08, 0x09:
                if let parsedName = String(bytes: value, encoding: .utf8), !parsedName.isEmpty {
                    // Vollständiger Name (0x09) hat Vorrang vor gekürztem (0x08).
                    if adType == 0x09 || localName == nil {
                        localName = parsedName
                    }
                }
            case 0x0A:
                if let byte = value.first {
                    txPowerLevel = Int(Int8(bitPattern: byte))
                }
            case 0x16:
                if value.count >= 2 {
                    let uuid = String(format: "%02X%02X", value[1], value[0])
                    serviceData[uuid] = Data(value.dropFirst(2))
                }
            case 0xFF:
                if let parsed = parseManufacturerData(Data(value)) {
                    companyID = parsed.companyID
                    manufacturerPayload = parsed.payload
                }
            default:
                break
            }
            offset = nextOffset
        }

        return BLEAdvertisement(
            peripheralID: peripheralID,
            receivedAt: receivedAt,
            rssi: rssi,
            companyID: companyID,
            manufacturerPayload: manufacturerPayload,
            serviceUUIDs: serviceUUIDs,
            serviceData: serviceData,
            localName: localName,
            txPowerLevel: txPowerLevel,
            isConnectable: isConnectable
        )
    }

    private static func parse16BitUUIDList(_ bytes: [UInt8]) -> [String] {
        var result: [String] = []
        var i = 0
        while i + 1 < bytes.count {
            result.append(String(format: "%02X%02X", bytes[i + 1], bytes[i]))
            i += 2
        }
        return result
    }

    private static func parse32BitUUIDList(_ bytes: [UInt8]) -> [String] {
        var result: [String] = []
        var i = 0
        while i + 3 < bytes.count {
            result.append(String(format: "%02X%02X%02X%02X", bytes[i + 3], bytes[i + 2], bytes[i + 1], bytes[i]))
            i += 4
        }
        return result
    }

    private static func parse128BitUUIDList(_ bytes: [UInt8]) -> [String] {
        var result: [String] = []
        var i = 0
        while i + 15 < bytes.count {
            let reversed = Array(bytes[i..<(i + 16)].reversed())
            let uuidString = String(
                format: "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
                reversed[0], reversed[1], reversed[2], reversed[3],
                reversed[4], reversed[5], reversed[6], reversed[7],
                reversed[8], reversed[9], reversed[10], reversed[11],
                reversed[12], reversed[13], reversed[14], reversed[15]
            )
            result.append(uuidString)
            i += 16
        }
        return result
    }

    private static func deduplicate(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
