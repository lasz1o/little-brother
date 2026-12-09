import Foundation

public struct GlassesMatch: Hashable, Sendable {
    public let vendorFamily: GlassesVendorFamily
    public let confidence: GlassesConfidence
    public let primaryRule: GlassesSignatureRule
    public let matchedRuleIDs: [String]
    public let falsePositiveNoteKey: GlassesFalsePositiveNoteKey?

    public init(
        vendorFamily: GlassesVendorFamily,
        confidence: GlassesConfidence,
        primaryRule: GlassesSignatureRule,
        matchedRuleIDs: [String],
        falsePositiveNoteKey: GlassesFalsePositiveNoteKey?
    ) {
        self.vendorFamily = vendorFamily
        self.confidence = confidence
        self.primaryRule = primaryRule
        self.matchedRuleIDs = matchedRuleIDs
        self.falsePositiveNoteKey = falsePositiveNoteKey
    }
}

public enum GlassesMatchResult: Hashable, Sendable {
    case matched(GlassesMatch)
    case excluded(reason: String)
    case noMatch
}

/// Reine Zuordnung zwischen BLE-Advertising-Paketen und dem Signaturkatalog.
/// Ausschlüsse greifen stets vor Treffern.
public struct GlassesMatcher: Sendable {
    public let catalog: GlassesSignatureCatalog
    private let excludedCompanyIDs: Set<UInt16>
    private let compiledRegexes: [String: NSRegularExpression]

    public init(catalog: GlassesSignatureCatalog) {
        self.catalog = catalog
        self.excludedCompanyIDs = catalog.exclusions.parsedCompanyIDs
        var regexes: [String: NSRegularExpression] = [:]
        for rule in catalog.rules {
            if let pattern = rule.nameRegex, let regex = try? NSRegularExpression(pattern: pattern) {
                regexes[rule.id] = regex
            }
        }
        self.compiledRegexes = regexes
    }

    public func evaluate(_ advertisement: BLEAdvertisement, includeUncertain: Bool) -> GlassesMatchResult {
        if let localName = advertisement.localName {
            let trimmed = localName.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in catalog.exclusions.namePrefixes {
                if trimmed.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil {
                    return .excluded(reason: "namePrefix:\(prefix)")
                }
            }
        }

        // Hersteller ohne belegte Kamerabrillen-Signatur lösen nie einen Treffer aus. Sie gelten aber
        // als „kein Treffer“ und nicht als Ausschluss, damit ihre Kennung in der Liste der
        // unzugeordneten Signaturen eines Berichts bleibt („Brille gesehen, aber nicht erkannt“).
        if let cid = advertisement.companyID, excludedCompanyIDs.contains(cid) {
            return .noMatch
        }

        let matchingRules = catalog.rules.enumerated().compactMap { index, rule -> (index: Int, rule: GlassesSignatureRule)? in
            if rule.confidence == .uncertain && !includeUncertain {
                return nil
            }
            guard matches(rule: rule, advertisement: advertisement) else {
                return nil
            }
            return (index, rule)
        }

        guard !matchingRules.isEmpty else {
            return .noMatch
        }

        let sorted = matchingRules.sorted { lhs, rhs in
            if lhs.rule.confidence != rhs.rule.confidence {
                return lhs.rule.confidence > rhs.rule.confidence
            }
            return lhs.index < rhs.index
        }

        guard let primary = sorted.first?.rule else {
            return .noMatch
        }

        return .matched(
            GlassesMatch(
                vendorFamily: primary.vendorFamily,
                confidence: primary.confidence,
                primaryRule: primary,
                matchedRuleIDs: sorted.map(\.rule.id),
                falsePositiveNoteKey: sorted.compactMap(\.rule.falsePositiveNoteKey).first
            )
        )
    }

    private func matches(rule: GlassesSignatureRule, advertisement: BLEAdvertisement) -> Bool {
        if let expectedCompanyID = rule.parsedCompanyID {
            guard advertisement.companyID == expectedCompanyID else { return false }
            if let constraint = rule.payloadConstraint {
                guard let payload = advertisement.manufacturerPayload, constraint.matches(payload) else {
                    return false
                }
            }
        }

        let requiredServices = rule.normalizedServiceUUIDs
        if !requiredServices.isEmpty {
            let availableServices = Set(advertisement.serviceUUIDs).union(advertisement.serviceData.keys)
            guard requiredServices.contains(where: { availableServices.contains($0) }) else {
                return false
            }
        }

        if let prefixes = rule.namePrefixes, !prefixes.isEmpty {
            guard let localName = advertisement.localName else { return false }
            let trimmed = localName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard prefixes.contains(where: { prefix in
                trimmed.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
            }) else {
                return false
            }
        }

        if rule.nameRegex != nil {
            guard let localName = advertisement.localName, let regex = compiledRegexes[rule.id] else {
                return false
            }
            let trimmed = localName.trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            guard regex.firstMatch(in: trimmed, range: range) != nil else {
                return false
            }
        }

        return true
    }
}
