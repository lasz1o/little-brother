import Foundation

/// Fachliche Ausschlüsse für Hinweise, die keine Einstellung aufheben kann.
/// Betroffene Kameras bleiben auf Karte und Liste sichtbar.
public enum WarningPolicy {
    public enum Exclusion: Hashable, Sendable, CaseIterable {
        /// `surveillance:zone=traffic` – wegen § 23 Abs. 1c StVO bewusst ausgeschlossen.
        case trafficZone
        /// Kennzeichenerfassung (ALPR) – wegen § 23 Abs. 1c StVO bewusst ausgeschlossen.
        case licensePlateRecognition
        /// ≤ 100 m an einem Blitzer (`hint_policy` = `suppressed_near_enforcement`, § 23 Abs. 1c StVO).
        case nearSpeedEnforcement
        /// Andere oder dieser App unbekannte Hinweissperre aus dem Pack (`hint_policy` ≠ `allowed`).
        case suppressedByData
        /// Status `unknown`, `stale`, `disputed` oder `removed`.
        case status

        /// Grund, den die Oberfläche nennen darf. Die Blitzer-Nähe wird nie offengelegt: Sonst zeigte die App bei
        /// jeder betroffenen Kamera, dass höchstens 100 m entfernt ein Blitzer steht (Grundsatz
        /// „keine Blitzer“). Detail und Kurzinfo nennen dafür dieselbe neutrale Sperre wie bei `suppressedByData`.
        public var disclosed: Exclusion {
            switch self {
            case .nearSpeedEnforcement: return .suppressedByData
            case .trafficZone, .licensePlateRecognition, .suppressedByData, .status: return self
            }
        }
    }

    /// Status, die überhaupt hinweisfähig sein können.
    public static let eligibleStatuses: Set<CameraStatus> = CameraStatus.defaultWarnable

    /// Grund, warum `camera` nie einen Hinweis auslöst; `nil`, wenn sie grundsätzlich hinweisfähig ist.
    public static func exclusion(for camera: Camera) -> Exclusion? {
        if camera.zone == .traffic { return .trafficZone }
        if camera.alpr == .yes { return .licensePlateRecognition }
        switch camera.hintPolicy {
        case .allowed: break
        case .suppressedNearEnforcement: return .nearSpeedEnforcement
        case .suppressedOther: return .suppressedByData
        }
        if !eligibleStatuses.contains(camera.status) { return .status }
        return nil
    }

    /// Ausschlussgrund für die Anzeige (`Exclusion.disclosed`); sperrt genau dann, wenn `exclusion(for:)` sperrt.
    public static func disclosedExclusion(for camera: Camera) -> Exclusion? {
        exclusion(for: camera)?.disclosed
    }

    public static func allows(_ camera: Camera) -> Bool {
        exclusion(for: camera) == nil
    }
}
