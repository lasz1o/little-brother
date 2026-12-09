import Foundation
import LBAppCore
import LBData
import LBDomain

/// Feature-Modelle einer UI-Sitzung. Lebt so lange wie die Szene; die Tabs teilen sich diese Instanzen.
@MainActor
final class AppSession {
    let dependencies: AppDependencies
    let app: AppModel
    let map: MapModel
    let nearby: NearbyModel
    let glasses: GlassesScanModel
    let router = AppRouter()
    let placeSearch: any PlaceSearching
    let network: NetworkStatus
    /// Kameradaten aller Screens dieser Sitzung.
    let cameras: any CameraQuerying

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        let fixture = Self.fixtureData(for: dependencies.mode)
        cameras = fixture?.store ?? dependencies.cameras
        app = AppModel(
            source: fixture?.source ?? .live(dependencies.packManager),
            preferences: dependencies.preferences
        )
        network = NetworkStatus(forcedOffline: dependencies.mode == .fixtures && FixtureOptions.current.isOffline)
        let map = MapModel(
            cameras: cameras,
            preferences: dependencies.preferences,
            location: dependencies.location,
            initialRect: fixture?.initialRect ?? MapModel.germanyOverview
        )
        self.map = map
        nearby = NearbyModel(
            cameras: cameras,
            preferences: dependencies.preferences,
            location: dependencies.location,
            mapCenter: { [weak map] in map?.visibleRect?.center }
        )
        let glassesDuration = dependencies.mode == .fixtures
            ? TimeInterval(FixtureOptions.current.glassesMaxSeconds ?? 30 * 60)
            : TimeInterval(30 * 60)
        glasses = GlassesScanModel(
            scanner: dependencies.glassesScanner,
            preferences: dependencies.preferences,
            maxDuration: glassesDuration
        )
        placeSearch = dependencies.mode == .fixtures ? StaticPlaceSearch.preview : MapKitPlaceSearch()
        app.onPackChanged = { [weak warnings = dependencies.warnings] in warnings?.dataDidChange() }
    }

    /// Datenschutz-Reset: alle lokalen Einstellungen, Hinweiszustand und Cooldowns löschen.
    /// Kameradaten bleiben erhalten. Danach erscheint die Einführung erneut.
    func resetLocalSettings() async {
        await LocalStateReset.perform(
            preferences: dependencies.preferences,
            warnings: dependencies.warnings,
            map: map,
            nearby: nearby,
            app: app,
            glasses: glasses,
            onResetNavigation: { router.reset() }
        )
    }

    func detailModel(for id: CameraID) -> CameraDetailModel {
        CameraDetailModel(cameraID: id, cameras: cameras, location: dependencies.location)
    }

    func detailModel(for camera: Camera) -> CameraDetailModel {
        CameraDetailModel(camera: camera, cameras: cameras, location: dependencies.location)
    }

    /// Neuer Meldeablauf („Kamera fehlt?“ oder Problem mit einer Kamera); Duplikatabgleich mit den
    /// Kameradaten dieser Sitzung.
    func reportModel(_ mode: CameraReportModel.Mode) -> CameraReportModel {
        CameraReportModel(
            mode: mode,
            platform: CameraReportPlatform(
                location: dependencies.reportLocation,
                compass: dependencies.compass,
                cameras: cameras,
                submitter: dependencies.noteSubmitter,
                quota: dependencies.reportQuota,
                apiHost: dependencies.osmAPIHost
            )
        )
    }

    /// Fixture-Modus: synthetischer Bestand rund um Berlin-Mitte und passender Startausschnitt;
    /// Datenstand ohne PackManager-Aufruf. `nil` im Live-Modus. Varianten über `FixtureOptions`.
    private static func fixtureData(for mode: AppDependencies.Mode)
        -> (store: any CameraQuerying, initialRect: GeoRect, source: AppModel.PackSource)?
    {
        guard mode == .fixtures else { return nil }
        let options = FixtureOptions.current
        let berlin = Coordinate(latitude: 52.5200, longitude: 13.4050)
        let cameras: InMemoryCameraStore = options.isEmpty ? InMemoryCameraStore(cameras: []) : options.isDense ? .denseFixture : .preview
        let store: any CameraQuerying = options.queryFails ? UnavailablePreviewStore() : cameras
        let rect = GeoMath.boundingRect(around: berlin, radiusMeters: options.isDense ? 25_000 : 1_500)
        // Fixtures haben keine Netz-Updates: veraltet erst nach 60 Tagen (PackInfo.isStale).
        let now = options.isStale ? Date().addingTimeInterval(-61 * 24 * 60 * 60) : Date()
        let info = PackInfo.fixture(recordCount: cameras.cameras.count, now: now)
        guard options.launchFailure != nil || options.updateOutcome != nil else { return (store, rect, .fixture(info)) }
        let provider = FixturePackProvider(
            info: info,
            failure: options.launchFailure,
            failsOnce: options.launchFailsOnce,
            updateOutcome: options.updateOutcome
        )
        return (store, rect, .live(provider))
    }
}
