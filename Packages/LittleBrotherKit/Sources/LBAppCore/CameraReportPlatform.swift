import Foundation
import LBData
import LBDomain

// Plattformgrenzen für Meldungen. Core-Location-Adapter liegen im App-Target.

/// Kompasswert in Grad [0, 360) im Uhrzeigersinn ab Nord; geografisch, wenn verfügbar, sonst magnetisch.
public struct CompassHeading: Hashable, Sendable {
    public var degrees: Double
    /// Maximale Abweichung in Grad; `nil` wenn unbekannt.
    public var accuracy: Double?

    public init(degrees: Double, accuracy: Double?) {
        self.degrees = degrees
        self.accuracy = accuracy
    }
}

/// Genaue Position für eine Meldung. Fixes werden nur flüchtig weitergereicht.
@MainActor
public protocol ReportLocationProviding: LocationAccessProviding {
    /// Fortlaufende Updates in höchster Genauigkeit. Solange die Folge läuft, hält die Implementierung
    /// eine Sitzung, die bei ungefährem Standort temporär volle Genauigkeit anfragt.
    func reportUpdates() -> AsyncStream<LiveLocationUpdate>
}

@MainActor
public protocol CompassProviding: AnyObject {
    var isCompassAvailable: Bool { get }
    /// Kompasswerte, bis der konsumierende Task abgebrochen wird.
    func headings() -> AsyncStream<CompassHeading>
}

/// Alles, was ein Meldeablauf braucht.
public struct CameraReportPlatform {
    public var location: any ReportLocationProviding
    public var compass: any CompassProviding
    public var cameras: any CameraQuerying
    public var submitter: any OSMNoteSubmitting
    public var quota: ReportQuotaStore
    /// Host der Note-API (Anzeige in der Vorschau), z. B. `api.openstreetmap.org`.
    public var apiHost: String
    public var clock: any WallClock

    public init(
        location: any ReportLocationProviding,
        compass: any CompassProviding,
        cameras: any CameraQuerying,
        submitter: any OSMNoteSubmitting,
        quota: ReportQuotaStore,
        apiHost: String,
        clock: any WallClock = SystemWallClock()
    ) {
        self.location = location
        self.compass = compass
        self.cameras = cameras
        self.submitter = submitter
        self.quota = quota
        self.apiHost = apiHost
        self.clock = clock
    }
}

/// Clientseitige Spam-Bremse: höchstens `CameraReportPolicy.maxReportsPerDay` erfolgreiche
/// Meldungen je Kalendertag. Gespeichert werden nur Tag und Anzahl, keine Inhalte, Positionen
/// oder Zeitpunkte. Bleibt beim Datenschutz-Reset bewusst erhalten.
public final class ReportQuotaStore: Sendable {
    private static let key = "lb.reports.quota.v1"

    private struct State: Codable {
        var day: String
        var count: Int
    }

    // UserDefaults ist laut Apple thread-sicher.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let calendar: Calendar
    public let limit: Int

    public init(defaults: UserDefaults = .standard, calendar: Calendar = .current, limit: Int = CameraReportPolicy.maxReportsPerDay) {
        self.defaults = defaults
        self.calendar = calendar
        self.limit = limit
    }

    public func remaining(now: Date) -> Int {
        max(0, limit - count(on: now))
    }

    public func recordSubmission(now: Date) {
        let state = State(day: dayKey(now), count: count(on: now) + 1)
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
    }

    private func count(on date: Date) -> Int {
        guard let data = defaults.data(forKey: Self.key),
              let state = try? JSONDecoder().decode(State.self, from: data),
              state.day == dayKey(date)
        else { return 0 }
        return max(0, state.count)
    }

    private func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

// MARK: - Fixture-Modus und Previews

/// Fester, genauer Standort und fester Kompasswert; kein Core Location.
@MainActor
public final class PreviewReportLocation: ReportLocationProviding, CompassProviding {
    public var access: LocationAccess
    public var fix: LocationFix?
    public var heading: CompassHeading?

    public init(
        access: LocationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: true),
        fix: LocationFix?,
        heading: CompassHeading? = CompassHeading(degrees: 135, accuracy: 5)
    ) {
        self.access = access
        self.fix = fix
        self.heading = heading
    }

    public var isCompassAvailable: Bool { heading != nil }

    public func requestWhenInUse() async -> LocationAccess {
        if access.authorization == .notDetermined {
            access = LocationAccess(authorization: .whenInUse, isFullAccuracy: true)
        }
        return access
    }

    public func currentFix(timeout: Duration) async -> LocationFix? {
        guard access.authorization.allowsForegroundUse, var fix else { return nil }
        fix.timestamp = Date()
        return fix
    }

    public func reportUpdates() -> AsyncStream<LiveLocationUpdate> {
        let fix = fix
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                while !Task.isCancelled {
                    if var fix {
                        fix.timestamp = Date()
                        continuation.yield(LiveLocationUpdate(fix: fix))
                    } else {
                        continuation.yield(LiveLocationUpdate(fix: nil, conditions: .locationUnavailable))
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func headings() -> AsyncStream<CompassHeading> {
        let heading = heading
        return AsyncStream { continuation in
            if let heading { continuation.yield(heading) }
        }
    }
}

/// Fake-Client für Fixture-Modus und Previews: sendet nie etwas, liefert nach kurzer Pause eine
/// feste Note-ID. Optional schlagen die ersten Versuche mit vorgegebenen Fehlern fehl.
public actor PreviewNoteSubmitter: OSMNoteSubmitting {
    private var failures: [OSMNoteError]
    private let delay: Duration
    public private(set) var submitted: [OSMNoteDraft] = []

    public init(failures: [OSMNoteError] = [], delay: Duration = .milliseconds(400)) {
        self.failures = failures
        self.delay = delay
    }

    public func submit(_ note: OSMNoteDraft) async throws(OSMNoteError) -> OSMNoteReceipt {
        try? await Task.sleep(for: delay)
        if !failures.isEmpty { throw failures.removeFirst() }
        submitted.append(note)
        let id = Int64(4_711 + submitted.count - 1)
        return OSMNoteReceipt(id: id, webURL: URL(string: "https://www.openstreetmap.org/note/\(id)")!)
    }
}
