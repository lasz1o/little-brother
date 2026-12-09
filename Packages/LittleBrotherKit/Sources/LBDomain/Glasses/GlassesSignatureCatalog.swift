import Foundation

public enum GlassesVendorFamily: String, Codable, Hashable, Sendable, CaseIterable {
    case meta
    case snap
    case brilliantLabs
    case mentra
    case rokid
}

public enum GlassesConfidence: String, Codable, Hashable, Sendable, Comparable {
    case uncertain
    case possible
    case definite

    private var rank: Int {
        switch self {
        case .uncertain: 0
        case .possible: 1
        case .definite: 2
        }
    }

    public static func < (lhs: GlassesConfidence, rhs: GlassesConfidence) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum GlassesFalsePositiveNoteKey: String, Codable, Hashable, Sendable {
    case metaCompanyID = "meta_company_id"
    case metaServiceFD5F = "meta_service_fd5f"
    case luxotticaCompanyID = "luxottica_company_id"
    case metaNamePrefix = "meta_name_prefix"
    case metaQuest058E = "meta_quest_058e"
    case metaServiceFEB7 = "meta_service_feb7"
    case metaQuestFEB8 = "meta_quest_feb8"
    case snapUnverified = "snap_unverified"
    case rokidUnverified = "rokid_unverified"
}

public struct PayloadConstraint: Codable, Hashable, Sendable {
    public struct ByteExpectation: Codable, Hashable, Sendable {
        public let offset: Int
        public let value: UInt8

        public init(offset: Int, value: UInt8) {
            self.offset = offset
            self.value = value
        }
    }

    public struct ByteRangeExpectation: Codable, Hashable, Sendable {
        public let offset: Int
        public let min: UInt8
        public let max: UInt8

        public init(offset: Int, min: UInt8, max: UInt8) {
            self.offset = offset
            self.min = min
            self.max = max
        }
    }

    public struct ByteSequenceExpectation: Codable, Hashable, Sendable {
        public let offset: Int
        public let hex: String

        public init(offset: Int, hex: String) {
            self.offset = offset
            self.hex = hex
        }
    }

    public let minLength: Int
    public let byteEquals: [ByteExpectation]
    public let byteRanges: [ByteRangeExpectation]
    public let byteSequences: [ByteSequenceExpectation]

    public init(
        minLength: Int,
        byteEquals: [ByteExpectation] = [],
        byteRanges: [ByteRangeExpectation] = [],
        byteSequences: [ByteSequenceExpectation] = []
    ) {
        self.minLength = minLength
        self.byteEquals = byteEquals
        self.byteRanges = byteRanges
        self.byteSequences = byteSequences
    }

    public func matches(_ payload: Data) -> Bool {
        guard payload.count >= minLength else { return false }
        let bytes = Array(payload)
        for item in byteEquals {
            guard item.offset >= 0, item.offset < bytes.count, bytes[item.offset] == item.value else {
                return false
            }
        }
        for range in byteRanges {
            guard range.offset >= 0, range.offset < bytes.count else { return false }
            let byte = bytes[range.offset]
            guard byte >= range.min && byte <= range.max else { return false }
        }
        for sequence in byteSequences {
            guard sequence.offset >= 0, let expected = BLEHex.parseData(sequence.hex) else { return false }
            let end = sequence.offset + expected.count
            guard end <= bytes.count else { return false }
            if !bytes[sequence.offset..<end].elementsEqual(expected) {
                return false
            }
        }
        return true
    }
}

public struct GlassesSignatureRule: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let vendorFamily: GlassesVendorFamily
    public let displayName: String
    public let confidence: GlassesConfidence
    public let companyID: String?
    public let payloadConstraint: PayloadConstraint?
    public let serviceUUIDs: [String]?
    public let namePrefixes: [String]?
    public let nameRegex: String?
    public let falsePositiveNoteKey: GlassesFalsePositiveNoteKey?
    public let evidence: String
    public let evidenceURL: String

    public init(
        id: String,
        vendorFamily: GlassesVendorFamily,
        displayName: String,
        confidence: GlassesConfidence,
        companyID: String? = nil,
        payloadConstraint: PayloadConstraint? = nil,
        serviceUUIDs: [String]? = nil,
        namePrefixes: [String]? = nil,
        nameRegex: String? = nil,
        falsePositiveNoteKey: GlassesFalsePositiveNoteKey? = nil,
        evidence: String,
        evidenceURL: String
    ) {
        self.id = id
        self.vendorFamily = vendorFamily
        self.displayName = displayName
        self.confidence = confidence
        self.companyID = companyID
        self.payloadConstraint = payloadConstraint
        self.serviceUUIDs = serviceUUIDs
        self.namePrefixes = namePrefixes
        self.nameRegex = nameRegex
        self.falsePositiveNoteKey = falsePositiveNoteKey
        self.evidence = evidence
        self.evidenceURL = evidenceURL
    }

    var parsedCompanyID: UInt16? {
        companyID.flatMap(BLEHex.parseCompanyID)
    }

    var normalizedServiceUUIDs: [String] {
        (serviceUUIDs ?? []).map(BLEUUID.normalize)
    }
}

public struct GlassesSignatureExclusions: Codable, Hashable, Sendable {
    public let namePrefixes: [String]
    public let companyIDs: [String]

    public init(namePrefixes: [String] = [], companyIDs: [String] = []) {
        self.namePrefixes = namePrefixes
        self.companyIDs = companyIDs
    }

    var parsedCompanyIDs: Set<UInt16> {
        Set(companyIDs.compactMap(BLEHex.parseCompanyID))
    }
}

public struct ProximityDefaults: Codable, Hashable, Sendable {
    public let windowSeconds: TimeInterval
    public let maxSamples: Int
    public let nearThresholdDB: Int
    public let mediumThresholdDB: Int
    public let minValidRSSI: Int
    public let hysteresisDB: Int

    public static let `default` = ProximityDefaults(
        windowSeconds: 10,
        maxSamples: 9,
        nearThresholdDB: -62,
        mediumThresholdDB: -75,
        minValidRSSI: -90,
        hysteresisDB: 3
    )

    public init(
        windowSeconds: TimeInterval = 10,
        maxSamples: Int = 9,
        nearThresholdDB: Int = -62,
        mediumThresholdDB: Int = -75,
        minValidRSSI: Int = -90,
        hysteresisDB: Int = 3
    ) {
        self.windowSeconds = windowSeconds
        self.maxSamples = maxSamples
        self.nearThresholdDB = nearThresholdDB
        self.mediumThresholdDB = mediumThresholdDB
        self.minValidRSSI = minValidRSSI
        self.hysteresisDB = hysteresisDB
    }
}

public enum GlassesCatalogError: Error, Equatable, Sendable {
    case missingResource
    case unsupportedSchemaVersion(Int)
    case duplicateRuleID(String)
    case invalidCompanyID(String)
    case invalidServiceUUID(String)
    case invalidPayloadHex(String)
    case invalidRegex(String)
    case emptyRuleCriteria(String)
    case invalidProximityDefaults
}

public struct GlassesSignatureCatalog: Codable, Hashable, Sendable {
    public static let supportedSchemaVersion = 1

    public let schemaVersion: Int
    public let catalogVersion: String
    public let updatedAt: String
    public let proximityDefaults: ProximityDefaults?
    public let exclusions: GlassesSignatureExclusions
    public let rules: [GlassesSignatureRule]

    public init(
        schemaVersion: Int,
        catalogVersion: String,
        updatedAt: String,
        proximityDefaults: ProximityDefaults? = nil,
        exclusions: GlassesSignatureExclusions,
        rules: [GlassesSignatureRule]
    ) throws {
        self.schemaVersion = schemaVersion
        self.catalogVersion = catalogVersion
        self.updatedAt = updatedAt
        self.proximityDefaults = proximityDefaults
        self.exclusions = exclusions
        self.rules = rules
        try validate()
    }

    public static func load(from data: Data) throws -> GlassesSignatureCatalog {
        let catalog = try JSONDecoder().decode(GlassesSignatureCatalog.self, from: data)
        try catalog.validate()
        return catalog
    }

    public static func bundled() throws -> GlassesSignatureCatalog {
        guard let url = Bundle.module.url(forResource: "glasses-signatures-v1", withExtension: "json") else {
            throw GlassesCatalogError.missingResource
        }
        let data = try Data(contentsOf: url)
        return try load(from: data)
    }

    /// Bekannte 128-Bit-Service-UUIDs aus dem Katalog (dürfen ungekürzt in technische Berichte).
    public var known128BitServiceUUIDs: Set<String> {
        var result = Set<String>()
        for rule in rules {
            for uuid in rule.normalizedServiceUUIDs where !BLEUUID.isStandard16Bit(uuid) {
                result.insert(uuid)
            }
        }
        return result
    }

    public func validate() throws {
        guard schemaVersion == Self.supportedSchemaVersion else {
            throw GlassesCatalogError.unsupportedSchemaVersion(schemaVersion)
        }
        if let proximityDefaults {
            guard proximityDefaults.windowSeconds > 0,
                  proximityDefaults.maxSamples > 0,
                  proximityDefaults.nearThresholdDB > proximityDefaults.mediumThresholdDB,
                  proximityDefaults.mediumThresholdDB > proximityDefaults.minValidRSSI,
                  proximityDefaults.hysteresisDB >= 0 else {
                throw GlassesCatalogError.invalidProximityDefaults
            }
        }
        for cid in exclusions.companyIDs {
            guard BLEHex.parseCompanyID(cid) != nil else {
                throw GlassesCatalogError.invalidCompanyID(cid)
            }
        }
        var seenIDs = Set<String>()
        for rule in rules {
            guard seenIDs.insert(rule.id).inserted else {
                throw GlassesCatalogError.duplicateRuleID(rule.id)
            }
            if let cid = rule.companyID, BLEHex.parseCompanyID(cid) == nil {
                throw GlassesCatalogError.invalidCompanyID(cid)
            }
            for rawUUID in rule.serviceUUIDs ?? [] {
                let normalized = BLEUUID.normalize(rawUUID)
                guard BLEUUID.isValidUUIDFormat(normalized) else {
                    throw GlassesCatalogError.invalidServiceUUID(rawUUID)
                }
            }
            if let constraint = rule.payloadConstraint {
                for sequence in constraint.byteSequences where BLEHex.parseData(sequence.hex) == nil {
                    throw GlassesCatalogError.invalidPayloadHex(sequence.hex)
                }
            }
            if let pattern = rule.nameRegex {
                do {
                    _ = try NSRegularExpression(pattern: pattern)
                } catch {
                    throw GlassesCatalogError.invalidRegex(pattern)
                }
            }
            let hasCriteria = rule.companyID != nil
                || !(rule.serviceUUIDs ?? []).isEmpty
                || !(rule.namePrefixes ?? []).isEmpty
                || rule.nameRegex != nil
            guard hasCriteria else {
                throw GlassesCatalogError.emptyRuleCriteria(rule.id)
            }
        }
    }
}
