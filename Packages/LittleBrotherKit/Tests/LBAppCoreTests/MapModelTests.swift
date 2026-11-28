import Foundation
import LBDomain
import Testing
@testable import LBAppCore

@MainActor
@Suite("MapModel")
struct MapModelTests {
    let defaults = TestDefaults()
    let viewport = GeoRect(minLatitude: 52.50, maxLatitude: 52.54, minLongitude: 13.38, maxLongitude: 13.43)

    private func makeModel(
        cameras: any CameraQuerying,
        location: any LocationAccessProviding = FixedLocationProvider(fix: fix(at: berlin)),
        debouncer: any Debouncing = ImmediateDebouncer()
    ) -> MapModel {
        MapModel(cameras: cameras, preferences: defaults.preferences, location: location, debouncer: debouncer)
    }

    private func show(_ rect: GeoRect, on model: MapModel) async {
        model.visibleRegionChanged(rect, widthPoints: 400)
        await model.refreshTask?.value
    }

    // MARK: Aggregation

    @Test("Bis 1.500 Treffer Einzelkameras, darüber Aggregate")
    func aggregationThreshold() async throws {
        let atLimit = makeModel(cameras: InMemoryCameraStore(cameras: cameraGrid(count: 1_500, around: berlin, spacing: 0.00002)))
        await show(viewport, on: atLimit)
        guard case .loaded(.cameras(let cameras)) = atLimit.state else {
            Issue.record("Erwartet Einzelkameras, erhalten: \(atLimit.state)")
            return
        }
        #expect(cameras.count == 1_500)

        let overLimit = makeModel(cameras: InMemoryCameraStore(cameras: cameraGrid(count: 1_501, around: berlin, spacing: 0.00002)))
        await show(viewport, on: overLimit)
        guard case .loaded(.aggregates(let aggregates, let cell)) = overLimit.state else {
            Issue.record("Erwartet Aggregate, erhalten: \(overLimit.state)")
            return
        }
        #expect(aggregates.reduce(0) { $0 + $1.count } == 1_501)
        #expect(cell == MapModel.aggregationCellSize(for: viewport, widthPoints: 400))
    }

    @Test("Zellgröße ist eine Zweierpotenz, stabil bei Verschieben und kleinem Zoom, geklemmt")
    func cellSizeIsStable() {
        func rect(lon: Double, span: Double) -> GeoRect {
            GeoRect(minLatitude: 50, maxLatitude: 50 + span * 0.6, minLongitude: lon, maxLongitude: lon + span)
        }
        let base = MapModel.aggregationCellSize(for: rect(lon: 8, span: 4.0), widthPoints: 400)
        #expect(log2(base) == log2(base).rounded())
        #expect(base == 1)
        // Mindestens ~72 pt breit (größer als der größte Zählkreis), höchstens doppelt so breit.
        let widthPoints = base / 4.0 * 400
        #expect(widthPoints >= MapModel.minimumCellWidthPoints && widthPoints < 2 * MapModel.minimumCellWidthPoints * 2)
        #expect(MapModel.aggregationCellSize(for: rect(lon: 9.3, span: 4.0), widthPoints: 400) == base)
        #expect(MapModel.aggregationCellSize(for: rect(lon: 8, span: 4.6), widthPoints: 400) == base)
        #expect(MapModel.aggregationCellSize(for: rect(lon: 8, span: 0.0001), widthPoints: 400) == pow(2, -10))
        #expect(MapModel.aggregationCellSize(for: rect(lon: -170, span: 340), widthPoints: 400) == 2)
    }

    @Test("Aggregat-Zellen behalten beim Verschieben IDs und vollständige Zählung")
    func aggregateCellsStableWhilePanning() async throws {
        let cameras = cameraGrid(count: 3_000, around: berlin, spacing: 0.001)
        let model = makeModel(cameras: InMemoryCameraStore(cameras: cameras))
        let wide = GeoRect(minLatitude: 52.49, maxLatitude: 52.55, minLongitude: 13.36, maxLongitude: 13.45)
        await show(wide, on: model)
        guard case .loaded(.aggregates(let first, let cell)) = model.state else {
            Issue.record("Erwartet Aggregate, erhalten: \(model.state)")
            return
        }
        let shifted = GeoRect(minLatitude: 52.4905, maxLatitude: 52.5505, minLongitude: 13.3612, maxLongitude: 13.4512)
        await show(shifted, on: model)
        guard case .loaded(.aggregates(let second, let secondCell)) = model.state else {
            Issue.record("Erwartet Aggregate, erhalten: \(model.state)")
            return
        }
        #expect(secondCell == cell)
        let before = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0.count) })
        let common = second.filter { before[$0.id] != nil }
        #expect(!common.isEmpty)
        #expect(common.allSatisfy { before[$0.id] == $0.count })
    }

    // MARK: Entprellung und Abbruch

    @Test("Entprellung fragt nur den letzten Ausschnitt ab")
    func debounceDropsSupersededRegions() async {
        let store = MutableCameraStore(cameras: cameraGrid(count: 20, around: berlin))
        let model = makeModel(cameras: store, debouncer: SleepDebouncer(.milliseconds(50)))
        let first = GeoRect(minLatitude: 48.1, maxLatitude: 48.2, minLongitude: 11.5, maxLongitude: 11.6)
        model.visibleRegionChanged(first, widthPoints: 400)
        model.visibleRegionChanged(viewport, widthPoints: 400)
        await model.refreshTask?.value
        #expect(store.countRects == [MapModel.expandedRect(viewport)])
        #expect(model.state.value != nil)
    }

    @Test("Ergebnis einer abgebrochenen Abfrage überschreibt nie das neuere")
    func staleResultsAreDiscarded() async throws {
        let munich = Coordinate(latitude: 48.137, longitude: 11.575)
        let munichCameras = cameraGrid(count: 5, around: munich, firstIndex: 100)
        let berlinCameras = cameraGrid(count: 7, around: berlin, firstIndex: 200)
        let store = GatedModelCameraStore(cameras: munichCameras + berlinCameras)
        let model = makeModel(cameras: store)
        let munichRect = GeoRect(minLatitude: 48.12, maxLatitude: 48.15, minLongitude: 11.55, maxLongitude: 11.60)

        model.visibleRegionChanged(munichRect, widthPoints: 400)
        let stale = try #require(model.refreshTask)
        await store.waitForCalls(1)
        model.visibleRegionChanged(viewport, widthPoints: 400)
        let current = try #require(model.refreshTask)
        await store.waitForCalls(2)

        await store.release(1)
        await current.value
        await store.release(0)
        await stale.value

        guard case .loaded(.cameras(let shown)) = model.state else {
            Issue.record("Erwartet Kameras, erhalten: \(model.state)")
            return
        }
        #expect(Set(shown.map(\.id)) == Set(berlinCameras.map(\.id)))
    }

    @Test("Kleine Verschiebung im bereits geladenen Rechteck löst keine Abfrage aus")
    func panWithinCoveredRectSkipsQuery() async {
        let store = MutableCameraStore(cameras: cameraGrid(count: 20, around: berlin))
        let model = makeModel(cameras: store)
        await show(viewport, on: model)
        let nudged = GeoRect(minLatitude: 52.501, maxLatitude: 52.541, minLongitude: 13.381, maxLongitude: 13.431)
        await show(nudged, on: model)
        #expect(store.countRects.count == 1)
    }

    @Test("Rückkehr in das geladene Rechteck während einer Abfrage beendet den Ladezustand")
    func returningIntoCoveredRectEndsLoading() async throws {
        let store = GatedModelCameraStore(cameras: cameraGrid(count: 6, around: berlin))
        let model = makeModel(cameras: store)
        model.visibleRegionChanged(viewport, widthPoints: 400)
        await store.release(0)
        await model.refreshTask?.value
        let loaded = model.state
        #expect(loaded.value != nil)

        let elsewhere = GeoRect(minLatitude: 48.12, maxLatitude: 48.15, minLongitude: 11.55, maxLongitude: 11.60)
        model.visibleRegionChanged(elsewhere, widthPoints: 400)
        let pending = try #require(model.refreshTask)
        await store.waitForCalls(2)
        #expect(model.state.isLoading)

        let nudged = GeoRect(minLatitude: 52.501, maxLatitude: 52.541, minLongitude: 13.381, maxLongitude: 13.431)
        model.visibleRegionChanged(nudged, widthPoints: 400)
        #expect(model.state == loaded)
        await store.release(1)
        await pending.value
        #expect(model.state == loaded)
    }

    // MARK: Zustände

    @Test("Leerer Ausschnitt und Ladefehler")
    func emptyAndFailedStates() async {
        let store = MutableCameraStore(cameras: cameraGrid(count: 5, around: berlin))
        let model = makeModel(cameras: store)
        await show(GeoRect(minLatitude: 48.1, maxLatitude: 48.2, minLongitude: 11.5, maxLongitude: 11.6), on: model)
        #expect(model.state == .empty)

        store.setFailing(true)
        model.reload()
        await model.refreshTask?.value
        #expect(model.state.errorMessage != nil)

        store.setFailing(false)
        await show(viewport, on: model)
        #expect(model.state.value != nil)
    }

    // MARK: Filter

    @Test("Filter wird gespeichert, wirkt auf die Abfrage und lässt sich zurücksetzen")
    func filterPersistence() async {
        let cameras = [
            makeCamera(1, at: berlin, type: .dome),
            makeCamera(2, at: berlin, type: .fixed),
            makeCamera(3, at: berlin, type: .fixed, alpr: .yes),
        ]
        let model = makeModel(cameras: InMemoryCameraStore(cameras: cameras))
        await show(viewport, on: model)

        var filter = model.filter
        filter.excludedTypes = [.dome]
        filter.alprMode = .exclude
        model.filter = filter
        await model.refreshTask?.value
        #expect(defaults.preferences.mapFilter == filter)
        #expect(model.state == .loaded(.cameras([cameras[1]])))

        let restored = MapModel(cameras: InMemoryCameraStore(cameras: cameras), preferences: defaults.preferences, location: FixedLocationProvider(fix: nil))
        #expect(restored.filter == filter)

        model.resetFilter()
        #expect(defaults.preferences.mapFilter == .default)

        defaults.preferences.mapFilter = filter
        defaults.preferences.resetAll()
        restored.reloadPreferences()
        #expect(restored.filter == .default)
    }

    // MARK: Auswahl

    @Test("Auswahl wird nach Packwechsel über die stabile ID neu aufgelöst")
    func selectionResolvesAfterPackChange() async {
        let original = makeCamera(7, at: berlin, type: .fixed)
        let store = MutableCameraStore(cameras: [original])
        let model = makeModel(cameras: store)
        await show(viewport, on: model)
        model.select(original)

        var changed = original
        changed.type = .dome
        store.replace(with: [changed])
        await model.packDidChange()
        await model.refreshTask?.value
        #expect(model.selection == .camera(changed))
        #expect(model.state == .loaded(.cameras([changed])))

        store.replace(with: [])
        await model.packDidChange()
        #expect(model.selection == .missing(original.id))

        model.clearSelection()
        #expect(model.selection == nil)
    }

    @Test("Auswahl per ID: unbekannte ID wird als fehlend markiert")
    func selectByUnknownID() async {
        let model = makeModel(cameras: InMemoryCameraStore(cameras: [makeCamera(1, at: berlin)]))
        await model.select(id: cameraID(1))
        #expect(model.selection == .camera(makeCamera(1, at: berlin)))
        await model.select(id: cameraID(999))
        #expect(model.selection == .missing(cameraID(999)))
    }

    // MARK: Meine Position

    @Test("Primer vor der ersten Standortabfrage, danach Fokus auf den Standort")
    func locationPrimerBeforeFirstRequest() async throws {
        let location = PromptingLocationProvider(grantsAccess: true, fix: fix(at: berlin))
        let model = makeModel(cameras: InMemoryCameraStore(cameras: []), location: location)

        await model.showUserLocation()
        #expect(model.locationPrompt == .primer)
        #expect(location.requestCount == 0)

        await model.confirmLocationPrimer()
        #expect(location.requestCount == 1)
        #expect(model.locationPrompt == nil)
        let focus = try #require(model.focus)
        #expect(focus.rect.contains(berlin))
    }

    @Test("Verweigerter Standort führt zum Einstellungs-Hinweis, ohne Fokus")
    func deniedLocation() async {
        let declining = PromptingLocationProvider(grantsAccess: false, fix: fix(at: berlin))
        let model = makeModel(cameras: InMemoryCameraStore(cameras: []), location: declining)
        await model.showUserLocation()
        await model.confirmLocationPrimer()
        #expect(model.locationPrompt == .denied)
        #expect(model.focus == nil)

        let denied = makeModel(
            cameras: InMemoryCameraStore(cameras: []),
            location: FixedLocationProvider(access: LocationAccess(authorization: .denied, isFullAccuracy: true), fix: nil)
        )
        await denied.showUserLocation()
        #expect(denied.locationPrompt == .denied)
    }

    @Test("Automatischer Fokus nur mit vorhandener Berechtigung und nur einmal")
    func autoFocusRequiresPermission() async {
        let undetermined = PromptingLocationProvider(grantsAccess: true, fix: fix(at: berlin))
        let model = makeModel(cameras: InMemoryCameraStore(cameras: []), location: undetermined)
        await model.focusOnUserIfAuthorized()
        #expect(model.focus == nil)
        #expect(undetermined.requestCount == 0)

        let authorized = makeModel(cameras: InMemoryCameraStore(cameras: []))
        await authorized.focusOnUserIfAuthorized()
        let firstID = authorized.focus?.id
        #expect(firstID != nil)
        await authorized.focusOnUserIfAuthorized()
        #expect(authorized.focus?.id == firstID)
    }
}
