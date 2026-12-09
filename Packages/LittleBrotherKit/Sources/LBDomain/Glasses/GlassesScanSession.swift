import Foundation

public enum BluetoothAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case restricted
    case allowed
}

public enum BluetoothRadioState: Equatable, Sendable {
    case unknown
    case resetting
    case unsupported
    case unauthorized
    case poweredOff
    case poweredOn
}

public enum BluetoothUnavailableReason: Equatable, Sendable {
    case poweredOff
    case unauthorized
    case unsupported
    case resetting
}

public enum GlassesScanEndReason: String, Codable, Equatable, Sendable {
    case userStopped
    case maxDurationReached
    case appBackgrounded
    case bluetoothUnavailable
}

public struct GlassesFamilyDetection: Equatable, Sendable, Identifiable {
    public var id: GlassesVendorFamily { vendorFamily }
    public let vendorFamily: GlassesVendorFamily
    public let confidence: GlassesConfidence
    public let matchedRuleIDs: [String]
    public let falsePositiveNoteKey: GlassesFalsePositiveNoteKey?
    public let proximityBand: ProximityBand?
    public let firstSeenAt: Date
    public let lastSeenAt: Date

    public init(
        vendorFamily: GlassesVendorFamily,
        confidence: GlassesConfidence,
        matchedRuleIDs: [String],
        falsePositiveNoteKey: GlassesFalsePositiveNoteKey?,
        proximityBand: ProximityBand?,
        firstSeenAt: Date,
        lastSeenAt: Date
    ) {
        self.vendorFamily = vendorFamily
        self.confidence = confidence
        self.matchedRuleIDs = matchedRuleIDs
        self.falsePositiveNoteKey = falsePositiveNoteKey
        self.proximityBand = proximityBand
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }
}

public struct GlassesSessionHitRecord: Codable, Hashable, Sendable {
    public let vendorFamily: GlassesVendorFamily
    public let confidence: GlassesConfidence
    public let matchedRuleIDs: [String]
    public let falsePositiveNoteKey: GlassesFalsePositiveNoteKey?
    public let companyID: String?
    public let payload: RedactedPayload?
    public let serviceUUIDs: [String]
    public let maskedName: String?
    public let maxRSSIRoundedDB: Int?
    public let proximityBand: ProximityBand?
    public let txPowerLevel: Int?
    public let isConnectable: Bool?

    public init(
        vendorFamily: GlassesVendorFamily,
        confidence: GlassesConfidence,
        matchedRuleIDs: [String],
        falsePositiveNoteKey: GlassesFalsePositiveNoteKey?,
        companyID: String?,
        payload: RedactedPayload?,
        serviceUUIDs: [String],
        maskedName: String?,
        maxRSSIRoundedDB: Int?,
        proximityBand: ProximityBand?,
        txPowerLevel: Int?,
        isConnectable: Bool?
    ) {
        self.vendorFamily = vendorFamily
        self.confidence = confidence
        self.matchedRuleIDs = matchedRuleIDs
        self.falsePositiveNoteKey = falsePositiveNoteKey
        self.companyID = companyID
        self.payload = payload
        self.serviceUUIDs = serviceUUIDs
        self.maskedName = maskedName
        self.maxRSSIRoundedDB = maxRSSIRoundedDB
        self.proximityBand = proximityBand
        self.txPowerLevel = txPowerLevel
        self.isConnectable = isConnectable
    }
}

public struct GlassesUnmatchedSignature: Codable, Hashable, Sendable {
    public let companyID: String?
    public let serviceUUIDs: [String]
    public let proximityBand: ProximityBand?

    public init(companyID: String?, serviceUUIDs: [String], proximityBand: ProximityBand?) {
        self.companyID = companyID
        self.serviceUUIDs = serviceUUIDs
        self.proximityBand = proximityBand
    }
}

public struct GlassesScanSummary: Equatable, Sendable {
    public let startedAt: Date
    public let endedAt: Date
    public let durationSeconds: TimeInterval
    public let endReason: GlassesScanEndReason
    public let totalPacketCount: Int
    public let distinctDeviceCount: Int
    public let includeUncertain: Bool
    public let detections: [GlassesFamilyDetection]
    public let anonymizedHits: [GlassesSessionHitRecord]
    public let unmatchedSignatures: [GlassesUnmatchedSignature]

    public init(
        startedAt: Date,
        endedAt: Date,
        durationSeconds: TimeInterval,
        endReason: GlassesScanEndReason,
        totalPacketCount: Int,
        distinctDeviceCount: Int,
        includeUncertain: Bool,
        detections: [GlassesFamilyDetection],
        anonymizedHits: [GlassesSessionHitRecord],
        unmatchedSignatures: [GlassesUnmatchedSignature]
    ) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.endReason = endReason
        self.totalPacketCount = totalPacketCount
        self.distinctDeviceCount = distinctDeviceCount
        self.includeUncertain = includeUncertain
        self.detections = detections
        self.anonymizedHits = anonymizedHits
        self.unmatchedSignatures = unmatchedSignatures
    }
}

/// Reine Zustandsmaschine einer Vordergrund-Scan-Sitzung.
/// Alle empfangenen Pakete und Peripheral-UUIDs bleiben nur flüchtig im Arbeitsspeicher und werden
/// beim Beenden anonymisiert oder verworfen.
public struct GlassesScanSession: Sendable {
    private struct PeripheralBuffer: Sendable {
        var advertisement: BLEAdvertisement
        var proximity: ProximityEstimator
        var firstSeenAt: Date
        var lastSeenAt: Date
        var isExcluded: Bool = false
        var lastMatch: GlassesMatch?
    }

    private struct HitDedupeKey: Hashable, Sendable {
        let vendorFamily: GlassesVendorFamily
        let matchedRuleIDs: [String]
        let companyID: String?
        let prefixHex: String?
        let totalPayloadLength: Int?
        let serviceUUIDs: [String]
        let maskedName: String?
    }

    private struct UnmatchedKey: Hashable, Sendable {
        let companyID: String?
        let serviceUUIDs: [String]
    }

    public enum State: Equatable, Sendable {
        case idle
        case scanning(startedAt: Date, deadline: Date)
        case finished(GlassesScanSummary)
    }

    public let catalog: GlassesSignatureCatalog
    public let maxDuration: TimeInterval
    public let flickerCooldown: TimeInterval
    public let mergeWindow: TimeInterval

    private let matcher: GlassesMatcher
    private let proximityDefaults: ProximityDefaults
    private var buffers: [UUID: PeripheralBuffer] = [:]
    private var distinctPeripherals: Set<UUID> = []
    private var notifiedFamilies: [GlassesVendorFamily: Date] = [:]
    private var totalPacketCount = 0
    private var unmatchedPeripherals: [UUID: (key: UnmatchedKey, band: ProximityBand)] = [:]
    private var retiredUnmatchedBands: [UnmatchedKey: ProximityBand] = [:]
    private var currentDetections: [GlassesVendorFamily: GlassesFamilyDetection] = [:]
    private var includeUncertain = false

    public private(set) var state: State = .idle

    public var detections: [GlassesFamilyDetection] {
        currentDetections.values.sorted { lhs, rhs in
            if lhs.confidence != rhs.confidence {
                return lhs.confidence > rhs.confidence
            }
            return lhs.lastSeenAt > rhs.lastSeenAt
        }
    }

    public init(
        catalog: GlassesSignatureCatalog,
        maxDuration: TimeInterval = 30 * 60,
        flickerCooldown: TimeInterval = 10,
        mergeWindow: TimeInterval = 10
    ) {
        self.catalog = catalog
        self.maxDuration = maxDuration
        self.flickerCooldown = flickerCooldown
        self.mergeWindow = mergeWindow
        self.matcher = GlassesMatcher(catalog: catalog)
        self.proximityDefaults = catalog.proximityDefaults ?? .default
    }

    public mutating func start(at now: Date, includeUncertain: Bool) {
        reset()
        self.includeUncertain = includeUncertain
        state = .scanning(startedAt: now, deadline: now.addingTimeInterval(maxDuration))
    }

    /// Wertet ein empfangenes Paket aus. Gibt nur beim ersten gültigen Treffer je Herstellerumfeld
    /// einen Wert zurück (für Haptik und VoiceOver-Ansage).
    @discardableResult
    public mutating func ingest(_ advertisement: BLEAdvertisement, includeUncertain: Bool) -> GlassesFamilyDetection? {
        guard case .scanning = state else { return nil }
        self.includeUncertain = includeUncertain
        totalPacketCount += 1
        distinctPeripherals.insert(advertisement.peripheralID)

        let id = advertisement.peripheralID
        let hadMatchBefore = buffers[id]?.lastMatch != nil
        var buffer: PeripheralBuffer
        if var existing = buffers[id] {
            if advertisement.receivedAt.timeIntervalSince(existing.lastSeenAt) <= mergeWindow {
                existing.advertisement = merge(existing: existing.advertisement, incoming: advertisement)
            } else {
                existing.advertisement = advertisement
                existing.isExcluded = false
                existing.lastMatch = nil
            }
            existing.lastSeenAt = advertisement.receivedAt
            buffer = existing
        } else {
            buffer = PeripheralBuffer(
                advertisement: advertisement,
                proximity: ProximityEstimator(defaults: proximityDefaults),
                firstSeenAt: advertisement.receivedAt,
                lastSeenAt: advertisement.receivedAt
            )
        }

        if let rssi = advertisement.rssi {
            _ = buffer.proximity.record(rssi: rssi, at: advertisement.receivedAt)
        }

        let result = matcher.evaluate(buffer.advertisement, includeUncertain: includeUncertain)
        switch result {
        case .excluded:
            buffer.isExcluded = true
            buffer.lastMatch = nil
            unmatchedPeripherals.removeValue(forKey: id)
        case .matched(let match):
            buffer.isExcluded = false
            buffer.lastMatch = match
            unmatchedPeripherals.removeValue(forKey: id)
        case .noMatch:
            buffer.lastMatch = nil
            recordUnmatched(buffer.advertisement, for: id, band: buffer.proximity.currentBand)
        }

        buffers[id] = buffer
        // Aufräumen und Neuberechnung nur, wenn nötig: Bei Dauerscan mit Duplikaten treffen in
        // belebter Umgebung hunderte Pakete je Sekunde ein, fast alle ohne Bezug zu einem Treffer.
        if totalPacketCount.isMultiple(of: 50) {
            pruneInactiveNonMatchedBuffers(relativeTo: advertisement.receivedAt)
        }
        if hadMatchBefore || result != .noMatch {
            recomputeDetections()
        }

        if case .matched(let match) = result, !buffer.isExcluded {
            let family = match.vendorFamily
            let alreadyNotified = notifiedFamilies[family] != nil
            if !alreadyNotified, let detection = currentDetections[family] {
                notifiedFamilies[family] = advertisement.receivedAt
                return detection
            }
        }
        return nil
    }

    /// Wertet den aktuellen Sitzungspuffer nach Änderung des Schalters „Unsichere Signaturen“ neu aus.
    public mutating func updateIncludeUncertain(_ enabled: Bool, at now: Date) {
        self.includeUncertain = enabled
        guard case .scanning = state else { return }
        for (id, var buffer) in buffers {
            let result = matcher.evaluate(buffer.advertisement, includeUncertain: enabled)
            switch result {
            case .excluded:
                buffer.isExcluded = true
                buffer.lastMatch = nil
            case .matched(let match):
                if !buffer.isExcluded {
                    buffer.lastMatch = match
                }
            case .noMatch:
                buffer.lastMatch = nil
            }
            buffers[id] = buffer
        }
        recomputeDetections(preserveRecentWithinCooldownAt: enabled ? nil : now)
    }

    @discardableResult
    public mutating func tick(at now: Date) -> GlassesScanSummary? {
        guard case .scanning(_, let deadline) = state else { return nil }
        if now >= deadline {
            return finish(reason: .maxDurationReached, at: deadline)
        }
        return nil
    }

    @discardableResult
    public mutating func finish(reason: GlassesScanEndReason, at now: Date) -> GlassesScanSummary {
        if case .finished(let existing) = state {
            return existing
        }
        let startedAt: Date
        if case .scanning(let start, _) = state {
            startedAt = start
        } else {
            startedAt = now
        }
        let endedAt = max(startedAt, now)
        let duration = max(0, endedAt.timeIntervalSince(startedAt))
        let sortedDetections = detections
        let hits = buildAnonymizedHits()
        let unmatched = buildUnmatchedSignatures()

        let summary = GlassesScanSummary(
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: duration,
            endReason: reason,
            totalPacketCount: totalPacketCount,
            distinctDeviceCount: distinctPeripherals.count,
            includeUncertain: includeUncertain,
            detections: sortedDetections,
            anonymizedHits: hits,
            unmatchedSignatures: unmatched
        )

        // Alle flüchtigen Peripheral-IDs nach Abschluss sofort freigeben.
        buffers.removeAll()
        distinctPeripherals.removeAll()
        unmatchedPeripherals.removeAll()
        retiredUnmatchedBands.removeAll()
        notifiedFamilies.removeAll()
        state = .finished(summary)
        return summary
    }

    public mutating func reset() {
        buffers.removeAll()
        distinctPeripherals.removeAll()
        unmatchedPeripherals.removeAll()
        retiredUnmatchedBands.removeAll()
        notifiedFamilies.removeAll()
        currentDetections.removeAll()
        totalPacketCount = 0
        state = .idle
    }

    private func merge(existing: BLEAdvertisement, incoming: BLEAdvertisement) -> BLEAdvertisement {
        let mergedServices = Array(Set(existing.serviceUUIDs).union(incoming.serviceUUIDs)).sorted()
        var mergedServiceData = existing.serviceData
        for (key, value) in incoming.serviceData {
            mergedServiceData[key] = value
        }
        return BLEAdvertisement(
            peripheralID: existing.peripheralID,
            receivedAt: incoming.receivedAt,
            rssi: incoming.rssi ?? existing.rssi,
            companyID: incoming.companyID ?? existing.companyID,
            manufacturerPayload: incoming.manufacturerPayload ?? existing.manufacturerPayload,
            serviceUUIDs: mergedServices,
            serviceData: mergedServiceData,
            localName: incoming.localName ?? existing.localName,
            txPowerLevel: incoming.txPowerLevel ?? existing.txPowerLevel,
            isConnectable: incoming.isConnectable ?? existing.isConnectable
        )
    }

    private mutating func recordUnmatched(_ ad: BLEAdvertisement, for peripheralID: UUID, band: ProximityBand?) {
        let known128 = catalog.known128BitServiceUUIDs
        let services = GlassesUUIDFilter.filter(ad.serviceUUIDs, known128Bit: known128).sorted()
        let cidHex = ad.companyID.map(BLEHex.formatCompanyID)
        guard cidHex != nil || !services.isEmpty else { return }
        let key = UnmatchedKey(companyID: cidHex, serviceUUIDs: services)
        let effectiveBand = band ?? .far
        if let current = unmatchedPeripherals[peripheralID], current.key == key {
            unmatchedPeripherals[peripheralID] = (key, max(current.band, effectiveBand))
        } else {
            unmatchedPeripherals[peripheralID] = (key, effectiveBand)
        }
    }

    private mutating func pruneInactiveNonMatchedBuffers(relativeTo now: Date) {
        guard buffers.count > 120 else { return }
        let staleCutoff = now.addingTimeInterval(-max(mergeWindow, flickerCooldown) * 2)
        let removable = buffers.compactMap { id, buffer -> UUID? in
            if buffer.lastMatch == nil && !buffer.isExcluded && buffer.lastSeenAt < staleCutoff {
                return id
            }
            return nil
        }
        for id in removable {
            buffers.removeValue(forKey: id)
            if let item = unmatchedPeripherals.removeValue(forKey: id) {
                mergeUnmatchedBand(key: item.key, band: item.band, into: &retiredUnmatchedBands)
            }
        }
    }

    /// Obergrenze der im RAM gehaltenen Kombinationen aus Company ID und Service-UUIDs.
    private static let maxRetainedUnmatchedKeys = 300
    /// Höchstzahl der Einträge im Bericht.
    public static let maxReportedUnmatchedSignatures = 30

    /// Merkt sich je Kombination die beste Nähe-Stufe. Ist der Speicher voll, verdrängt eine nähere
    /// Kombination eine fernere; so bleibt eine nahe, spät gesehene Kennung im Bericht.
    private func mergeUnmatchedBand(key: UnmatchedKey, band: ProximityBand, into dict: inout [UnmatchedKey: ProximityBand]) {
        if let existing = dict[key] {
            dict[key] = max(existing, band)
            return
        }
        if dict.count < Self.maxRetainedUnmatchedKeys {
            dict[key] = band
            return
        }
        guard let farthest = dict.min(by: { $0.value < $1.value }), farthest.value < band else { return }
        dict.removeValue(forKey: farthest.key)
        dict[key] = band
    }

    private mutating func recomputeDetections(preserveRecentWithinCooldownAt cooldownNow: Date? = nil) {
        var next: [GlassesVendorFamily: GlassesFamilyDetection] = [:]
        let orderedBuffers = buffers.values.filter { !$0.isExcluded && $0.lastMatch != nil }.sorted { lhs, rhs in
            if lhs.firstSeenAt != rhs.firstSeenAt {
                return lhs.firstSeenAt < rhs.firstSeenAt
            }
            return lhs.advertisement.peripheralID.uuidString < rhs.advertisement.peripheralID.uuidString
        }

        // Die Nähe-Stufe eines Umfelds stammt nur von Geräten, die zuletzt (innerhalb des
        // Zusammenführungsfensters vor der jüngsten Wahrnehmung) gesehen wurden. Sonst zeigte ein
        // längst verschwundenes nahes Gerät dauerhaft „nah“ neben „gerade eben“.
        var latestSeen: [GlassesVendorFamily: Date] = [:]
        for buffer in orderedBuffers {
            guard !buffer.isExcluded, let match = buffer.lastMatch else { continue }
            latestSeen[match.vendorFamily] = max(latestSeen[match.vendorFamily] ?? buffer.lastSeenAt, buffer.lastSeenAt)
        }

        for buffer in orderedBuffers {
            guard !buffer.isExcluded, let match = buffer.lastMatch else { continue }
            let family = match.vendorFamily
            let isCurrent = latestSeen[family].map { $0.timeIntervalSince(buffer.lastSeenAt) <= mergeWindow } ?? true
            let band = isCurrent ? buffer.proximity.currentBand : nil

            if let existing = next[family] {
                let mergedConfidence = max(existing.confidence, match.confidence)
                let mergedRules = deduplicatePreservingOrder(existing.matchedRuleIDs + match.matchedRuleIDs)
                let mergedBand: ProximityBand? = switch (existing.proximityBand, band) {
                case (let a?, let b?): max(a, b)
                case (let a?, nil): a
                case (nil, let b?): b
                case (nil, nil): nil
                }
                let mergedNote = existing.falsePositiveNoteKey ?? match.falsePositiveNoteKey
                next[family] = GlassesFamilyDetection(
                    vendorFamily: family,
                    confidence: mergedConfidence,
                    matchedRuleIDs: mergedRules,
                    falsePositiveNoteKey: mergedNote,
                    proximityBand: mergedBand,
                    firstSeenAt: min(existing.firstSeenAt, buffer.firstSeenAt),
                    lastSeenAt: max(existing.lastSeenAt, buffer.lastSeenAt)
                )
            } else {
                next[family] = GlassesFamilyDetection(
                    vendorFamily: family,
                    confidence: match.confidence,
                    matchedRuleIDs: match.matchedRuleIDs,
                    falsePositiveNoteKey: match.falsePositiveNoteKey,
                    proximityBand: band,
                    firstSeenAt: buffer.firstSeenAt,
                    lastSeenAt: buffer.lastSeenAt
                )
            }
        }

        if let cooldownNow {
            for (family, existing) in currentDetections where next[family] == nil {
                if existing.confidence != .uncertain
                    && cooldownNow.timeIntervalSince(existing.lastSeenAt) < flickerCooldown {
                    next[family] = existing
                }
            }
        }

        currentDetections = next
    }

    private func buildAnonymizedHits() -> [GlassesSessionHitRecord] {
        let known128 = catalog.known128BitServiceUUIDs
        var grouped: [HitDedupeKey: GlassesSessionHitRecord] = [:]
        let orderedBuffers = buffers.values.sorted { lhs, rhs in
            if lhs.firstSeenAt != rhs.firstSeenAt {
                return lhs.firstSeenAt < rhs.firstSeenAt
            }
            return lhs.advertisement.peripheralID.uuidString < rhs.advertisement.peripheralID.uuidString
        }

        for buffer in orderedBuffers {
            guard !buffer.isExcluded, let match = buffer.lastMatch else { continue }
            let cidHex = buffer.advertisement.companyID.map(BLEHex.formatCompanyID)
            let redactedPayload = GlassesPayloadRedactor.redact(buffer.advertisement.manufacturerPayload)
            let services = GlassesUUIDFilter.filter(buffer.advertisement.serviceUUIDs, known128Bit: known128).sorted()
            let maskedName = GlassesNameMasker.mask(buffer.advertisement.localName)
            let roundedRSSI = buffer.proximity.maxObservedRSSI.map(Self.roundToNearest5DB)

            let key = HitDedupeKey(
                vendorFamily: match.vendorFamily,
                matchedRuleIDs: match.matchedRuleIDs,
                companyID: cidHex,
                prefixHex: redactedPayload?.prefixHex,
                totalPayloadLength: redactedPayload?.totalLength,
                serviceUUIDs: services,
                maskedName: maskedName
            )

            let record = GlassesSessionHitRecord(
                vendorFamily: match.vendorFamily,
                confidence: match.confidence,
                matchedRuleIDs: match.matchedRuleIDs,
                falsePositiveNoteKey: match.falsePositiveNoteKey,
                companyID: cidHex,
                payload: redactedPayload,
                serviceUUIDs: services,
                maskedName: maskedName,
                maxRSSIRoundedDB: roundedRSSI,
                proximityBand: buffer.proximity.currentBand,
                txPowerLevel: buffer.advertisement.txPowerLevel,
                isConnectable: buffer.advertisement.isConnectable
            )

            if let existing = grouped[key] {
                let bestRSSI: Int? = switch (existing.maxRSSIRoundedDB, record.maxRSSIRoundedDB) {
                case (let a?, let b?): max(a, b)
                case (let a?, nil): a
                case (nil, let b?): b
                case (nil, nil): nil
                }
                let bestBand: ProximityBand? = switch (existing.proximityBand, record.proximityBand) {
                case (let a?, let b?): max(a, b)
                case (let a?, nil): a
                case (nil, let b?): b
                case (nil, nil): nil
                }
                grouped[key] = GlassesSessionHitRecord(
                    vendorFamily: existing.vendorFamily,
                    confidence: max(existing.confidence, record.confidence),
                    matchedRuleIDs: existing.matchedRuleIDs,
                    falsePositiveNoteKey: existing.falsePositiveNoteKey ?? record.falsePositiveNoteKey,
                    companyID: existing.companyID,
                    payload: existing.payload,
                    serviceUUIDs: existing.serviceUUIDs,
                    maskedName: existing.maskedName,
                    maxRSSIRoundedDB: bestRSSI,
                    proximityBand: bestBand,
                    txPowerLevel: existing.txPowerLevel ?? record.txPowerLevel,
                    isConnectable: existing.isConnectable ?? record.isConnectable
                )
            } else {
                grouped[key] = record
            }
        }

        return grouped.values.sorted { lhs, rhs in
            if lhs.confidence != rhs.confidence {
                return lhs.confidence > rhs.confidence
            }
            return (lhs.companyID ?? "") < (rhs.companyID ?? "")
        }
    }

    private func buildUnmatchedSignatures() -> [GlassesUnmatchedSignature] {
        var combined = retiredUnmatchedBands
        for item in unmatchedPeripherals.values {
            mergeUnmatchedBand(key: item.key, band: item.band, into: &combined)
        }
        return combined
            .map { key, band in
                GlassesUnmatchedSignature(companyID: key.companyID, serviceUUIDs: key.serviceUUIDs, proximityBand: band)
            }
            // Die nächsten Kombinationen zuerst: Eine übersehene Brille war eher nah als fern.
            .sorted { lhs, rhs in
                let lhsBand = lhs.proximityBand ?? .far
                let rhsBand = rhs.proximityBand ?? .far
                if lhsBand != rhsBand {
                    return lhsBand > rhsBand
                }
                return (lhs.companyID ?? "", lhs.serviceUUIDs.joined(separator: ","))
                    < (rhs.companyID ?? "", rhs.serviceUUIDs.joined(separator: ","))
            }
            .prefix(Self.maxReportedUnmatchedSignatures)
            .map { $0 }
    }

    private static func roundToNearest5DB(_ rssi: Int) -> Int {
        Int((Double(rssi) / 5.0).rounded()) * 5
    }

    private func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
