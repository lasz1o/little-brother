import Foundation
import LBDomain

/// Klartext-Diagnosebericht der Hinweise: Berechtigungen, Systemzustand,
/// Sitzung, Regionen, letzte Auswertung und Packstand. Enthält bewusst keine Koordinaten, Orte
/// oder Kamera-IDs. Liegt im Paket, damit er per Unit-Test geprüft wird;
/// Übersetzungen stehen im App-Katalog (`Bundle.main`, Extraktion „manual“).
public enum WarningDiagnosticsReport {
    public struct Snapshot: Sendable {
        public var createdAt: Date
        public var locationAuthorization: String
        public var isFullAccuracy: Bool
        public var notificationAuthorization: String
        public var isLowPowerModeEnabled: Bool
        public var backgroundRefresh: String
        public var sessionState: String
        public var passiveState: String
        public var monitoredRegionCount: Int
        public var isPassiveTracking: Bool
        public var lastFixAccuracy: Double?
        public var limitations: Set<WarningLimitation>
        public var lastEvaluation: WarningEvaluationRecord?
        public var lastEvaluationOutcome: String?
        public var pack: PackInfo?

        public init(
            createdAt: Date,
            locationAuthorization: String,
            isFullAccuracy: Bool,
            notificationAuthorization: String,
            isLowPowerModeEnabled: Bool,
            backgroundRefresh: String,
            sessionState: String,
            passiveState: String,
            monitoredRegionCount: Int,
            isPassiveTracking: Bool,
            lastFixAccuracy: Double?,
            limitations: Set<WarningLimitation>,
            lastEvaluation: WarningEvaluationRecord?,
            lastEvaluationOutcome: String?,
            pack: PackInfo?
        ) {
            self.createdAt = createdAt
            self.locationAuthorization = locationAuthorization
            self.isFullAccuracy = isFullAccuracy
            self.notificationAuthorization = notificationAuthorization
            self.isLowPowerModeEnabled = isLowPowerModeEnabled
            self.backgroundRefresh = backgroundRefresh
            self.sessionState = sessionState
            self.passiveState = passiveState
            self.monitoredRegionCount = monitoredRegionCount
            self.isPassiveTracking = isPassiveTracking
            self.lastFixAccuracy = lastFixAccuracy
            self.limitations = limitations
            self.lastEvaluation = lastEvaluation
            self.lastEvaluationOutcome = lastEvaluationOutcome
            self.pack = pack
        }
    }

    public static func accuracyText(isFullAccuracy: Bool) -> String {
        isFullAccuracy ? String(localized: "Genau") : String(localized: "Ungefähr")
    }

    public static func lastAccuracyText(_ accuracy: Double?) -> String {
        guard let accuracy else { return "–" }
        return String(localized: "± \(Int(accuracy.rounded())) m")
    }

    public static func onOff(_ value: Bool) -> String {
        value ? String(localized: "An") : String(localized: "Aus")
    }

    public static func format(_ snapshot: Snapshot) -> String {
        let accuracy = accuracyText(isFullAccuracy: snapshot.isFullAccuracy)
        let lastAccuracy = lastAccuracyText(snapshot.lastFixAccuracy)
        var lines = [
            String(localized: "LittleBrother – Hinweis-Diagnose"),
            String(localized: "Erstellt: \(snapshot.createdAt.formatted(.iso8601))"),
            String(localized: "Standort: \(snapshot.locationAuthorization), \(accuracy)"),
            String(localized: "Mitteilungen: \(snapshot.notificationAuthorization)"),
            String(localized: "Stromsparmodus: \(onOff(snapshot.isLowPowerModeEnabled))"),
            String(localized: "Hintergrundaktualisierung: \(snapshot.backgroundRefresh)"),
            String(localized: "Unterwegs-Sitzung: \(snapshot.sessionState)"),
            String(localized: "Passive Überwachung: \(snapshot.passiveState)"),
            String(localized: "Überwachte Regionen: \(snapshot.monitoredRegionCount)"),
            String(localized: "Genaue Verfolgung: \(onOff(snapshot.isPassiveTracking))"),
            String(localized: "Letzte Genauigkeit: \(lastAccuracy)"),
        ]
        if !snapshot.limitations.isEmpty {
            let codes = snapshot.limitations.map(\.rawValue).sorted().joined(separator: ", ")
            lines.append(String(localized: "Einschränkungen: \(codes)"))
        }
        if let evaluation = snapshot.lastEvaluation, let outcome = snapshot.lastEvaluationOutcome {
            let stamp = evaluation.date.formatted(.iso8601)
            lines.append(
                String(localized: "Letzte Auswertung: \(stamp) – \(outcome) (neue Treffer: \(evaluation.hitCount))")
            )
        } else {
            lines.append(String(localized: "Letzte Auswertung: –"))
        }
        if let pack = snapshot.pack {
            let stamp = pack.sourceSnapshotAt.formatted(.iso8601)
            lines.append(String(localized: "Kamerapack: Generation \(pack.generation), Stand \(stamp)"))
        } else {
            lines.append(String(localized: "Kamerapack: keiner aktiv"))
        }
        return lines.joined(separator: "\n")
    }
}
