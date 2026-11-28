import Foundation
import LBDomain

/// Persistierte Unterwegs-Sitzung, damit die App nach einem Hintergrundstart sofort wieder beitritt.
/// Enthält keinen Ort.
public struct WarningSessionRecord: Hashable, Sendable, Codable {
    public var startedAt: Date
    public var travelMode: TravelMode
    public var duration: TimeInterval

    public var endsAt: Date { startedAt.addingTimeInterval(duration) }

    public init(
        startedAt: Date,
        travelMode: TravelMode,
        duration: TimeInterval = WarningController.maximumSessionDuration
    ) {
        self.startedAt = startedAt
        self.travelMode = travelMode
        self.duration = min(max(1, duration), WarningController.maximumSessionDuration)
    }

    private enum CodingKeys: String, CodingKey {
        case startedAt, travelMode, duration
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        travelMode = try c.decode(TravelMode.self, forKey: .travelMode)
        let decoded = (try? c.decodeIfPresent(TimeInterval.self, forKey: .duration))
            ?? WarningController.maximumSessionDuration
        duration = min(max(1, decoded), WarningController.maximumSessionDuration)
    }
}

/// Sitzungsflag in `UserDefaults`. Die Datei steht wie der App-Container unter
/// `completeUntilFirstUserAuthentication` und ist damit auch bei gesperrtem Gerät lesbar.
public final class WarningSessionStore: Sendable {
    private static let key = "lb.warnings.session.v1"
    private static let hintCountKey = "lb.warnings.session.hints.v1"

    // UserDefaults ist laut Apple thread-sicher.
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var record: WarningSessionRecord? {
        get {
            guard let data = defaults.data(forKey: Self.key) else { return nil }
            return try? JSONDecoder().decode(WarningSessionRecord.self, from: data)
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                defaults.removeObject(forKey: Self.key)
                defaults.removeObject(forKey: Self.hintCountKey)
                return
            }
            defaults.set(data, forKey: Self.key)
        }
    }

    /// Zahl der Hinweise der laufenden Sitzung (für die Live Activity nach einem Neustart der App).
    /// Nur eine Zahl, keine Zeiten oder Orte; wird mit dem Sitzungsflag gelöscht.
    public var hintCount: Int {
        get { defaults.integer(forKey: Self.hintCountKey) }
        set {
            if newValue > 0 {
                defaults.set(newValue, forKey: Self.hintCountKey)
            } else {
                defaults.removeObject(forKey: Self.hintCountKey)
            }
        }
    }
}
