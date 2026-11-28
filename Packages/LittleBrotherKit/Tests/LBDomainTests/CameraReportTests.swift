import Foundation
import Testing
@testable import LBDomain

@Suite("Meldungen: Note-Text und Validierung")
struct CameraReportTests {
    private let now = Date(timeIntervalSince1970: 1_761_700_000)

    private func fix(accuracy: Double = 8, age: TimeInterval = 2, at coordinate: Coordinate = Fixtures.berlin) -> LocationFix {
        LocationFix(coordinate: coordinate, horizontalAccuracy: accuracy, timestamp: now.addingTimeInterval(-age))
    }

    private func osmCamera(version: Int? = 3) -> Camera {
        var camera = Fixtures.camera(1, at: Fixtures.berlin)
        camera.source = CameraSource(kind: .openStreetMap, reference: "node/123456", version: version)
        return camera
    }

    // MARK: Note-Text

    @Test("Fehlende Kamera mit allen Angaben: exakter Text")
    func missingFullText() throws {
        let report = MissingCameraReport(
            position: fix(accuracy: 7.6),
            area: .publicSpace,
            type: .dome,
            mount: .wall,
            directionDegrees: 135,
            description: "  Über dem Eingang,\n blickt auf den Platz.  "
        )
        let draft = try #require(CameraReport.missing(report).noteDraft)
        #expect(draft.text == """
            Fehlende Überwachungskamera (gemeldet über die App LittleBrother).
            Vorschlag: man_made=surveillance, surveillance=public, surveillance:type=camera, camera:type=dome, camera:mount=wall, camera:direction=135
            Beschreibung: Über dem Eingang, blickt auf den Platz.
            Position per GPS, Genauigkeit ca. 8 m.
            #LittleBrother
            """)
        #expect(draft.coordinate == Fixtures.berlin)
    }

    @Test("„Weiß nicht“ lässt Tags weg, leere Beschreibung entfällt")
    func missingMinimalText() throws {
        let draft = try #require(CameraReport.missing(MissingCameraReport(position: fix(accuracy: 0.4))).noteDraft)
        #expect(draft.text == """
            Fehlende Überwachungskamera (gemeldet über die App LittleBrother).
            Vorschlag: man_made=surveillance, surveillance:type=camera
            Position per GPS, Genauigkeit ca. 1 m.
            #LittleBrother
            """)
    }

    @Test("Nur bekannte Tag-Werte; Laterne und „andere“ sind keine Formularwerte")
    func tagValues() {
        #expect(OSMNoteText.cameraTypeTag(.fixed) == "fixed")
        #expect(OSMNoteText.cameraTypeTag(.dome) == "dome")
        #expect(OSMNoteText.cameraTypeTag(.panning) == "panning")
        #expect(OSMNoteText.cameraTypeTag(.unknown) == nil)
        #expect(OSMNoteText.cameraMountTag(.wall) == "wall")
        #expect(OSMNoteText.cameraMountTag(.pole) == "pole")
        #expect(OSMNoteText.cameraMountTag(.ceiling) == "ceiling")
        #expect(OSMNoteText.cameraMountTag(.unknown) == nil)
        #expect(OSMNoteText.cameraMountTag(.streetLamp) == nil)
        #expect(OSMNoteText.cameraMountTag(.other) == nil)

        let report = MissingCameraReport(position: fix(), type: .panning, mount: .unknown, directionDegrees: 360)
        #expect(OSMNoteText.suggestedTags(for: report).map(\.description) == [
            "man_made=surveillance", "surveillance:type=camera", "camera:type=panning", "camera:direction=0",
        ])
    }

    @Test("Problem „existiert nicht mehr“ mit OSM-URL und Version")
    func problemRemovedText() throws {
        let report = CameraProblemReport(camera: osmCamera(), kind: .removed)
        let draft = try #require(CameraReport.problem(report).noteDraft)
        #expect(draft.text == """
            Überwachungskamera existiert nicht mehr (gemeldet über die App LittleBrother).
            OSM-Objekt: https://www.openstreetmap.org/node/123456 (Version 3)
            #LittleBrother
            """)
        #expect(draft.coordinate == Fixtures.berlin)
    }

    @Test("Problem „Angaben falsch“ mit Beschreibung, ohne Version")
    func problemWrongDetailsText() throws {
        let report = CameraProblemReport(camera: osmCamera(version: nil), kind: .wrongDetails, description: "Ist eine Kuppelkamera.")
        let draft = try #require(CameraReport.problem(report).noteDraft)
        #expect(draft.text == """
            Angaben zu einer Überwachungskamera sind falsch (gemeldet über die App LittleBrother).
            OSM-Objekt: https://www.openstreetmap.org/node/123456
            Beschreibung: Ist eine Kuppelkamera.
            #LittleBrother
            """)
    }

    @Test("Koordinaten werden auf sechs Nachkommastellen gerundet")
    func coordinateRounding() throws {
        let precise = Coordinate(latitude: 52.123456789, longitude: 13.987654321)
        let draft = try #require(CameraReport.missing(MissingCameraReport(position: fix(at: precise))).noteDraft)
        #expect(draft.coordinate == Coordinate(latitude: 52.123457, longitude: 13.987654))
    }

    @Test("Längster möglicher Text bleibt unter der Grenze der OSM-API")
    func maximumLengthFitsAPI() throws {
        let description = String(repeating: "ä", count: CameraReportPolicy.maxDescriptionLength)
        let missing = MissingCameraReport(position: fix(accuracy: 25), type: .panning, mount: .ceiling, directionDegrees: 359, description: description)
        let problem = CameraProblemReport(camera: osmCamera(version: 999), kind: .wrongDetails, description: description)
        for report in [CameraReport.missing(missing), .problem(problem)] {
            let draft = try #require(report.noteDraft)
            #expect(draft.text.count < CameraReportPolicy.osmTextLimit)
        }
    }

    // MARK: Validierung

    @Test("Beschreibung über 300 Zeichen ist ungültig; gezählt wird nach Normalisierung")
    func descriptionLimit() {
        let atLimit = String(repeating: "a", count: 300) + "\n\n   "
        #expect(CameraReport.missing(MissingCameraReport(position: fix(), description: atLimit)).isValid)
        let tooLong = String(repeating: "a", count: 301)
        let report = CameraReport.missing(MissingCameraReport(position: fix(), description: tooLong))
        #expect(report.issues == [.descriptionTooLong(length: 301)])
        #expect(report.noteDraft == nil)
    }

    @Test("„Angaben falsch“ verlangt eine Beschreibung, „existiert nicht mehr“ nicht")
    func wrongDetailsNeedsDescription() {
        #expect(CameraReport.problem(CameraProblemReport(camera: osmCamera(), kind: .wrongDetails, description: " \n ")).issues
            == [.descriptionRequired])
        #expect(CameraReport.problem(CameraProblemReport(camera: osmCamera(), kind: .removed)).isValid)
    }

    @Test("Ohne öffentliches OSM-Objekt keine Problemmeldung")
    func problemNeedsOSMObject() {
        var camera = osmCamera()
        camera.source = CameraSource(kind: .community, reference: "x")
        #expect(CameraReport.problem(CameraProblemReport(camera: camera, kind: .removed)).issues == [.noOSMObject])
    }

    @Test("Ungültige Position")
    func invalidPosition() {
        let report = CameraReport.missing(MissingCameraReport(position: fix(at: Coordinate(latitude: 91, longitude: 0))))
        #expect(report.issues == [.invalidPosition])
    }

    @Test("Normalisierung: Steuerzeichen und Umbrüche werden zu einfachen Leerzeichen")
    func normalization() {
        #expect(CameraReportPolicy.normalizedDescription("a\tb\r\nc\u{0007}d   e ") == "a b c d e")
        #expect(CameraReportPolicy.normalizedDescription("\n \n") == "")
        #expect(CameraReportPolicy.normalizedDescription("Straße – Ecke 👀") == "Straße – Ecke 👀")
    }

    @Test("Kompasswerte werden auf ganze Grad in [0, 360) gebracht", arguments: [
        (0.0, 0), (359.6, 0), (135.4, 135), (-10.0, 350), (720.2, 0), (44.5, 45),
    ])
    func directionNormalization(input: Double, expected: Int) {
        #expect(CameraReportPolicy.normalizedDirection(input) == expected)
    }

    @Test("Nicht endliche Kompasswerte werden verworfen")
    func directionNotFinite() {
        #expect(CameraReportPolicy.normalizedDirection(.nan) == nil)
        #expect(CameraReportPolicy.normalizedDirection(.infinity) == nil)
    }

    // MARK: Fix-Prüfung

    @Test("Fix: höchstens 25 m ungenau, jünger als 30 s")
    func fixAssessment() {
        #expect(CameraReportPolicy.assess(fix(accuracy: 25, age: 29), now: now) == .usable)
        #expect(CameraReportPolicy.assess(fix(accuracy: 25.1), now: now) == .tooInaccurate(accuracy: 25.1, required: 25))
        #expect(CameraReportPolicy.assess(fix(age: 30), now: now) == .stale)
        #expect(CameraReportPolicy.assess(fix(age: -6), now: now) == .inFuture)
        #expect(CameraReportPolicy.assess(fix(age: -4), now: now) == .usable)
        #expect(CameraReportPolicy.assess(fix(accuracy: -1), now: now) == .invalid)
        #expect(CameraReportPolicy.assess(fix(at: Coordinate(latitude: .nan, longitude: 0)), now: now) == .invalid)
    }

    @Test("OSM-Verweis: nur node/way/relation mit Nummer wird zum Link")
    func sourceReferenceIsValidated() {
        func url(_ reference: String) -> URL? {
            CameraSource(kind: .openStreetMap, reference: reference).publicURL
        }
        #expect(url("node/123456")?.absoluteString == "https://www.openstreetmap.org/node/123456")
        #expect(url("way/1")?.absoluteString == "https://www.openstreetmap.org/way/1")
        #expect(url("relation/42") != nil)
        #expect(url("node/0") == nil)
        #expect(url("node/12a") == nil)
        #expect(url("user/evil") == nil)
        #expect(url("node/1?redirect=https://example.com") == nil)
        #expect(url("../node/1") == nil)
        #expect(CameraSource(kind: .community, reference: "node/1").publicURL == nil)
    }
}
