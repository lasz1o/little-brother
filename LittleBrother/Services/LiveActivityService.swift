import ActivityKit
import Foundation
import LBAppCore
import LBLiveActivity
import os

/// ActivityKit-Adapter für die Live Activity der Unterwegs-Sitzung. Nur lokale Updates,
/// kein Push-Token; beendete Activities verschwinden sofort vom Sperrbildschirm.
@MainActor
final class ActivityKitLiveActivityService: WarningLiveActivityManaging {
    private nonisolated static let logger = Logger(subsystem: "app.littlebrother", category: "liveactivity")

    private let authorization = ActivityAuthorizationInfo()

    var areActivitiesEnabled: Bool { authorization.areActivitiesEnabled }

    func enablementChanges() -> AsyncStream<Bool> {
        let updates = authorization.activityEnablementUpdates
        return AsyncStream { continuation in
            let task = Task {
                for await isEnabled in updates { continuation.yield(isEnabled) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func runningActivities() -> [WarningActivityRecord] {
        Activity<WarningActivityAttributes>.activities
            .filter { $0.activityState != .ended && $0.activityState != .dismissed }
            .map { WarningActivityRecord(id: $0.id, sessionStartedAt: $0.attributes.sessionStartedAt) }
    }

    func request(
        attributes: WarningActivityAttributes,
        state: WarningActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        let activity = try Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: staleDate),
            pushType: nil
        )
        return activity.id
    }

    func update(id: String, state: WarningActivityAttributes.ContentState, staleDate: Date?) async {
        await Self.update(id: id, content: ActivityContent(state: state, staleDate: staleDate))
    }

    func end(id: String) async {
        await Self.end(id: id)
    }

    // ActivityKit-Aufrufe außerhalb des Main Actors: Die `Activity` bleibt lokal und wird nicht
    // zwischen Isolationsbereichen weitergereicht.
    private nonisolated static func update(id: String, content: ActivityContent<WarningActivityAttributes.ContentState>) async {
        await activity(id)?.update(content)
    }

    private nonisolated static func end(id: String) async {
        await activity(id)?.end(nil, dismissalPolicy: .immediate)
    }

    private nonisolated static func activity(_ id: String) -> Activity<WarningActivityAttributes>? {
        Activity<WarningActivityAttributes>.activities.first { $0.id == id }
    }

    /// Aus `applicationWillTerminate`: Ohne laufenden Prozess gibt es keine Hinweise, also darf die
    /// Activity nicht „aktiv“ stehen bleiben. Wartet höchstens `timeout` (iOS gibt dort nur kurz Zeit).
    /// Die aktive Sitzung beendet `AppDelegate` zuvor ebenfalls (`endSessionBeforeTermination`).
    nonisolated static func endAllBeforeTermination(timeout: TimeInterval = 2) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for activity in Activity<WarningActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            logger.notice("Live Activity beim Beenden nicht rechtzeitig entfernt")
        }
    }
}
