import Foundation
import LBAppCore
import LBDomain
import UserNotifications
import os

/// Lokale Hinweise über `UNUserNotificationCenter`: Unterbrechungsstufe `active`,
/// keine Critical Alerts, kein Umgehen eines Fokus. Ohne „Details auf dem Sperrbildschirm“ enthält
/// ein Hinweis nur die gerundete Entfernung, nie Ort oder Adresse.
nonisolated final class UserNotificationService: NSObject, WarningNotifying, UNUserNotificationCenterDelegate, Sendable {
    static let threadIdentifier = "lb.hints"
    static let urlKey = "url"
    private static let logger = Logger(subsystem: "app.littlebrother", category: "notifications")

    // MARK: WarningNotifying

    func authorization() async -> NotificationAuthorization {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return switch settings.authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorized, .provisional, .ephemeral: .authorized
        case .denied: .denied
        @unknown default: .denied
        }
    }

    func requestAuthorization() async -> NotificationAuthorization {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            Self.logger.error("Mitteilungsberechtigung konnte nicht angefragt werden")
        }
        return await authorization()
    }

    func deliver(alert: WarningAlert, settings: WarningSettings) async throws {
        guard let nearest = alert.nearest else { return }
        let content = UNMutableNotificationContent()
        content.title = WarningNotificationText.title(for: alert)
        if settings.showsDetailsOnLockScreen {
            content.body = WarningNotificationText.details(for: alert)
        }
        content.userInfo = [Self.urlKey: "littlebrother://camera/\(nearest.camera.id)"]
        try await add(content, settings: settings)
    }

    func deliverAreaHint(cameraCount: Int, settings: WarningSettings) async throws {
        let content = UNMutableNotificationContent()
        content.title = WarningNotificationText.areaTitle(cameraCount: cameraCount)
        content.body = WarningNotificationText.areaBody(cameraCount: cameraCount)
        try await add(content, settings: settings)
    }

    func deliverTestHint(settings: WarningSettings) async throws {
        let content = UNMutableNotificationContent()
        content.title = WarningNotificationText.distanceTitle(meters: 80)
        content.body = String(localized: "Testhinweis: So erscheinen Hinweise von LittleBrother.")
        try await add(content, settings: settings)
    }

    func removeAll() async {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    private func add(_ content: UNMutableNotificationContent, settings: WarningSettings) async throws {
        content.sound = settings.playsSound ? .default : nil
        content.interruptionLevel = .active
        content.threadIdentifier = Self.threadIdentifier
        // Kennung ohne Kamera-ID, damit sie in Systemprotokollen nichts verrät.
        let request = UNNotificationRequest(identifier: "lb.hint.\(UUID().uuidString)", content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }

    // MARK: UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let raw = response.notification.request.content.userInfo[Self.urlKey] as? String,
              let url = URL(string: raw)
        else { return }
        await MainActor.run {
            AppDependencies.shared.deepLinks.handle(url)
        }
    }
}
