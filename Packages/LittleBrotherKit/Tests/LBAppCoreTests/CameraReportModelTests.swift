import Foundation
import LBData
import LBDomain
import Testing
@testable import LBAppCore

/// Standort und Kompass, die der Test Schritt für Schritt vorgibt.
@MainActor
final class ScriptedReportLocation: ReportLocationProviding, CompassProviding {
    var access: LocationAccess
    var isCompassAvailable = true
    private(set) var updateContinuation: AsyncStream<LiveLocationUpdate>.Continuation?
    private(set) var headingContinuation: AsyncStream<CompassHeading>.Continuation?
    private(set) var reportUpdateCalls = 0

    init(access: LocationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: true)) {
        self.access = access
    }

    func requestWhenInUse() async -> LocationAccess {
        if access.authorization == .notDetermined {
            access = LocationAccess(authorization: .whenInUse, isFullAccuracy: true)
        }
        return access
    }

    func currentFix(timeout: Duration) async -> LocationFix? { nil }

    func reportUpdates() -> AsyncStream<LiveLocationUpdate> {
        reportUpdateCalls += 1
        let (stream, continuation) = AsyncStream.makeStream(of: LiveLocationUpdate.self)
        updateContinuation = continuation
        return stream
    }

    func headings() -> AsyncStream<CompassHeading> {
        let (stream, continuation) = AsyncStream.makeStream(of: CompassHeading.self)
        headingContinuation = continuation
        return stream
    }
}

@MainActor
@Suite("Meldeablauf (CameraReportModel)")
struct CameraReportModelTests {
    let defaults = TestDefaults()
    let clock = ModelTestClock()
    let location = ScriptedReportLocation()

    private func makeModel(
        _ mode: CameraReportModel.Mode = .missing,
        cameras: [Camera] = [],
        submitter: any OSMNoteSubmitting = PreviewNoteSubmitter(delay: .zero),
        limit: Int = CameraReportPolicy.maxReportsPerDay,
        takingLongAfter: Duration = .seconds(60)
    ) -> CameraReportModel {
        CameraReportModel(
            mode: mode,
            platform: CameraReportPlatform(
                location: location,
                compass: location,
                cameras: InMemoryCameraStore(cameras: cameras),
                submitter: submitter,
                quota: quota(limit: limit),
                apiHost: "api.example.test",
                clock: clock
            ),
            takingLongAfter: takingLongAfter
        )
    }

    private func quota(limit: Int = CameraReportPolicy.maxReportsPerDay) -> ReportQuotaStore {
        ReportQuotaStore(defaults: defaults.defaults, calendar: Calendar(identifier: .gregorian), limit: limit)
    }

    private func fix(accuracy: Double, age: TimeInterval = 1, at coordinate: Coordinate = berlin) -> LocationFix {
        LocationFix(coordinate: coordinate, horizontalAccuracy: accuracy, timestamp: clock.now.addingTimeInterval(-age))
    }

    /// Wartet, bis `condition` erfüllt ist (Updates laufen in einem Task des Modells).
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func locate(_ model: CameraReportModel, accuracy: Double = 8) async {
        model.start()
        location.updateContinuation?.yield(LiveLocationUpdate(fix: fix(accuracy: accuracy)))
        await eventually { model.step != .position }
    }

    // MARK: Position

    @Test("Wartet auf einen genauen, frischen Fix; ungenaue und alte Fixes zählen nicht")
    func waitsForPreciseFix() async {
        let model = makeModel()
        model.start()
        #expect(model.position == .waiting(accuracy: nil, isTakingLong: false))

        location.updateContinuation?.yield(LiveLocationUpdate(fix: fix(accuracy: 60)))
        await eventually { model.position != .waiting(accuracy: nil, isTakingLong: false) }
        #expect(model.position == .waiting(accuracy: 60, isTakingLong: false))

        location.updateContinuation?.yield(LiveLocationUpdate(fix: fix(accuracy: 5, age: 45)))
        location.updateContinuation?.yield(LiveLocationUpdate(fix: fix(accuracy: 12)))
        await eventually { model.step == .form }
        #expect(model.acquiredFix?.horizontalAccuracy == 12)
        #expect(model.step == .form)
    }

    @Test("Nach einer Weile ohne brauchbaren Fix: Hinweis „ins Freie gehen“")
    func takingLong() async {
        let model = makeModel(takingLongAfter: .milliseconds(20))
        model.start()
        await eventually { model.position == .waiting(accuracy: nil, isTakingLong: true) }
        #expect(model.position == .waiting(accuracy: nil, isTakingLong: true))
        model.stop()
    }

    @Test("Ohne Entscheidung erst erklären, dann fragen; verweigert → Hinweis")
    func permission() async {
        location.access = LocationAccess(authorization: .notDetermined, isFullAccuracy: true)
        let model = makeModel()
        model.start()
        #expect(model.position == .needsPermission)
        #expect(location.reportUpdateCalls == 0, "Keine Standortabfrage vor der Erklärung")

        await model.requestLocationAccess()
        #expect(model.position == .waiting(accuracy: nil, isTakingLong: false))

        location.access = LocationAccess(authorization: .denied, isFullAccuracy: true)
        let denied = makeModel()
        denied.start()
        #expect(denied.position == .denied)
    }

    @Test("Nur ungefährer Standort → eigener Hinweis")
    func approximateOnly() async {
        location.access = LocationAccess(authorization: .whenInUse, isFullAccuracy: false)
        let model = makeModel()
        model.start()
        location.updateContinuation?.yield(LiveLocationUpdate(fix: fix(accuracy: 1_500), conditions: .accuracyLimited))
        await eventually { model.position == .approximateOnly }
        #expect(model.position == .approximateOnly)
    }

    @Test("Berechtigung während der Ortung entzogen")
    func revokedWhileLocating() async {
        let model = makeModel()
        model.start()
        location.updateContinuation?.yield(LiveLocationUpdate(fix: nil, conditions: .authorizationDenied))
        await eventually { model.position == .denied }
        #expect(model.position == .denied)
    }

    // MARK: Duplikate

    @Test("Bekannte Kamera innerhalb von 15 m: „Ist es diese?“")
    func duplicateCheck() async {
        let near = makeCamera(1, at: Fixtures.offset(berlin, north: 10))
        let far = makeCamera(2, at: Fixtures.offset(berlin, north: 40))
        let model = makeModel(cameras: [near, far])
        await locate(model)
        guard case .duplicateCheck(let candidates) = model.step else {
            Issue.record("Erwartet duplicateCheck, erhalten \(model.step)")
            return
        }
        #expect(candidates.map(\.camera.id) == [near.id])

        model.confirmDuplicate()
        #expect(model.step == .alreadyKnown)
    }

    @Test("„Nein, eine andere“ führt zum Formular")
    func duplicateRejected() async {
        let model = makeModel(cameras: [makeCamera(1, at: Fixtures.offset(berlin, east: 5))])
        await locate(model)
        model.rejectDuplicate()
        #expect(model.step == .form)
    }

    // MARK: Formular, Vorschau, Versand

    @Test("Ganzer Ablauf „Kamera fehlt?“: Vorschau zeigt exakten Text, Senden erst nach Einwilligung")
    func missingFlow() async throws {
        let submitter = PreviewNoteSubmitter(delay: .zero)
        let model = makeModel(submitter: submitter)
        await locate(model, accuracy: 7.6)
        model.cameraType = .dome
        model.mount = .wall
        model.startCompass()
        location.headingContinuation?.yield(CompassHeading(degrees: 134.6, accuracy: 5))
        await eventually { model.liveHeading != nil }
        model.captureDirection()
        #expect(model.directionDegrees == 135)
        #expect(!model.isCompassActive)
        model.descriptionText = "Über dem Eingang"

        model.showPreview()
        #expect(model.step == .preview)
        let draft = try #require(model.noteDraft)
        #expect(draft.text.contains("camera:type=dome, camera:mount=wall, camera:direction=135"))
        #expect(draft.text.contains("Genauigkeit ca. 8 m"))

        #expect(!model.canSend)
        await model.send()
        #expect(await submitter.submitted.isEmpty, "Ohne Einwilligung wird nichts gesendet")

        model.hasConsented = true
        #expect(model.canSend)
        await model.send()
        guard case .sent(let receipt) = model.step else {
            Issue.record("Erwartet sent, erhalten \(model.step)")
            return
        }
        #expect(receipt.id == 4711)
        #expect(await submitter.submitted == [draft])
        #expect(model.remainingReportsToday == CameraReportPolicy.maxReportsPerDay - 1)
    }

    @Test("Offline: Fehler mit Eingaben erhalten; erneut versuchen sendet")
    func retryAfterFailure() async {
        let submitter = PreviewNoteSubmitter(failures: [.offline], delay: .zero)
        let model = makeModel(.problem(makeCamera(1, at: berlin)), submitter: submitter)
        model.problemKind = .wrongDetails
        model.descriptionText = "Ist eine Kuppelkamera"
        model.showPreview()
        model.hasConsented = true

        await model.send()
        #expect(model.failure == .submission(.offline))
        #expect(model.step == .preview)
        #expect(model.descriptionText == "Ist eine Kuppelkamera")
        #expect(model.hasConsented)
        #expect(model.remainingReportsToday == CameraReportPolicy.maxReportsPerDay, "Fehlversuche zählen nicht")

        await model.send()
        #expect(model.failure == nil)
        guard case .sent = model.step else {
            Issue.record("Erwartet sent")
            return
        }
    }

    @Test("Problemmeldung startet im Formular; „Angaben falsch“ braucht eine Beschreibung")
    func problemValidation() {
        let model = makeModel(.problem(makeCamera(1, at: berlin)))
        #expect(model.step == .form)
        model.problemKind = .wrongDetails
        #expect(!model.canShowPreview)
        #expect(model.issues == [.descriptionRequired])
        model.showPreview()
        #expect(model.step == .form)

        model.descriptionText = String(repeating: "x", count: 301)
        #expect(model.issues == [.descriptionTooLong(length: 301)])
        model.descriptionText = "Falsche Richtung"
        #expect(model.canShowPreview)
    }

    @Test("Zurück zum Formular hebt die Einwilligung auf")
    func editResetsConsent() {
        let model = makeModel(.problem(makeCamera(1, at: berlin)))
        model.showPreview()
        model.hasConsented = true
        model.editForm()
        #expect(model.step == .form)
        #expect(!model.hasConsented)
    }

    @Test("Spam-Bremse: höchstens N Meldungen pro Kalendertag")
    func dailyLimit() async {
        let submitter = PreviewNoteSubmitter(delay: .zero)
        let first = makeModel(.problem(makeCamera(1, at: berlin)), submitter: submitter, limit: 1)
        first.showPreview()
        first.hasConsented = true
        await first.send()
        #expect(first.remainingReportsToday == 0)

        let second = makeModel(.problem(makeCamera(2, at: berlin)), submitter: submitter, limit: 1)
        second.showPreview()
        #expect(second.failure == .dailyLimitReached)
        second.hasConsented = true
        #expect(!second.canSend)
        await second.send()
        #expect(second.step == .preview)
        #expect(await submitter.submitted.count == 1)

        clock.advance(by: 24 * 60 * 60)
        #expect(second.remainingReportsToday == 1)
    }

    @Test("Quota speichert nur Tag und Anzahl")
    func quotaStorage() {
        let store = quota(limit: 3)
        store.recordSubmission(now: clock.now)
        store.recordSubmission(now: clock.now)
        #expect(store.remaining(now: clock.now) == 1)
        let keys = defaults.defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("lb.") }
        #expect(keys == ["lb.reports.quota.v1"])
        let stored = String(data: defaults.defaults.data(forKey: "lb.reports.quota.v1") ?? Data(), encoding: .utf8) ?? ""
        #expect(stored.contains("\"count\":2"))
        #expect(!stored.contains("52."), "Keine Positionen")
    }

    @Test("Position neu bestimmen behält die Formularangaben")
    func relocateKeepsForm() async {
        let model = makeModel()
        await locate(model)
        model.cameraType = .panning
        model.descriptionText = "Am Mast"
        model.relocate()
        #expect(model.step == .position)
        location.updateContinuation?.yield(LiveLocationUpdate(fix: fix(accuracy: 4)))
        await eventually { model.step == .form }
        #expect(model.cameraType == .panning)
        #expect(model.descriptionText == "Am Mast")
        #expect(model.acquiredFix?.horizontalAccuracy == 4)
    }
}

private enum Fixtures {
    static func offset(_ origin: Coordinate, north: Double = 0, east: Double = 0) -> Coordinate {
        let latitude = origin.latitude + north / GeoMath.metersPerDegreeLatitude
        let longitude = origin.longitude + east / (GeoMath.metersPerDegreeLatitude * cos(origin.latitude * .pi / 180))
        return Coordinate(latitude: latitude, longitude: longitude)
    }
}
