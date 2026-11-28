import Foundation
import LBDomain

// Plattformgrenzen der Hinweisfunktion. Implementierungen mit Core Location und
// UserNotifications liegen im App-Target; das Package kennt nur diese Protokolle.

// MARK: - Standort

/// Diagnosezustände eines Live-Standortupdates, plattformneutral.
public struct LiveLocationConditions: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let authorizationDenied = LiveLocationConditions(rawValue: 1 << 0)
    public static let authorizationDeniedGlobally = LiveLocationConditions(rawValue: 1 << 1)
    public static let authorizationRestricted = LiveLocationConditions(rawValue: 1 << 2)
    public static let insufficientlyInUse = LiveLocationConditions(rawValue: 1 << 3)
    public static let locationUnavailable = LiveLocationConditions(rawValue: 1 << 4)
    public static let accuracyLimited = LiveLocationConditions(rawValue: 1 << 5)
    public static let stationary = LiveLocationConditions(rawValue: 1 << 6)
    public static let authorizationRequestInProgress = LiveLocationConditions(rawValue: 1 << 7)
    public static let serviceSessionRequired = LiveLocationConditions(rawValue: 1 << 8)

    /// Berechtigung entzogen oder Ortungsdienste aus: Die Unterwegs-Sitzung endet.
    public var revokesAuthorization: Bool {
        !isDisjoint(with: [.authorizationDenied, .authorizationDeniedGlobally, .authorizationRestricted])
    }
}

public struct LiveLocationUpdate: Hashable, Sendable {
    public var fix: LocationFix?
    public var conditions: LiveLocationConditions

    public init(fix: LocationFix?, conditions: LiveLocationConditions = []) {
        self.fix = fix
        self.conditions = conditions
    }
}

/// Bestimmt die Konfiguration der Live-Updates.
public enum LiveTrackingProfile: Hashable, Sendable {
    /// Unterwegs-Sitzung mit gewählter Fortbewegung.
    case session(TravelMode)
    /// Verfolgung innerhalb einer Kameragruppe der passiven Überwachung.
    case passive
}

/// Core-Location-Sitzungen, die die App halten muss.
public enum LocationSessionKind: Hashable, Sendable, CaseIterable {
    /// „Beim Verwenden“ mit temporär voller Genauigkeit plus Hintergrundaktivität (blauer Indikator).
    case travel
    /// „Immer“ für die passive Überwachung.
    case passive
}

/// Standortberechtigungen über `LocationAccessProviding` hinaus.
@MainActor
public protocol WarningLocationProviding: LocationAccessProviding {
    /// Fragt „Immer“ an (nur aus „Beim Verwenden“ heraus und im Vordergrund) und kehrt nach der
    /// Entscheidung zurück; ohne Systemdialog sofort mit dem aktuellen Stand.
    func requestAlways() async -> LocationAccess
    /// Jede Änderung von Berechtigung oder Genauigkeit.
    func accessChanges() -> AsyncStream<LocationAccess>
}

/// Kontinuierliche Standortupdates. Die Folge endet, wenn der konsumierende Task abgebrochen wird.
@MainActor
public protocol LiveLocationProviding: AnyObject {
    func liveUpdates(_ profile: LiveTrackingProfile) -> AsyncStream<LiveLocationUpdate>
}

/// Hält Core-Location-Sitzungen. `beginSession` muss beim Hintergrundstart sofort und synchron
/// erfolgen, sonst endet eine laufende Sitzung (SDK-Header `CLBackgroundActivitySession`).
@MainActor
public protocol LocationSessionHolding: AnyObject {
    /// Idempotent.
    func beginSession(_ kind: LocationSessionKind)
    func endSession(_ kind: LocationSessionKind)
}

// MARK: - Regionen

public enum RegionMonitorIssue: String, Hashable, Sendable, CaseIterable {
    case accuracyLimited
    case authorizationDenied
    /// Ortungsdienste systemweit ausgeschaltet.
    case locationServicesOff
    case insufficientlyInUse
    case persistenceUnavailable
    case conditionLimitExceeded
    case conditionUnsupported
    case serviceSessionRequired
}

public struct RegionMonitorEvent: Hashable, Sendable {
    public enum Transition: Hashable, Sendable {
        case entered
        case exited
        case unknown
    }

    public var regionID: String
    /// Aus dem System-Monitor rekonstruiert; `nil`, wenn die Bedingung nicht mehr auflösbar ist.
    public var region: MonitoringPlan.Region?
    public var transition: Transition
    public var issues: Set<RegionMonitorIssue>

    public init(
        regionID: String,
        region: MonitoringPlan.Region?,
        transition: Transition,
        issues: Set<RegionMonitorIssue> = []
    ) {
        self.regionID = regionID
        self.region = region
        self.transition = transition
        self.issues = issues
    }

    public var kind: MonitoringPlan.Region.Kind? {
        region?.kind ?? MonitoringPlan.kind(forIdentifier: regionID)
    }
}

/// Einziger Zugang zum Region-Monitoring (alle Registrierungen über einen Monitor).
public protocol RegionMonitoring: Sendable {
    /// Ereignisse aller Bedingungen; genau ein Konsument.
    var events: AsyncStream<RegionMonitorEvent> { get }
    /// Öffnet den Monitor und beginnt sofort, Ereignisse zu konsumieren. Wartet vorher bei Bedarf,
    /// bis geschützte Daten verfügbar sind. Idempotent.
    func start() async
    /// Gleicht die registrierten Bedingungen per Diff ab: erst entfernen, dann hinzufügen.
    @discardableResult
    func apply(_ plan: MonitoringPlan) async -> MonitoringDiff
    func removeAll() async
    func monitoredIdentifiers() async -> [String]
}

// MARK: - Mitteilungen

public enum NotificationAuthorization: String, Hashable, Sendable {
    case notDetermined
    case denied
    case authorized

    public var allowsDelivery: Bool { self == .authorized }
}

/// Lokale Mitteilungen. Implementierungen werfen, wenn das System einen Hinweis nicht annimmt;
/// nur dann bleibt der Cooldown ungesetzt.
public protocol WarningNotifying: Sendable {
    func authorization() async -> NotificationAuthorization
    func requestAuthorization() async -> NotificationAuthorization
    func deliver(alert: WarningAlert, settings: WarningSettings) async throws
    /// Bereichshinweis der sparsamen passiven Überwachung („Bekannte Kameras in der Nähe“).
    func deliverAreaHint(cameraCount: Int, settings: WarningSettings) async throws
    func deliverTestHint(settings: WarningSettings) async throws
    /// Entfernt ausstehende und zugestellte Hinweise.
    func removeAll() async
}

// MARK: - Systembedingungen

public enum BackgroundRefreshStatus: String, Hashable, Sendable {
    case available
    case denied
    case restricted
}

public struct SystemConditions: Hashable, Sendable {
    public var isLowPowerModeEnabled: Bool
    public var backgroundRefresh: BackgroundRefreshStatus
    /// `false` vor der ersten Entsperrung (und bei gesperrtem Gerät für Dateien mit `complete`-Schutz).
    public var isProtectedDataAvailable: Bool

    public init(isLowPowerModeEnabled: Bool, backgroundRefresh: BackgroundRefreshStatus, isProtectedDataAvailable: Bool) {
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.backgroundRefresh = backgroundRefresh
        self.isProtectedDataAvailable = isProtectedDataAvailable
    }

    public static let unrestricted = SystemConditions(
        isLowPowerModeEnabled: false,
        backgroundRefresh: .available,
        isProtectedDataAvailable: true
    )
}

@MainActor
public protocol SystemConditionsProviding: AnyObject {
    var conditions: SystemConditions { get }
    /// Meldet Änderungen und die Rückkehr in den Vordergrund (dann auch Mitteilungsstatus neu lesen).
    func changes() -> AsyncStream<Void>
}

// MARK: - Bündel

public struct WarningPlatform {
    public var location: any WarningLocationProviding
    public var liveLocation: any LiveLocationProviding
    public var sessions: any LocationSessionHolding
    public var regionMonitor: any RegionMonitoring
    public var notifier: any WarningNotifying
    public var system: any SystemConditionsProviding

    public init(
        location: any WarningLocationProviding,
        liveLocation: any LiveLocationProviding,
        sessions: any LocationSessionHolding,
        regionMonitor: any RegionMonitoring,
        notifier: any WarningNotifying,
        system: any SystemConditionsProviding
    ) {
        self.location = location
        self.liveLocation = liveLocation
        self.sessions = sessions
        self.regionMonitor = regionMonitor
        self.notifier = notifier
        self.system = system
    }
}
