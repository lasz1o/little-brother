import Foundation
import LBDomain
import Testing
@testable import LBAppCore

@MainActor
@Suite("CameraDetailModel")
struct CameraDetailModelTests {
    @Test("Bekannte Kamera wird geladen, Entfernung nur mit Berechtigung")
    func loadsKnownCamera() async throws {
        let camera = makeCamera(1, at: Coordinate(latitude: 52.5210, longitude: 13.4050))
        let model = CameraDetailModel(
            cameraID: camera.id,
            cameras: InMemoryCameraStore(cameras: [camera]),
            location: FixedLocationProvider(fix: fix(at: berlin))
        )
        #expect(model.state == .loading)
        await model.load()
        #expect(model.state == .loaded(camera))
        let distance = try #require(model.distanceMeters)
        #expect(abs(distance - 111) < 2)

        let withoutPermission = CameraDetailModel(
            cameraID: camera.id,
            cameras: InMemoryCameraStore(cameras: [camera]),
            location: FixedLocationProvider(access: LocationAccess(authorization: .denied, isFullAccuracy: true), fix: fix(at: berlin))
        )
        await withoutPermission.load()
        #expect(withoutPermission.distanceMeters == nil)

        // Grober oder ungefährer Standort → keine Entfernung.
        let coarse = CameraDetailModel(
            cameraID: camera.id,
            cameras: InMemoryCameraStore(cameras: [camera]),
            location: FixedLocationProvider(fix: fix(at: berlin, accuracy: 2_000))
        )
        await coarse.load()
        #expect(coarse.distanceMeters == nil)
        let approximate = CameraDetailModel(
            cameraID: camera.id,
            cameras: InMemoryCameraStore(cameras: [camera]),
            location: FixedLocationProvider(access: LocationAccess(authorization: .whenInUse, isFullAccuracy: false), fix: fix(at: berlin))
        )
        await approximate.load()
        #expect(approximate.distanceMeters == nil)
    }

    @Test("Unbekannte ID ergibt den eigenen Zustand „nicht gefunden“")
    func notFound() async {
        let model = CameraDetailModel(
            cameraID: cameraID(404),
            cameras: InMemoryCameraStore(cameras: [makeCamera(1, at: berlin)]),
            location: FixedLocationProvider(fix: nil)
        )
        await model.load()
        #expect(model.state == .notFound)
    }

    @Test("Vorgeladene Kamera verschwindet nach Packwechsel")
    func preloadedCameraRemoved() async {
        let camera = makeCamera(3, at: berlin)
        let store = MutableCameraStore(cameras: [camera])
        let model = CameraDetailModel(camera: camera, cameras: store, location: FixedLocationProvider(fix: nil))
        #expect(model.camera == camera)
        store.replace(with: [])
        await model.load()
        #expect(model.state == .notFound)

        store.setFailing(true)
        await model.load()
        if case .failed = model.state {} else { Issue.record("Erwartet Fehlerzustand, erhalten: \(model.state)") }
    }

    @Test("Fehler beim Neuladen behält die gezeigte Kamera")
    func reloadFailureKeepsCamera() async {
        let camera = makeCamera(4, at: berlin)
        let store = MutableCameraStore(cameras: [camera])
        let model = CameraDetailModel(camera: camera, cameras: store, location: FixedLocationProvider(fix: nil))
        store.setFailing(true)
        await model.load()
        #expect(model.state == .loaded(camera))
    }
}

@MainActor
@Suite("PlaceSearchModel")
struct PlaceSearchModelTests {
    @Test("Kurze Eingaben lösen keine Suche aus")
    func shortQueryIsIdle() async {
        let searcher = RecordingPlaceSearch()
        let model = PlaceSearchModel(searcher: searcher, debouncer: ImmediateDebouncer())
        model.query = "A"
        await model.searchTask?.value
        #expect(model.suggestions == .idle)
        #expect(searcher.queries.isEmpty)
    }

    @Test("Entprellte Vorschläge: nur die letzte Eingabe wird gesucht")
    func debouncedSuggestions() async throws {
        let searcher = RecordingPlaceSearch()
        let model = PlaceSearchModel(searcher: searcher, debouncer: SleepDebouncer(.milliseconds(40)))
        model.query = "Al"
        model.query = "Ale"
        model.query = "Alex"
        await model.searchTask?.value
        #expect(searcher.queries == ["Alex"])
        let suggestion = try #require(model.suggestions.value?.first)

        let place = await model.select(suggestion)
        #expect(place == searcher.place)
        #expect(!model.resolveFailed)

        model.query = "Zzz"
        await model.searchTask?.value
        #expect(model.suggestions == .empty)
    }

    @Test("Fehler der Suche und der Auflösung werden angezeigt")
    func failures() async {
        let searcher = RecordingPlaceSearch()
        searcher.failing = true
        let model = PlaceSearchModel(searcher: searcher, debouncer: ImmediateDebouncer())
        model.query = "Alex"
        await model.searchTask?.value
        #expect(model.suggestions.errorMessage != nil)

        let place = await model.select(PlaceSuggestion(id: "alex", title: "Alexanderplatz", subtitle: ""))
        #expect(place == nil)
        #expect(model.resolveFailed)
    }

    @Test("Statische Fixture-Suche findet Beispielorte offline")
    func staticSearch() async throws {
        let search = StaticPlaceSearch.preview
        let results = try await search.suggestions(for: "alex")
        let first = try #require(results.first)
        let place = try await search.resolve(first)
        #expect(place?.name == "Alexanderplatz, Berlin")
    }
}

@Suite("AppLink und Entfernung")
struct AppLinkAndDistanceTests {
    @Test("Deep Links: gültige, ungültige und fremde URLs")
    func parsing() throws {
        let id = cameraID(42)
        let url = try #require(AppLink.url(for: id))
        #expect(url.absoluteString == "littlebrother://camera/00000000-0000-4000-8000-000000000042")
        #expect(AppLink(url: url) == .camera(id))
        #expect(AppLink(url: try #require(URL(string: "LittleBrother://camera/00000000-0000-4000-8000-000000000042"))) == .camera(id))
        #expect(AppLink(url: try #require(URL(string: "littlebrother://camera/kein-uuid"))) == .invalid)
        #expect(AppLink(url: try #require(URL(string: "littlebrother://camera"))) == .invalid)
        #expect(AppLink(url: try #require(URL(string: "littlebrother://settings/x"))) == .invalid)
        #expect(AppLink(url: try #require(URL(string: "https://example.org/camera/x"))) == nil)
    }

    @Test("Entfernungen werden ohne Scheinpräzision gerundet", arguments: [
        (3.0, 10.0, ApproximateDistance.Unit.meters),
        (84.0, 80.0, .meters),
        (125.0, 130.0, .meters),
        (994.0, 990.0, .meters),
        (995.0, 1.0, .kilometers),
        (1_234.0, 1.2, .kilometers),
        (9_949.0, 9.9, .kilometers),
        (12_600.0, 13.0, .kilometers),
    ])
    func rounding(meters: Double, value: Double, unit: ApproximateDistance.Unit) {
        let distance = ApproximateDistance(meters: meters)
        #expect(distance.unit == unit)
        #expect(abs(distance.value - value) < 0.0001)
    }

    @Test("Ungültige Entfernungen fallen auf das Minimum zurück")
    func invalidDistance() {
        #expect(ApproximateDistance(meters: .nan) == ApproximateDistance(meters: 0))
        #expect(ApproximateDistance(meters: -5).value == 10)
    }
}
