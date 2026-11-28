import Foundation
import LBLiveActivity

// Systemgrenze ActivityKit. Die Implementierung liegt im App-Target; Tests nutzen eine
// Attrappe. Nur lokale Updates, keine Push-Token.

/// Eine laufende Live Activity der Unterwegs-Sitzung.
public struct WarningActivityRecord: Hashable, Sendable {
    public var id: String
    /// Start der Sitzung, zu der die Activity gehört (`WarningActivityAttributes.sessionStartedAt`).
    public var sessionStartedAt: Date

    public init(id: String, sessionStartedAt: Date) {
        self.id = id
        self.sessionStartedAt = sessionStartedAt
    }
}

@MainActor
public protocol WarningLiveActivityManaging: AnyObject {
    /// `ActivityAuthorizationInfo().areActivitiesEnabled`: In den Einstellungen erlaubt?
    var areActivitiesEnabled: Bool { get }
    /// Jede Änderung der Erlaubnis.
    func enablementChanges() -> AsyncStream<Bool>
    /// Laufende (auch veraltete), noch nicht beendete Activities dieser App.
    func runningActivities() -> [WarningActivityRecord]
    /// Fordert eine Activity an und liefert ihre ID. Wirft u. a. im Hintergrund oder wenn das
    /// System ablehnt.
    func request(
        attributes: WarningActivityAttributes,
        state: WarningActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String
    func update(id: String, state: WarningActivityAttributes.ContentState, staleDate: Date?) async
    /// Beendet die Activity und entfernt sie sofort vom Sperrbildschirm.
    func end(id: String) async
}
