import Foundation
import LBDomain
import Observation
import OSLog

/// Zustand der Kamerakarte: entprellte Abfragen des sichtbaren Ausschnitts,
/// Aggregation bei weitem Zoom, Filter, Auswahl und „Meine Position“.
@MainActor
@Observable
public final class MapModel {
    public enum Content: Equatable, Sendable {
        case cameras([Camera])
        case aggregates([CameraAggregate], cellSizeDegrees: Double)

        public var isEmpty: Bool {
            switch self {
            case .cameras(let cameras): cameras.isEmpty
            case .aggregates(let aggregates, _): aggregates.isEmpty
            }
        }
    }

    public enum Selection: Equatable, Sendable {
        case resolving(CameraID)
        case camera(Camera)
        /// Nach einem Packwechsel nicht mehr im Datenstand enthalten.
        case missing(CameraID)

        public var id: CameraID {
            switch self {
            case .resolving(let id), .missing(let id): id
            case .camera(let camera): camera.id
            }
        }
    }

    public enum LocationPrompt: Equatable, Sendable {
        /// Erklärung vor der ersten Systemabfrage.
        case primer
        /// Zugriff verweigert oder eingeschränkt: Verweis auf die Einstellungen.
        case denied
        /// Kein Standort innerhalb der Wartezeit.
        case unavailable
    }

    /// Ausschnitt, den die Kartenansicht einmalig anfahren soll; `id` unterscheidet Wiederholungen.
    public struct Focus: Equatable, Sendable {
        public let id: Int
        public let rect: GeoRect
    }

    /// Abfrageparameter eines Ladevorgangs.
    struct Request: Equatable, Sendable {
        var rect: GeoRect
        var widthPoints: Double
        var filter: CameraFilter
    }

    nonisolated public static let aggregationThreshold = 1_500
    nonisolated public static let cameraLimit = 2_000
    nonisolated public static let defaultDebounce = Duration.milliseconds(150)
    /// Zellgrößen als Zweierpotenzen eines Grads: 2⁻¹⁰ ° (≈ 100 m) bis 2 °.
    nonisolated public static let cellExponentRange = -10...1
    /// Gesamtansicht Deutschland für den ersten Kartenstart.
    nonisolated public static let germanyOverview = GeoRect(minLatitude: 47.2, maxLatitude: 55.1, minLongitude: 5.8, maxLongitude: 15.1)

    public private(set) var state: LoadState<Content> = .idle
    public private(set) var selection: Selection?
    public private(set) var focus: Focus?
    public private(set) var locationPrompt: LocationPrompt?
    public private(set) var isLocating = false
    public let initialRect: GeoRect

    /// Zuletzt gemeldeter sichtbarer Ausschnitt (nur im Speicher).
    @ObservationIgnored public private(set) var visibleRect: GeoRect?

    private var storedFilter: CameraFilter

    @ObservationIgnored private let cameras: any CameraQuerying
    @ObservationIgnored private let preferences: PreferencesStore
    @ObservationIgnored private let location: any LocationAccessProviding
    @ObservationIgnored private let debouncer: any Debouncing
    @ObservationIgnored private var viewportWidth: Double = 0
    /// Einzelkamera-Ergebnis samt abgefragtem Rechteck: kleine Verschiebungen darin brauchen keine neue Abfrage.
    @ObservationIgnored private var coveredRequest: Request?
    @ObservationIgnored private var focusCounter = 0
    @ObservationIgnored private var didAutoFocus = false
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "app.littlebrother", category: "map")
    /// Laufende (ggf. entprellte) Abfrage; für Tests sichtbar.
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?

    public init(
        cameras: any CameraQuerying,
        preferences: PreferencesStore,
        location: any LocationAccessProviding,
        debouncer: any Debouncing = SleepDebouncer(MapModel.defaultDebounce),
        initialRect: GeoRect = MapModel.germanyOverview
    ) {
        self.cameras = cameras
        self.preferences = preferences
        self.location = location
        self.debouncer = debouncer
        self.initialRect = initialRect
        self.storedFilter = preferences.mapFilter
    }

    // MARK: Filter

    /// Lokal gespeicherter Anzeigefilter; jede Änderung lädt den Ausschnitt neu.
    public var filter: CameraFilter {
        get { storedFilter }
        set {
            guard newValue != storedFilter else { return }
            storedFilter = newValue
            preferences.mapFilter = newValue
            coveredRequest = nil
            scheduleRefresh(debounced: false)
        }
    }

    public func resetFilter() {
        filter = .default
    }

    /// Nach einem Datenschutz-Reset den Filter neu lesen, ohne ihn zurückzuschreiben.
    public func reloadPreferences() {
        let stored = preferences.mapFilter
        guard stored != storedFilter else { return }
        storedFilter = stored
        coveredRequest = nil
        scheduleRefresh(debounced: false)
    }

    // MARK: Ausschnitt und Abfragen

    /// Meldung der Kartenansicht nach jeder Bewegung.
    public func visibleRegionChanged(_ rect: GeoRect, widthPoints: Double) {
        visibleRect = rect
        viewportWidth = widthPoints
        if let covered = coveredRequest, covered.filter == storedFilter, Self.rect(covered.rect, contains: rect) {
            refreshTask?.cancel()
            // Eine abgebrochene Abfrage darf den Ladezustand nicht hängen lassen; der gezeigte
            // Inhalt gehört zum abgedeckten Rechteck.
            if case .loading(let previous) = state {
                state = previous.map(LoadState.loaded) ?? .empty
            }
            return
        }
        scheduleRefresh(debounced: true)
    }

    /// Lädt den aktuellen Ausschnitt sofort neu (z. B. „Erneut versuchen“).
    public func reload() {
        coveredRequest = nil
        scheduleRefresh(debounced: false)
    }

    /// Nach einem Packwechsel: Ausschnitt neu laden und Auswahl über die stabile ID neu auflösen.
    public func packDidChange() async {
        reload()
        guard let selection else { return }
        await resolve(selection.id)
    }

    private func scheduleRefresh(debounced: Bool) {
        refreshTask?.cancel()
        guard let rect = visibleRect else { return }
        let request = Request(rect: rect, widthPoints: viewportWidth, filter: storedFilter)
        let cameras = self.cameras
        let debouncer = self.debouncer
        refreshTask = Task { [weak self] in
            if debounced {
                do { try await debouncer.wait() } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.markLoading()
            do {
                let content = try await Self.query(request, cameras: cameras)
                guard !Task.isCancelled else { return }
                self?.finish(request, content: content)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.fail(error)
            }
        }
    }

    private func markLoading() {
        switch state {
        case .idle: state = .loading(previous: nil)
        case .loaded(let content): state = .loading(previous: content)
        case .failed(_, let previous): state = .loading(previous: previous)
        case .loading, .empty: break
        }
    }

    private func finish(_ request: Request, content: Content) {
        if case .cameras = content {
            coveredRequest = Request(rect: Self.expandedRect(request.rect), widthPoints: request.widthPoints, filter: request.filter)
        } else {
            coveredRequest = nil
        }
        state = content.isEmpty ? .empty : .loaded(content)
    }

    private func fail(_ error: any Error) {
        logger.error("Kartenabfrage fehlgeschlagen: \(String(describing: type(of: error)), privacy: .public)")
        coveredRequest = nil
        state = .failed(message: String(localized: "Kameradaten konnten nicht geladen werden."), previous: state.value)
    }

    /// Zählung entscheidet zwischen Aggregaten und Einzelkameras. Läuft nie auf dem Main Thread.
    @concurrent
    nonisolated static func query(_ request: Request, cameras: any CameraQuerying) async throws -> Content {
        let expanded = expandedRect(request.rect)
        let count = try await cameras.count(in: expanded, filter: request.filter)
        try Task.checkCancellation()
        if count > aggregationThreshold {
            let cell = aggregationCellSize(for: request.rect, widthPoints: request.widthPoints)
            let aggregates = try await cameras.aggregates(
                in: snapped(expanded, toCellSize: cell),
                cellSizeDegrees: cell,
                filter: request.filter
            )
            return .aggregates(aggregates, cellSizeDegrees: cell)
        }
        return .cameras(try await cameras.cameras(in: expanded, filter: request.filter, limit: cameraLimit))
    }

    /// Mindestbreite einer Aggregatzelle auf dem Bildschirm; größer als der größte Zählkreis (64 pt),
    /// damit sich benachbarte Kreise nicht überdecken.
    nonisolated public static let minimumCellWidthPoints = 72.0

    /// Zellgröße als Zweierpotenz-Bruchteil eines Grads, damit das Raster beim Verschieben und bei
    /// kleinen Zoomänderungen stabil bleibt. Aufgerundet, damit eine Zelle nie schmaler als
    /// `minimumCellWidthPoints` wird (bei Telefonbreite etwa 3–6 Zellen nebeneinander).
    public nonisolated static func aggregationCellSize(for rect: GeoRect, widthPoints: Double) -> Double {
        let targetCells = widthPoints > 0 ? min(12, max(3, widthPoints / minimumCellWidthPoints)) : 5
        let span = max(rect.longitudeSpan, 1e-9)
        let exponent = Int(log2(span / targetCells).rounded(.up))
        let clamped = min(cellExponentRange.upperBound, max(cellExponentRange.lowerBound, exponent))
        return pow(2, Double(clamped))
    }

    /// Sichtbares Rechteck um 15 % je Seite erweitert, damit kleine Verschiebungen keine Lücken zeigen.
    nonisolated static func expandedRect(_ rect: GeoRect) -> GeoRect {
        guard !rect.crossesAntimeridian else { return rect }
        let dLat = rect.latitudeSpan * 0.15
        let dLon = rect.longitudeSpan * 0.15
        return GeoRect(
            minLatitude: max(-90, rect.minLatitude - dLat),
            maxLatitude: min(90, rect.maxLatitude + dLat),
            minLongitude: max(-180, rect.minLongitude - dLon),
            maxLongitude: min(180, rect.maxLongitude + dLon)
        )
    }

    /// Auf ganze Zellen erweitert, damit Randzellen vollständig gezählt werden.
    nonisolated static func snapped(_ rect: GeoRect, toCellSize cell: Double) -> GeoRect {
        guard !rect.crossesAntimeridian, cell > 0 else { return rect }
        return GeoRect(
            minLatitude: max(-90, (rect.minLatitude / cell).rounded(.down) * cell),
            maxLatitude: min(90, (rect.maxLatitude / cell).rounded(.up) * cell),
            minLongitude: max(-180, (rect.minLongitude / cell).rounded(.down) * cell),
            maxLongitude: min(180, (rect.maxLongitude / cell).rounded(.up) * cell)
        )
    }

    nonisolated static func rect(_ outer: GeoRect, contains inner: GeoRect) -> Bool {
        guard !outer.crossesAntimeridian, !inner.crossesAntimeridian else { return false }
        return outer.minLatitude <= inner.minLatitude && outer.maxLatitude >= inner.maxLatitude
            && outer.minLongitude <= inner.minLongitude && outer.maxLongitude >= inner.maxLongitude
    }

    // MARK: Auswahl

    public func select(_ camera: Camera) {
        resolveTask?.cancel()
        selection = .camera(camera)
    }

    public func select(id: CameraID) async {
        await resolve(id)
    }

    public func clearSelection() {
        resolveTask?.cancel()
        selection = nil
    }

    private func resolve(_ id: CameraID) async {
        resolveTask?.cancel()
        if case .camera(let current)? = selection, current.id == id {
            // Bisherige Daten bleiben sichtbar, bis die neue Generation geantwortet hat.
        } else {
            selection = .resolving(id)
        }
        let cameras = self.cameras
        let task = Task { [weak self] in
            let result: Camera??
            do { result = try await cameras.camera(id: id) } catch { result = nil }
            guard !Task.isCancelled, let self, self.selection?.id == id else { return }
            switch result {
            case .some(.some(let camera)): self.selection = .camera(camera)
            case .some(.none): self.selection = .missing(id)
            case .none:
                // Abfragefehler: vorhandene Daten behalten, sonst als nicht verfügbar zeigen.
                if case .resolving = self.selection { self.selection = .missing(id) }
            }
        }
        resolveTask = task
        await task.value
    }

    // MARK: Meine Position

    /// „Meine Position“: Primer vor der ersten Systemabfrage, sonst Kartenausschnitt auf den Standort setzen.
    public func showUserLocation() async {
        switch location.access.authorization {
        case .notDetermined: locationPrompt = .primer
        case .denied, .restricted: locationPrompt = .denied
        case .whenInUse, .always: await focusOnCurrentFix()
        }
    }

    /// Nach Bestätigung des Primers: Systemabfrage auslösen.
    public func confirmLocationPrimer() async {
        locationPrompt = nil
        let access = await location.requestWhenInUse()
        if access.authorization.allowsForegroundUse {
            await focusOnCurrentFix()
        } else {
            locationPrompt = .denied
        }
    }

    public func dismissLocationPrompt() {
        locationPrompt = nil
    }

    /// Beim ersten Kartenaufruf auf den Standort zentrieren, aber nur mit bereits erteilter Berechtigung.
    public func focusOnUserIfAuthorized() async {
        guard !didAutoFocus else { return }
        didAutoFocus = true
        guard location.access.authorization.allowsForegroundUse else { return }
        guard let fix = await location.currentFix(timeout: .seconds(5)) else { return }
        focus(on: fix.coordinate, radiusMeters: 800)
    }

    private func focusOnCurrentFix() async {
        isLocating = true
        defer { isLocating = false }
        guard let fix = await location.currentFix(timeout: .seconds(10)) else {
            locationPrompt = .unavailable
            return
        }
        focus(on: fix.coordinate, radiusMeters: max(400, fix.horizontalAccuracy * 3))
    }

    public func focus(on coordinate: Coordinate, radiusMeters: Double) {
        focus(on: GeoMath.boundingRect(around: coordinate, radiusMeters: radiusMeters))
    }

    public func focus(on rect: GeoRect) {
        focusCounter += 1
        focus = Focus(id: focusCounter, rect: rect)
    }
}
