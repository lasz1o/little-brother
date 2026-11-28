import Foundation
import LBDomain
import Observation
import OSLog

/// Umgebungsliste: Kameras nach Entfernung zu einem Bezugspunkt.
/// Funktioniert ohne Basiskarte und offline.
@MainActor
@Observable
public final class NearbyModel {
    public enum ReferenceKind: String, CaseIterable, Hashable, Sendable {
        case currentLocation
        case mapCenter
        case manualPlace
    }

    public enum Radius: Int, CaseIterable, Hashable, Sendable {
        case m5 = 5
        case m25 = 25
        case m50 = 50
        case m100 = 100
        case m200 = 200
        case m500 = 500
        case m1000 = 1_000

        public static let `default` = Radius.m500
        public var meters: Double { Double(rawValue) }
    }

    /// Kein Bezugspunkt verfügbar; die Oberfläche zeigt eine passende Aufforderung.
    public enum ReferenceIssue: Equatable, Sendable {
        case locationNotDetermined
        case locationDenied
        case locationUnavailable
        case mapCenterUnavailable
        case noManualPlace
    }

    public struct Result: Equatable, Sendable {
        public var reference: Coordinate
        public var items: [CameraDistance]
        /// `true`, wenn die Liste am Limit abgeschnitten wurde.
        public var isTruncated: Bool
        /// Genauigkeit eines groben GPS-Bezugspunkts (über `preciseReferenceMeters` oder „Ungefährer
        /// Standort“); dann können Entfernungen und Reihenfolge stark abweichen. `nil` bei genauem Fix,
        /// Kartenmitte oder gewähltem Ort.
        public var approximateAccuracyMeters: Double? = nil
    }

    /// Bis zu dieser Genauigkeit gilt ein Fix als Bezugspunkt der Liste als genau.
    nonisolated public static let preciseReferenceMeters: Double = 100

    nonisolated public static let limit = 200

    public private(set) var state: LoadState<Result> = .idle
    public private(set) var referenceIssue: ReferenceIssue?
    public private(set) var manualPlace: ManualPlace?

    private var storedReferenceKind: ReferenceKind
    private var storedRadius: Radius = .default

    @ObservationIgnored private let cameras: any CameraQuerying
    @ObservationIgnored private let preferences: PreferencesStore
    @ObservationIgnored private let location: any LocationAccessProviding
    @ObservationIgnored private let mapCenter: @MainActor () -> Coordinate?
    @ObservationIgnored private let logger = Logger(subsystem: "app.littlebrother", category: "nearby")
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    public init(
        cameras: any CameraQuerying,
        preferences: PreferencesStore,
        location: any LocationAccessProviding,
        mapCenter: @escaping @MainActor () -> Coordinate?
    ) {
        self.cameras = cameras
        self.preferences = preferences
        self.location = location
        self.mapCenter = mapCenter
        let place = preferences.manualPlace
        self.manualPlace = place
        // Ohne Standortfreigabe, aber mit gespeichertem Ort direkt mit diesem starten.
        self.storedReferenceKind = place != nil && !location.access.authorization.allowsForegroundUse
            ? .manualPlace : .currentLocation
    }

    public var referenceKind: ReferenceKind {
        get { storedReferenceKind }
        set {
            guard newValue != storedReferenceKind else { return }
            storedReferenceKind = newValue
            state = Self.loadingState(for: newValue, keeping: state.value)
            scheduleRefresh()
        }
    }

    public var radius: Radius {
        get { storedRadius }
        set {
            guard newValue != storedRadius else { return }
            storedRadius = newValue
            scheduleRefresh()
        }
    }

    /// Filter der Karte gilt auch hier, damit beide Ansichten dieselben Kameras zeigen.
    public var isFilterActive: Bool { !preferences.mapFilter.isDefault }

    /// Bewusst gewählter Ort (Suche); wird lokal gespeichert, nie aus GPS.
    public func setManualPlace(_ place: ManualPlace) {
        preferences.manualPlace = place
        manualPlace = place
        storedReferenceKind = .manualPlace
        state = Self.loadingState(for: .manualPlace, keeping: state.value)
        scheduleRefresh()
    }

    public func clearManualPlace() {
        preferences.manualPlace = nil
        manualPlace = nil
        if storedReferenceKind == .manualPlace {
            state = .loading(previous: nil)
            scheduleRefresh()
        }
    }

    /// Nach einem Datenschutz-Reset neu aus dem `PreferencesStore` lesen.
    public func reloadPreferences() {
        manualPlace = preferences.manualPlace
        storedRadius = .default
        if manualPlace == nil, storedReferenceKind == .manualPlace {
            storedReferenceKind = .currentLocation
        }
        // Nach dem Reset nichts vom alten Bezugsort weiterzeigen.
        state = .loading(previous: nil)
        scheduleRefresh()
    }

    /// Ladezustand beim Wechsel des Bezugspunkts. Ist der neue Bezug sofort da (Kartenmitte,
    /// gewählter Ort), bleibt das bisherige Ergebnis bis zum neuen stehen: kein Aufblitzen der
    /// Ladeanzeige. Der Standort braucht dagegen bis zu einige Sekunden für einen Fix; so lange
    /// dürfen keine Kameras samt Entfernungen zum alten Bezugspunkt unter „Aktueller Standort“ stehen.
    static func loadingState(for kind: ReferenceKind, keeping previous: Result?) -> LoadState<Result> {
        kind == .currentLocation ? .loading(previous: nil) : .loading(previous: previous)
    }

    /// Systemabfrage nach der Erklärung in der Leeransicht.
    public func requestLocationAccess() async {
        _ = await location.requestWhenInUse()
        await refresh()
    }

    /// Lädt neu und wartet auf das Ergebnis; ein laufender Ladevorgang wird abgebrochen.
    public func refresh() async {
        scheduleRefresh()
        await loadTask?.value
    }

    private func scheduleRefresh() {
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            await self?.load()
        }
    }

    private func load() async {
        guard let (reference, accuracy) = await resolveReference() else { return }
        guard !Task.isCancelled else { return }
        referenceIssue = nil
        state = .loading(previous: state.value)
        let radius = storedRadius
        do {
            let items = try await cameras.cameras(
                near: reference,
                radiusMeters: radius.meters,
                filter: preferences.mapFilter,
                limit: Self.limit
            )
            guard !Task.isCancelled else { return }
            state = items.isEmpty
                ? .empty
                : .loaded(Result(
                    reference: reference,
                    items: items,
                    isTruncated: items.count >= Self.limit,
                    approximateAccuracyMeters: accuracy
                ))
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            logger.error("Umgebungsabfrage fehlgeschlagen: \(String(describing: type(of: error)), privacy: .public)")
            state = .failed(message: String(localized: "Kameradaten konnten nicht geladen werden."), previous: state.value)
        }
    }

    /// Bezugspunkt nur flüchtig; ein GPS-Fix wird nie gespeichert. Die Genauigkeit gibt es nur bei
    /// einem groben Fix (siehe `Result.approximateAccuracyMeters`).
    private func resolveReference() async -> (Coordinate, approximateAccuracy: Double?)? {
        switch storedReferenceKind {
        case .currentLocation:
            switch location.access.authorization {
            case .notDetermined: return report(.locationNotDetermined)
            case .denied, .restricted: return report(.locationDenied)
            case .whenInUse, .always: break
            }
            referenceIssue = nil
            if state.value == nil, !state.isLoading { state = .loading(previous: nil) }
            guard let fix = await location.currentFix(timeout: .seconds(8)) else {
                return Task.isCancelled ? nil : report(.locationUnavailable)
            }
            let isPrecise = location.access.isFullAccuracy && fix.horizontalAccuracy <= Self.preciseReferenceMeters
            return (fix.coordinate, isPrecise ? nil : fix.horizontalAccuracy)
        case .mapCenter:
            guard let center = mapCenter() else { return report(.mapCenterUnavailable) }
            return (center, nil)
        case .manualPlace:
            guard let place = manualPlace else { return report(.noManualPlace) }
            return (place.coordinate, nil)
        }
    }

    private func report(_ issue: ReferenceIssue) -> (Coordinate, approximateAccuracy: Double?)? {
        referenceIssue = issue
        state = .idle
        return nil
    }
}
