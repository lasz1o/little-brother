import Foundation

public enum GlassesSeenAnswer: String, Codable, CaseIterable, Sendable {
    case yes
    case no
    case unsure
}

public enum KnownGlassesModel: String, Codable, CaseIterable, Sendable {
    case rayBanMeta
    case oakleyMeta
    case brilliantLabs
    case mentraLive
    case rokid
    case snapSpectacles
    case otherUnknown
}

/// Anonymisierter technischer Scan-Bericht, den der Nutzer selbst teilt oder verschickt.
/// Enthält weder Ort noch Uhrzeit, keine Peripheral-Kennung und keine Klartext-Namen.
public struct GlassesReport: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let appVersion: String
    public let catalogVersion: String
    public let deviceModel: String
    public let iosVersion: String
    public let calendarWeek: String
    public let scanMode: String
    public let durationMinutes: Int
    public let packetCountRounded: Int
    public let distinctDeviceCount: Int
    public let includeUncertain: Bool
    public let seen: GlassesSeenAnswer
    public let reportedModel: KnownGlassesModel?
    public let hits: [GlassesSessionHitRecord]
    public let unmatchedSignatures: [GlassesUnmatchedSignature]

    public init(
        formatVersion: Int = GlassesReport.currentFormatVersion,
        appVersion: String,
        catalogVersion: String,
        deviceModel: String,
        iosVersion: String,
        calendarWeek: String,
        scanMode: String = "foreground",
        durationMinutes: Int,
        packetCountRounded: Int,
        distinctDeviceCount: Int,
        includeUncertain: Bool,
        seen: GlassesSeenAnswer,
        reportedModel: KnownGlassesModel?,
        hits: [GlassesSessionHitRecord],
        unmatchedSignatures: [GlassesUnmatchedSignature]
    ) {
        self.formatVersion = formatVersion
        self.appVersion = appVersion
        self.catalogVersion = catalogVersion
        self.deviceModel = deviceModel
        self.iosVersion = iosVersion
        self.calendarWeek = calendarWeek
        self.scanMode = scanMode
        self.durationMinutes = durationMinutes
        self.packetCountRounded = packetCountRounded
        self.distinctDeviceCount = distinctDeviceCount
        self.includeUncertain = includeUncertain
        self.seen = seen
        self.reportedModel = seen == .yes ? reportedModel : nil
        self.hits = hits
        self.unmatchedSignatures = (hits.isEmpty && seen == .yes) ? Array(unmatchedSignatures.prefix(GlassesScanSession.maxReportedUnmatchedSignatures)) : []
    }

    public static func make(
        from summary: GlassesScanSummary,
        seen: GlassesSeenAnswer,
        reportedModel: KnownGlassesModel?,
        appVersion: String,
        catalogVersion: String,
        deviceModel: String,
        iosVersion: String,
        referenceDate: Date? = nil
    ) -> GlassesReport {
        let weekDate = referenceDate ?? summary.endedAt
        return GlassesReport(
            appVersion: sanitizeAppShortVersion(appVersion),
            catalogVersion: catalogVersion,
            deviceModel: deviceModel,
            iosVersion: majorMinorVersion(iosVersion),
            calendarWeek: isoCalendarWeek(for: weekDate),
            scanMode: "foreground",
            durationMinutes: Int((summary.durationSeconds / 60.0).rounded()),
            packetCountRounded: roundPacketsToTens(summary.totalPacketCount),
            distinctDeviceCount: roundDevicesToFives(summary.distinctDeviceCount),
            includeUncertain: summary.includeUncertain,
            seen: seen,
            reportedModel: seen == .yes ? reportedModel : nil,
            hits: summary.anonymizedHits,
            unmatchedSignatures: (summary.anonymizedHits.isEmpty && seen == .yes)
                ? Array(summary.unmatchedSignatures.prefix(GlassesScanSession.maxReportedUnmatchedSignatures))
                : []
        )
    }

    public static func majorMinorVersion(_ version: String) -> String {
        let components = version
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".")
            .map(String.init)
        guard let major = components.first, !major.isEmpty else { return "0.0" }
        let minor = components.count > 1 ? components[1] : "0"
        return "\(major).\(minor)"
    }

    public static func isoCalendarWeek(for date: Date) -> String {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let year = calendar.component(.yearForWeekOfYear, from: date)
        let week = calendar.component(.weekOfYear, from: date)
        return String(format: "%04d-W%02d", year, week)
    }

    private static func sanitizeAppShortVersion(_ version: String) -> String {
        version.split(separator: " ").first.map(String.init) ?? version
    }

    /// Zahl der empfangenen Geräte nur grob (auf 5 gerundet, mindestens 5), nie exakt.
    private static func roundDevicesToFives(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return max(5, Int((Double(count) / 5.0).rounded()) * 5)
    }

    private static func roundPacketsToTens(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return max(10, Int((Double(count) / 10.0).rounded()) * 10)
    }
}

public enum GlassesReportLanguage: Sendable {
    case german
    case english
}

public enum GlassesReportFormatter: Sendable {
    public static let defaultRepository = "lasz1o/little-brother"
    public static let defaultSupportEmail = "support@little-brother.de"
    public static let maxGitHubURLLength = 7_000

    public static func json(for report: GlassesReport, pretty: Bool = true) -> String {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys]
        if pretty {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        guard let data = try? encoder.encode(report),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    public static func markdown(
        for report: GlassesReport,
        language: GlassesReportLanguage = .german,
        prettyJSON: Bool = true,
        truncationNote: String? = nil
    ) -> String {
        var lines: [String] = switch language {
        case .german:
            [
                "### Technischer Bericht zur Kamerabrillen-Erkennung",
                "",
                "- **Brille gesehen:** \(seenLabel(report.seen, language: language))",
            ]
        case .english:
            [
                "### Technical Camera-Glasses Detection Report",
                "",
                "- **Glasses seen:** \(seenLabel(report.seen, language: language))",
            ]
        }
        if let model = report.reportedModel {
            switch language {
            case .german:
                lines.append("- **Genanntes Modell:** \(modelLabel(model, language: language))")
            case .english:
                lines.append("- **Reported model:** \(modelLabel(model, language: language))")
            }
        }
        switch language {
        case .german:
            lines.append(contentsOf: [
                "- **Kalenderwoche:** \(report.calendarWeek)",
                "- **App / Katalog:** \(report.appVersion) / \(report.catalogVersion)",
                "- **Gerät / iOS:** \(report.deviceModel) / \(report.iosVersion)",
                "- **Suche:** Vordergrund, ca. \(report.durationMinutes) min, ~\(report.packetCountRounded) Pakete, ~\(report.distinctDeviceCount) Geräte, unsichere Regeln \(report.includeUncertain ? "an" : "aus")",
                "- **Treffer:** \(report.hits.count)",
            ])
            if !report.unmatchedSignatures.isEmpty {
                lines.append("- **Unzugeordnete Signaturen (ohne Treffer, Brille gesehen):** \(report.unmatchedSignatures.count)")
            }
        case .english:
            lines.append(contentsOf: [
                "- **Calendar week:** \(report.calendarWeek)",
                "- **App / Catalog:** \(report.appVersion) / \(report.catalogVersion)",
                "- **Device / iOS:** \(report.deviceModel) / \(report.iosVersion)",
                "- **Scan:** Foreground, approx. \(report.durationMinutes) min, ~\(report.packetCountRounded) packets, ~\(report.distinctDeviceCount) devices, uncertain rules \(report.includeUncertain ? "on" : "off")",
                "- **Matches:** \(report.hits.count)",
            ])
            if !report.unmatchedSignatures.isEmpty {
                lines.append("- **Unmatched signatures (no match, glasses seen):** \(report.unmatchedSignatures.count)")
            }
        }
        if let truncationNote {
            lines.append("")
            lines.append("> \(truncationNote)")
        }
        lines.append("")
        lines.append("```json")
        lines.append(json(for: report, pretty: prettyJSON))
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    public static func githubIssueURL(
        for report: GlassesReport,
        language: GlassesReportLanguage = .german,
        repository: String = defaultRepository
    ) -> URL? {
        let title = issueTitle(for: report, language: language)
        let truncationNote = truncationNotice(for: language)
        let fullBody = markdown(for: report, language: language, prettyJSON: true)
        if let url = buildGitHubURL(repository: repository, title: title, body: fullBody),
           url.absoluteString.count <= maxGitHubURLLength {
            return url
        }

        // 1. Kompaktes JSON ohne Einrückung spart bereits viele Prozent-kodierte Leerzeichen.
        let compactBody = markdown(for: report, language: language, prettyJSON: false)
        if let url = buildGitHubURL(repository: repository, title: title, body: compactBody),
           url.absoluteString.count <= maxGitHubURLLength {
            return url
        }

        // 2. Liste der unzugeordneten Signaturen schrittweise kürzen.
        var count = report.unmatchedSignatures.count
        while count > 0 {
            count /= 2
            let trimmedReport = GlassesReport(
                formatVersion: report.formatVersion,
                appVersion: report.appVersion,
                catalogVersion: report.catalogVersion,
                deviceModel: report.deviceModel,
                iosVersion: report.iosVersion,
                calendarWeek: report.calendarWeek,
                scanMode: report.scanMode,
                durationMinutes: report.durationMinutes,
                packetCountRounded: report.packetCountRounded,
                distinctDeviceCount: report.distinctDeviceCount,
                includeUncertain: report.includeUncertain,
                seen: report.seen,
                reportedModel: report.reportedModel,
                hits: report.hits,
                unmatchedSignatures: Array(report.unmatchedSignatures.prefix(count))
            )
            let body = markdown(for: trimmedReport, language: language, prettyJSON: false, truncationNote: truncationNote)
            if let url = buildGitHubURL(repository: repository, title: title, body: body),
               url.absoluteString.count <= maxGitHubURLLength {
                return url
            }
        }

        // 3. Notfall-Kürzung des Bodys (etwa bei ungewöhnlich vielen Treffer-Einträgen).
        var reducedHits = report.hits
        while !reducedHits.isEmpty {
            reducedHits.removeLast()
            let trimmedReport = GlassesReport(
                formatVersion: report.formatVersion,
                appVersion: report.appVersion,
                catalogVersion: report.catalogVersion,
                deviceModel: report.deviceModel,
                iosVersion: report.iosVersion,
                calendarWeek: report.calendarWeek,
                scanMode: report.scanMode,
                durationMinutes: report.durationMinutes,
                packetCountRounded: report.packetCountRounded,
                distinctDeviceCount: report.distinctDeviceCount,
                includeUncertain: report.includeUncertain,
                seen: report.seen,
                reportedModel: report.reportedModel,
                hits: reducedHits,
                unmatchedSignatures: []
            )
            let body = markdown(for: trimmedReport, language: language, prettyJSON: false, truncationNote: truncationNote)
            if let url = buildGitHubURL(repository: repository, title: title, body: body),
               url.absoluteString.count <= maxGitHubURLLength {
                return url
            }
        }

        return buildGitHubURL(repository: repository, title: title, body: truncationNote)
    }

    public static func mailtoURL(
        for report: GlassesReport,
        language: GlassesReportLanguage = .german,
        recipient: String = defaultSupportEmail
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: issueTitle(for: report, language: language)),
            URLQueryItem(name: "body", value: markdown(for: report, language: language, prettyJSON: true)),
        ]
        return components.url
    }

    private static func truncationNotice(for language: GlassesReportLanguage) -> String {
        switch language {
        case .german:
            "(gekürzt – vollständiger Bericht über ‚Kopieren‘ einfügbar)"
        case .english:
            "(truncated – use Copy to paste the full report)"
        }
    }

    private static func issueTitle(for report: GlassesReport, language: GlassesReportLanguage) -> String {
        switch language {
        case .german:
            let hitWord = report.hits.isEmpty ? "ohne Treffer" : "\(report.hits.count) Treffer"
            return "Brillen-Bericht (\(report.calendarWeek)): \(seenLabel(report.seen, language: language)), \(hitWord)"
        case .english:
            let hitWord = report.hits.isEmpty ? "no matches" : "\(report.hits.count) matches"
            return "Glasses Report (\(report.calendarWeek)): \(seenLabel(report.seen, language: language)), \(hitWord)"
        }
    }

    private static func buildGitHubURL(repository: String, title: String, body: String) -> URL? {
        var components = URLComponents(string: "https://github.com/\(repository)/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "template", value: "brillen-bericht.md"),
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "body", value: body),
        ]
        return components?.url
    }

    private static func seenLabel(_ answer: GlassesSeenAnswer, language: GlassesReportLanguage) -> String {
        switch (answer, language) {
        case (.yes, .german): "ja"
        case (.no, .german): "nein"
        case (.unsure, .german): "unsicher"
        case (.yes, .english): "yes"
        case (.no, .english): "no"
        case (.unsure, .english): "unsure"
        }
    }

    private static func modelLabel(_ model: KnownGlassesModel, language: GlassesReportLanguage) -> String {
        switch model {
        case .rayBanMeta: "Ray-Ban Meta"
        case .oakleyMeta: "Oakley Meta"
        case .brilliantLabs: "Brilliant Labs Frame / Halo"
        case .mentraLive: "Mentra Live"
        case .rokid: "Rokid Glasses"
        case .snapSpectacles: "Snap Spectacles"
        case .otherUnknown:
            language == .german ? "Andere / unbekannt" : "Other / unknown"
        }
    }
}
