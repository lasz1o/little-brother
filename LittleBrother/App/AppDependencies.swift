import Foundation
import LBAppCore
import LBData
import LBDomain

/// Composition Root. Eine Instanz pro Prozess, auch bei Hintergrundstarts ohne UI.
@MainActor
final class AppDependencies {
    enum Mode {
        /// Echte Daten, Core Location und Notifications.
        case live
        /// Synthetische Kameras und fester Standort; für UI-Tests und Previews. Kein Netz.
        case fixtures
    }

    #if DEBUG
    static let shared = AppDependencies(mode: ProcessInfo.processInfo.arguments.contains("-LBFixtureMode") ? .fixtures : .live)
    #else
    /// Release (TestFlight, App Store): kein Fixture-Modus über Startargumente.
    static let shared = AppDependencies(mode: .live)
    #endif

    let mode: Mode
    let preferences: PreferencesStore
    let packManager: PackManager
    let location: any LocationAccessProviding
    let warnings: WarningController
    /// Live Activity der Unterwegs-Sitzung; im Fixture-Modus ebenfalls mit ActivityKit.
    let liveActivity: WarningLiveActivityController
    let deepLinks = DeepLinkCenter()
    /// Mitteilungen und Delegate für Taps auf Hinweise (wird im AppDelegate gesetzt).
    let notificationService: UserNotificationService

    /// Lesender Zugriff auf Kameradaten der aktiven Generation.
    let cameras: any CameraQuerying

    /// Meldungen als anonyme OSM-Notes: genaue Position, Kompass, Client, Spam-Bremse.
    let reportLocation: any ReportLocationProviding
    let compass: any CompassProviding
    let noteSubmitter: any OSMNoteSubmitting
    let reportQuota: ReportQuotaStore
    let osmAPIHost: String
    let glassesScanner: any GlassesScanning

    init(mode: Mode) {
        self.mode = mode
        var coreLocation: CoreLocationService?
        switch mode {
        case .live:
            preferences = PreferencesStore()
            packManager = PackManager(configuration: AppConfiguration.packConfiguration())
            cameras = packManager.cameras
            let service = CoreLocationService()
            coreLocation = service
            location = service
            reportLocation = service
            compass = CompassService()
            let apiBaseURL = AppConfiguration.osmAPIBaseURL
            noteSubmitter = URLSessionOSMNoteClient(baseURL: apiBaseURL, appVersion: AppConfiguration.appVersion)
            reportQuota = ReportQuotaStore()
            osmAPIHost = apiBaseURL.host() ?? ""
            glassesScanner = CoreBluetoothGlassesScanner()
        case .fixtures:
            let options = FixtureOptions.current
            let defaults = UserDefaults(suiteName: "lb.fixtures") ?? .standard
            if !options.keepsState { defaults.removePersistentDomain(forName: "lb.fixtures") }
            preferences = PreferencesStore(defaults: defaults)
            if options.skipsOnboarding { preferences.hasCompletedOnboarding = true }
            if options.skipsGlassesIntro {
                var prefs = preferences.glassesPreferences
                prefs.hasCompletedIntro = true
                prefs.offerReports = true
                preferences.glassesPreferences = prefs
            }
            packManager = PackManager(configuration: AppConfiguration.packConfiguration())
            cameras = InMemoryCameraStore.preview
            let access = options.locationAccess ?? LocationAccess(authorization: .whenInUse, isFullAccuracy: true)
            // „Ungefährer Standort“ liefert unter iOS Fixes mit Kilometer-Genauigkeit.
            location = FixedLocationProvider(
                access: access,
                fix: options.isLocationUnavailable ? nil : Self.fixtureFix(accuracy: access.isFullAccuracy ? 10 : 1_500),
                grantsOnRequest: true
            )
            // Kein Netz: Fake-Client mit fester Note-ID; Position und Kompass fest.
            let preview = PreviewReportLocation(
                access: access,
                fix: options.isLocationUnavailable ? nil : Self.fixtureFix(accuracy: 8)
            )
            reportLocation = preview
            compass = preview
            noteSubmitter = PreviewNoteSubmitter(failures: options.reportFailures)
            reportQuota = ReportQuotaStore(defaults: defaults)
            for _ in 0..<options.reportsUsedToday { reportQuota.recordSubmission(now: Date()) }
            osmAPIHost = URLSessionOSMNoteClient.productionBaseURL.host() ?? ""
            #if DEBUG
            let glassesScenario = options.glassesScenario.flatMap(FixtureGlassesScenario.init(rawValue:)) ?? .none
            glassesScanner = FixtureGlassesScanner(scenario: glassesScenario)
            #else
            glassesScanner = CoreBluetoothGlassesScanner()
            #endif
        }
        let notifications = UserNotificationService()
        notificationService = notifications
        warnings = Self.makeWarnings(
            preferences: preferences,
            cameras: cameras,
            packManager: packManager,
            coreLocation: coreLocation,
            notifications: notifications
        )
        liveActivity = WarningLiveActivityController(warnings: warnings, manager: ActivityKitLiveActivityService())
    }

    /// Hinweise: live mit Core Location, CLMonitor und UserNotifications; im Fixture-Modus
    /// mit fester Position und gezählten statt zugestellten Hinweisen.
    private static func makeWarnings(
        preferences: PreferencesStore,
        cameras: any CameraQuerying,
        packManager: PackManager,
        coreLocation: CoreLocationService?,
        notifications: UserNotificationService
    ) -> WarningController {
        if let coreLocation {
            return WarningController(
                preferences: preferences,
                cameras: cameras,
                platform: WarningPlatform(
                    location: coreLocation,
                    liveLocation: coreLocation,
                    sessions: coreLocation,
                    regionMonitor: PassiveRegionMonitor(),
                    notifier: notifications,
                    system: SystemConditionsService()
                ),
                cooldownStore: CooldownStore(),
                sessionStore: WarningSessionStore(),
                // Hintergrundstart ohne Oberfläche: Kameradaten selbst öffnen (idempotent).
                prepareCameraData: { (try? await packManager.bootstrap()) != nil }
            )
        }
        let options = FixtureOptions.current
        let suite = "lb.fixtures.warnings"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        if !options.keepsState { defaults.removePersistentDomain(forName: suite) }
        return WarningController.preview(
            preferences: preferences,
            cameras: cameras,
            fix: options.isLocationUnavailable ? nil : fixtureFix(accuracy: 10),
            sessionStore: WarningSessionStore(defaults: defaults),
            access: options.locationAccess ?? LocationAccess(authorization: .whenInUse, isFullAccuracy: true),
            notifications: options.notifications,
            system: options.system
        )
    }

    /// Fester Standort des Fixture-Modus: Berlin-Mitte.
    private static func fixtureFix(accuracy: Double) -> LocationFix {
        LocationFix(coordinate: Coordinate(latitude: 52.5200, longitude: 13.4050), horizontalAccuracy: accuracy, timestamp: Date())
    }
}
