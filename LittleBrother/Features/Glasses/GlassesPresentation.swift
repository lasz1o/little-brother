import Foundation
import LBDomain
import UIKit

/// Nutzerverständliche Texte, Einordnungen und Gerätemetadaten für die Kamerabrillen-Suche.
enum GlassesPresentation {
    static func detectionHeadline(for detection: GlassesFamilyDetection) -> String {
        switch (detection.vendorFamily, detection.confidence) {
        case (.brilliantLabs, .definite):
            if detection.matchedRuleIDs.contains("brilliant-frame-name") {
                return String(localized: "Brilliant Labs Frame – wahrscheinlich eine Kamerabrille")
            }
            if detection.matchedRuleIDs.contains("brilliant-halo-name") {
                return String(localized: "Brilliant Labs Halo – wahrscheinlich eine Kamerabrille")
            }
            return String(localized: "Brilliant Labs Frame oder Halo – wahrscheinlich eine Kamerabrille")
        case (.mentra, .definite):
            return String(localized: "Mentra Live – wahrscheinlich eine Kamerabrille")
        case (.rokid, .definite):
            return String(localized: "Rokid Glasses – wahrscheinlich eine Kamerabrille")
        case (.meta, .possible):
            return String(localized: "Meta / EssilorLuxottica – möglicherweise eine Kamerabrille")
        case (.meta, .uncertain):
            return String(localized: "Meta-Umfeld – unsicherer Hinweis")
        case (.snap, _):
            return String(localized: "Snap-Umfeld – unsicherer Hinweis")
        case (.brilliantLabs, _):
            return String(localized: "Brilliant Labs – mögliche Kamerabrille")
        case (.mentra, _):
            return String(localized: "Mentra-Umfeld – mögliche Kamerabrille")
        case (.rokid, _):
            return String(localized: "Rokid-Umfeld – mögliche Kamerabrille")
        case (.meta, .definite):
            return String(localized: "Meta / EssilorLuxottica – wahrscheinlich eine Kamerabrille")
        }
    }

    static func confidenceBadge(for confidence: GlassesConfidence) -> String {
        switch confidence {
        case .definite: String(localized: "Eindeutige Signatur")
        case .possible: String(localized: "Mögliche Signatur")
        case .uncertain: String(localized: "Unsichere Signatur")
        }
    }

    static func proximityLabel(for band: ProximityBand?) -> String {
        switch band {
        case .near: String(localized: "Sehr nah")
        case .medium: String(localized: "In der Nähe")
        case .far, nil: String(localized: "In Funkreichweite")
        }
    }

    static func falsePositiveNote(for key: GlassesFalsePositiveNoteKey?) -> String? {
        guard let key else { return nil }
        switch key {
        case .metaCompanyID, .metaServiceFD5F, .metaNamePrefix:
            return String(localized: "Kennung aus dem Meta-Umfeld: Auch andere Meta-Geräte ohne Kamera können ähnlich funken.")
        case .luxotticaCompanyID:
            return String(localized: "Konzernkennung von EssilorLuxottica – kann auch Audiobrillen ohne Kamera betreffen.")
        case .metaQuest058E, .metaQuestFEB8, .metaServiceFEB7:
            return String(localized: "Hinweis unsicher – auch VR-Headsets oder Zubehör können diese Kennung senden.")
        case .snapUnverified:
            return String(localized: "Snap-Konzernkennung; nicht eindeutig für Spectacles belegt.")
        case .rokidUnverified:
            return String(localized: "Aus Dokumentationen abgeleitete Kennung – Fehlalarme sind möglich.")
        }
    }

    static func summaryHeadline(for summary: GlassesScanSummary) -> String {
        if summary.detections.count > 1 {
            let hasDefinite = summary.detections.contains { $0.confidence == .definite }
            return hasDefinite
                ? String(localized: "\(summary.detections.count) Kamerabrillen-Signaturen empfangen.")
                : String(localized: "\(summary.detections.count) mögliche Kamerabrillen-Signaturen empfangen.")
        }
        if let primary = summary.detections.first {
            switch primary.vendorFamily {
            case .meta:
                return primary.confidence == .uncertain
                    ? String(localized: "Unsicheren Hinweis aus dem Meta-Umfeld empfangen.")
                    : String(localized: "Mögliche Kamerabrille aus dem Meta-Umfeld empfangen.")
            case .brilliantLabs:
                return String(localized: "Signatur einer Brilliant-Labs-Kamerabrille empfangen.")
            case .mentra:
                return String(localized: "Signatur einer Mentra Live empfangen.")
            case .rokid:
                return String(localized: "Signatur aus dem Rokid-Umfeld empfangen.")
            case .snap:
                return String(localized: "Unsicheren Hinweis aus dem Snap-Umfeld empfangen.")
            }
        }
        return String(localized: "Keine bekannte Signatur empfangen.")
    }

    static func endReasonText(for reason: GlassesScanEndReason) -> String {
        switch reason {
        case .userStopped: String(localized: "Manuell beendet")
        case .maxDurationReached: String(localized: "Nach 30 Minuten automatisch beendet")
        case .appBackgrounded: String(localized: "Beim Verlassen der App beendet")
        case .bluetoothUnavailable: String(localized: "Bluetooth war während der Suche nicht mehr verfügbar")
        }
    }

    static func relativeTime(from date: Date, to now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 5 {
            return String(localized: "gerade eben")
        }
        if elapsed < 60 {
            return String(localized: "vor \(elapsed) s")
        }
        let minutes = elapsed / 60
        return String(localized: "vor \(minutes) min")
    }

    static func countdownString(until deadline: Date, from now: Date) -> String {
        let remaining = max(0, Int(ceil(deadline.timeIntervalSince(now))))
        let minutes = remaining / 60
        let seconds = remaining % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let rounded = max(0, Int(seconds.rounded()))
        if rounded < 60 {
            return String(localized: "\(rounded) s")
        }
        let minutes = rounded / 60
        let restSeconds = rounded % 60
        if restSeconds == 0 {
            return String(localized: "\(minutes) min")
        }
        return String(localized: "\(minutes) min \(restSeconds) s")
    }

    static func label(for answer: GlassesSeenAnswer) -> String {
        switch answer {
        case .yes: String(localized: "Ja")
        case .no: String(localized: "Nein")
        case .unsure: String(localized: "Unsicher")
        }
    }

    static func label(for model: KnownGlassesModel) -> String {
        switch model {
        case .rayBanMeta: "Ray-Ban Meta"
        case .oakleyMeta: "Oakley Meta"
        case .brilliantLabs: "Brilliant Labs Frame / Halo"
        case .mentraLive: "Mentra Live"
        case .rokid: "Rokid Glasses"
        case .snapSpectacles: "Snap Spectacles"
        case .otherUnknown: String(localized: "Andere / unbekannt")
        }
    }
}

enum GlassesDeviceMetadata {
    static var hardwareIdentifier: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let bytes = mirror.children.compactMap { child -> UInt8? in
            guard let value = child.value as? Int8, value != 0 else { return nil }
            return UInt8(bitPattern: value)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static var iosMajorMinor: String {
        GlassesReport.majorMinorVersion(UIDevice.current.systemVersion)
    }

    static var shortAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
    }
}
