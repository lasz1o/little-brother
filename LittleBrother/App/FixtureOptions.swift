import Foundation
import LBAppCore
import LBData

/// Launch-Argumente des Fixture-Modus, einmal zentral geparst. Sie gelten nur zusammen mit
/// `-LBFixtureMode` und dienen den UI-Tests, Zustände herzustellen, die im Simulator sonst nicht
/// erreichbar sind.
///
/// Werte stehen als eigenes Argument hinter dem Schalter, z. B. `-LBFixtureLocation denied`.
struct FixtureOptions {
    /// Dichter Beispielbestand: Die Karte aggregiert bei weitem Zoom.
    var isDense = false
    /// Startet ohne automatischen Standort-Zoom auf dem weiten Startausschnitt (für Aggregat-UI-Tests).
    var startsAtWideZoom = false
    /// 61 Tage alter Datenstand („Daten veraltet“; ohne Netz-Updates gilt die 60-Tage-Grenze).
    var isStale = false
    /// Einstellungen bleiben über Neustarts erhalten (sonst bei jedem Start gelöscht).
    var keepsState = false
    /// Einführung gilt als erledigt.
    var skipsOnboarding = false
    /// Standortberechtigung für Karte, Umgebung, Hinweise und Meldungen; `nil` = „Beim Verwenden“, genau.
    var locationAccess: LocationAccess?
    /// Berechtigung erteilt, aber kein Fix verfügbar.
    var isLocationUnavailable = false
    var notifications: NotificationAuthorization = .authorized
    var system: SystemConditions = .unrestricted
    /// Offline-Hinweis der Karte, unabhängig vom echten Netz.
    var isOffline = false
    /// Startfehler beim Öffnen der Kameradaten; mit `once` gelingt der zweite Versuch.
    var launchFailure: PackError?
    var launchFailsOnce = false
    /// Ergebnis von „Jetzt prüfen“ in „Datenstand & Speicher“.
    var updateOutcome: FixtureUpdateOutcome?
    /// Alle Kameraabfragen schlagen fehl.
    var queryFails = false
    /// Kein einziger Datensatz.
    var isEmpty = false
    /// Fehler der ersten Sendeversuche an OpenStreetMap.
    var reportFailures: [OSMNoteError] = []
    /// Bereits gesendete Meldungen heute (Tageslimit).
    var reportsUsedToday = 0
    /// Szenario für die experimentelle Kamerabrillen-Suche (`-LBFixtureGlasses ...`).
    var glassesScenario: String?
    /// Brillen-Einführung überspringen.
    var skipsGlassesIntro = false
    /// Kürzere maximale Suchdauer (Sekunden) für Timeout-Tests.
    var glassesMaxSeconds: Int?
    /// Blendet Entwicklerwerkzeuge der Debug-Builds aus (Store-Screenshots zeigen die App wie im Release).
    var hidesDebugTools = false

    static let current = FixtureOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String] = []) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        isDense = arguments.contains("-LBFixtureDense")
        startsAtWideZoom = arguments.contains("-LBFixtureWideZoom")
        isStale = arguments.contains("-LBFixtureStale")
        keepsState = arguments.contains("-LBFixtureKeepState")
        skipsOnboarding = arguments.contains("-LBFixtureSkipOnboarding")
        isOffline = arguments.contains("-LBFixtureOffline")
        queryFails = arguments.contains("-LBFixtureQueryFailure")
        isEmpty = arguments.contains("-LBFixtureEmpty")

        switch value(after: "-LBFixtureLocation") {
        case "notDetermined": locationAccess = LocationAccess(authorization: .notDetermined, isFullAccuracy: true)
        case "denied": locationAccess = LocationAccess(authorization: .denied, isFullAccuracy: true)
        case "restricted": locationAccess = LocationAccess(authorization: .restricted, isFullAccuracy: true)
        case "approximate": locationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: false)
        case "always": locationAccess = LocationAccess(authorization: .always, isFullAccuracy: true)
        case "unavailable": isLocationUnavailable = true
        default: break
        }
        if let raw = value(after: "-LBFixtureNotifications"), let authorization = NotificationAuthorization(rawValue: raw) {
            notifications = authorization
        }
        if let raw = value(after: "-LBFixtureSystem") {
            let flags = Set(raw.split(separator: ",").map(String.init))
            system = SystemConditions(
                isLowPowerModeEnabled: flags.contains("lowPower"),
                backgroundRefresh: flags.contains("backgroundRefreshOff") ? .denied : .available,
                isProtectedDataAvailable: !flags.contains("protectedDataUnavailable")
            )
        }
        if let raw = value(after: "-LBFixtureLaunchFailure") {
            let parts = raw.split(separator: ",").map(String.init)
            launchFailure = Self.packError(parts.first ?? "")
            launchFailsOnce = parts.contains("once")
        }
        updateOutcome = value(after: "-LBFixtureUpdates").flatMap(FixtureUpdateOutcome.init(rawValue:))
        if arguments.contains("-LBFixtureReportOfflineOnce") { reportFailures = [.offline] }
        if let raw = value(after: "-LBFixtureReportFailure") {
            reportFailures = raw.split(separator: ",").compactMap { Self.noteError(String($0)) }
        }
        reportsUsedToday = value(after: "-LBFixtureReportQuotaUsed").flatMap(Int.init) ?? 0
        glassesScenario = value(after: "-LBFixtureGlasses")
        skipsGlassesIntro = arguments.contains("-LBFixtureGlassesSkipIntro")
        glassesMaxSeconds = value(after: "-LBFixtureGlassesMaxSeconds").flatMap(Int.init)
        hidesDebugTools = arguments.contains("-LBFixtureHideDebugTools")
    }

    private static func packError(_ name: String) -> PackError {
        switch name {
        case "unsupportedVersion": .unsupportedVersion
        case "insufficientStorage": .insufficientStorage
        case "seedMissing": .seedMissing
        case "noActivePack": .noActivePack
        default: .hashMismatch
        }
    }

    private static func noteError(_ name: String) -> OSMNoteError? {
        switch name {
        case "offline": .offline
        case "connectionLost": .connectionLost
        case "timedOut": .timedOut
        case "rateLimited": .rateLimited
        case "forbidden": .forbidden
        case "rejected": .rejected(status: 400)
        case "serverError": .serverError(status: 503)
        case "invalidResponse": .invalidResponse
        case "insecureConnection": .insecureConnection
        case "other": .other
        default: nil
        }
    }
}

enum FixtureUpdateOutcome: String {
    case upToDate, updated, failed, appUpdateRequired
}
