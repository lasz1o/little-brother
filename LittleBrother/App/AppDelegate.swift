import LBAppCore
import UIKit
import UserNotifications

/// Läuft auch bei Hintergrundstarts ohne UI (z. B. Standortereignis). Hier werden
/// Unterwegs-Sitzung und passive Überwachung sofort wieder aufgenommen.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let dependencies = AppDependencies.shared
        // Muss vor dem Ende dieser Methode gesetzt sein, damit Taps auf Hinweise ankommen.
        UNUserNotificationCenter.current().delegate = dependencies.notificationService
        // Sitzungen synchron neu halten, sonst endet eine laufende Sitzung beim Hintergrundstart.
        dependencies.warnings.resumeAfterLaunch()
        // Knopf „Beenden“ der Live Activity; danach verwaiste Activities aufräumen.
        let liveActivity = dependencies.liveActivity
        WarningActivityCommands.endSession = { startedAt in await liveActivity.endSession(startedAt: startedAt) }
        liveActivity.start()
        return true
    }

    /// Kommt bei laufender Sitzung (App läuft im Hintergrund) auch beim Wegwischen aus dem App-Umschalter.
    /// Beendet die aktive Unterwegs-Sitzung inkl. Sitzungsflag und räumt die Live Activity ab.
    func applicationWillTerminate(_ application: UIApplication) {
        AppDependencies.shared.warnings.endSessionBeforeTermination()
        ActivityKitLiveActivityService.endAllBeforeTermination()
    }
}
