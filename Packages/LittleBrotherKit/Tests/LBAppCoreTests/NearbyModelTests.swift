import Foundation
import LBDomain
import Testing
@testable import LBAppCore

@MainActor
@Suite("NearbyModel")
struct NearbyModelTests {
    let defaults = TestDefaults()

    private func makeModel(
        cameras: any CameraQuerying = InMemoryCameraStore.preview,
        location: any LocationAccessProviding = FixedLocationProvider(fix: fix(at: berlin)),
        mapCenter: Coordinate? = nil
    ) -> NearbyModel {
        NearbyModel(cameras: cameras, preferences: defaults.preferences, location: location, mapCenter: { mapCenter })
    }

    private func items(_ model: NearbyModel) -> [CameraDistance] {
        model.state.value?.items ?? []
    }

    @Test("Aktueller Standort: aufsteigend sortiert und innerhalb des Radius")
    func sortedWithinRadius() async {
        #expect(NearbyModel.Radius.allCases.map(\.rawValue) == [5, 25, 50, 100, 200, 500, 1_000])
        let model = makeModel()
        model.radius = .m100
        await model.refresh()
        let small = items(model)
        #expect(!small.isEmpty)
        #expect(small.allSatisfy { $0.distanceMeters <= 100 })
        #expect(small.map(\.distanceMeters) == small.map(\.distanceMeters).sorted())

        model.radius = .m1000
        await model.loadTask?.value
        let large = items(model)
        #expect(large.count > small.count)
        #expect(large.allSatisfy { $0.distanceMeters <= 1_000 })
        #expect(model.referenceIssue == nil)
    }

    @Test("Grober Standort: Liste mit Genauigkeit statt scheinbar genauer Entfernungen")
    func approximateReferenceIsMarked() async {
        let precise = makeModel()
        await precise.refresh()
        #expect(precise.state.value?.approximateAccuracyMeters == nil)

        let coarse = makeModel(location: FixedLocationProvider(fix: fix(at: berlin, accuracy: 1_500)))
        await coarse.refresh()
        #expect(coarse.state.value?.approximateAccuracyMeters == 1_500)

        let approximate = makeModel(
            location: FixedLocationProvider(access: LocationAccess(authorization: .whenInUse, isFullAccuracy: false), fix: fix(at: berlin, accuracy: 30))
        )
        await approximate.refresh()
        #expect(approximate.state.value?.approximateAccuracyMeters == 30)

        let mapCenter = makeModel(location: FixedLocationProvider(fix: fix(at: berlin, accuracy: 1_500)), mapCenter: berlin)
        mapCenter.referenceKind = .mapCenter
        await mapCenter.refresh()
        #expect(mapCenter.state.value?.approximateAccuracyMeters == nil)
    }

    @Test("Liste ist auf 200 Einträge begrenzt")
    func limitIsApplied() async {
        let model = makeModel(cameras: InMemoryCameraStore(cameras: cameraGrid(count: 300, around: berlin, spacing: 0.0001)))
        await model.refresh()
        #expect(items(model).count == NearbyModel.limit)
        #expect(model.state.value?.isTruncated == true)
    }

    @Test("Ohne Bezugspunkt: passende Aufforderung statt Liste")
    func missingReference() async {
        let denied = makeModel(location: FixedLocationProvider(access: LocationAccess(authorization: .denied, isFullAccuracy: true), fix: nil))
        await denied.refresh()
        #expect(denied.referenceIssue == .locationDenied)
        #expect(denied.state == .idle)

        let noFix = makeModel(location: FixedLocationProvider(fix: nil))
        await noFix.refresh()
        #expect(noFix.referenceIssue == .locationUnavailable)

        let model = makeModel()
        model.referenceKind = .mapCenter
        await model.loadTask?.value
        #expect(model.referenceIssue == .mapCenterUnavailable)

        model.referenceKind = .manualPlace
        await model.loadTask?.value
        #expect(model.referenceIssue == .noManualPlace)
    }

    @Test("Standortfreigabe nach Aufforderung lädt die Liste")
    func requestLocationAccessLoads() async {
        let location = PromptingLocationProvider(grantsAccess: true, fix: fix(at: berlin))
        let model = makeModel(location: location)
        await model.refresh()
        #expect(model.referenceIssue == .locationNotDetermined)
        #expect(location.requestCount == 0)

        await model.requestLocationAccess()
        #expect(location.requestCount == 1)
        #expect(model.referenceIssue == nil)
        #expect(!items(model).isEmpty)
    }

    @Test("Manueller Ort wird nur aus bewusster Auswahl gespeichert und als Bezug genutzt")
    func manualPlaceReference() async throws {
        let model = makeModel(location: FixedLocationProvider(access: LocationAccess(authorization: .denied, isFullAccuracy: true), fix: nil))
        #expect(model.referenceKind == .currentLocation)
        #expect(defaults.preferences.manualPlace == nil)

        let place = ManualPlace(name: "Alexanderplatz", coordinate: Coordinate(latitude: 52.5219, longitude: 13.4132))
        model.setManualPlace(place)
        await model.loadTask?.value
        #expect(defaults.preferences.manualPlace == place)
        #expect(model.referenceKind == .manualPlace)
        #expect(model.state.value?.reference == place.coordinate)
        let first = try #require(items(model).first)
        #expect(first.distanceMeters == GeoMath.distance(place.coordinate, first.camera.coordinate))

        // Neustart ohne Standortfreigabe startet direkt mit dem gespeicherten Ort.
        let restarted = makeModel(location: FixedLocationProvider(access: LocationAccess(authorization: .denied, isFullAccuracy: true), fix: nil))
        #expect(restarted.referenceKind == .manualPlace)
        #expect(restarted.manualPlace == place)

        model.clearManualPlace()
        await model.loadTask?.value
        #expect(defaults.preferences.manualPlace == nil)
        #expect(model.referenceIssue == .noManualPlace)
    }

    @Test("GPS-Bezug speichert keinen Ort")
    func currentLocationIsNotPersisted() async {
        let model = makeModel()
        await model.refresh()
        #expect(!items(model).isEmpty)
        #expect(defaults.preferences.manualPlace == nil)
    }

    @Test("Kartenmitte als Bezugspunkt")
    func mapCenterReference() async {
        let model = makeModel(mapCenter: berlin)
        model.referenceKind = .mapCenter
        await model.loadTask?.value
        #expect(model.state.value?.reference == berlin)
        #expect(!items(model).isEmpty)
    }

    @Test("Wechsel des Bezugspunkts behält das bisherige Ergebnis, bis das neue da ist")
    func switchingReferenceKeepsPreviousResult() async {
        let model = makeModel(mapCenter: berlin)
        await model.refresh()
        let previous = model.state.value
        #expect(previous != nil)
        model.referenceKind = .mapCenter
        #expect(model.state.isLoading)
        #expect(model.state.value == previous)
        await model.loadTask?.value
        #expect(model.state.value?.reference == berlin)
    }

    @Test("Wechsel auf den Standort zeigt nichts vom alten Bezugspunkt, bis der Fix da ist")
    func switchingToCurrentLocationDropsPreviousResult() async {
        let model = makeModel(mapCenter: berlin)
        model.referenceKind = .mapCenter
        await model.loadTask?.value
        #expect(model.state.value != nil)
        model.referenceKind = .currentLocation
        #expect(model.state == .loading(previous: nil))
        await model.loadTask?.value
        #expect(model.state.value != nil)
    }

    @Test("Nach dem Datenschutz-Reset bleibt keine Liste des alten Orts stehen")
    func reloadPreferencesDropsPreviousResult() async {
        let model = makeModel(mapCenter: berlin)
        model.referenceKind = .mapCenter
        await model.loadTask?.value
        #expect(model.state.value != nil)
        model.reloadPreferences()
        #expect(model.state == .loading(previous: nil))
        await model.loadTask?.value
    }

    @Test("Keine Kameras im Umkreis ergibt den Leerzustand; Kartenfilter gilt auch hier")
    func emptyAndFiltered() async {
        let hamburg = ManualPlace(name: "Hamburg", coordinate: Coordinate(latitude: 53.55, longitude: 10.0))
        let model = makeModel()
        model.setManualPlace(hamburg)
        await model.loadTask?.value
        #expect(model.state == .empty)

        defaults.preferences.mapFilter = CameraFilter(excludedTypes: [.dome])
        model.referenceKind = .currentLocation
        await model.loadTask?.value
        #expect(model.isFilterActive)
        #expect(!items(model).isEmpty)
        #expect(items(model).allSatisfy { $0.camera.type != .dome })
    }

    @Test("Ladefehler wird angezeigt")
    func failure() async {
        let store = MutableCameraStore(cameras: [])
        store.setFailing(true)
        let model = makeModel(cameras: store)
        await model.refresh()
        #expect(model.state.errorMessage != nil)
    }
}
