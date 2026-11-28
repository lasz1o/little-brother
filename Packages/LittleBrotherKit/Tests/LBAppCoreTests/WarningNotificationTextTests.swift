import Foundation
import LBDomain
import Testing
@testable import LBAppCore

/// Mitteilungstexte. Im Testlauf gibt es keinen App-Katalog; die Texte erscheinen in der
/// deutschen Quellform.
@Suite("Mitteilungstexte")
struct WarningNotificationTextTests {
    private let camera = WarningFixtures.camera(1, at: WarningFixtures.origin)

    private func alert(distances: [Double]) -> WarningAlert {
        WarningAlert(
            hits: distances.enumerated().map { index, distance in
                WarningHit(camera: WarningFixtures.camera(index + 1, at: WarningFixtures.origin), distanceMeters: distance)
            },
            createdAt: WarningFixtures.start
        )
    }

    @Test("Entfernung auf 10 m gerundet, mindestens 10 m", arguments: [
        (0.0, 10), (4.0, 10), (14.9, 10), (15.0, 20), (83.0, 80), (126.0, 130),
    ])
    func rounding(meters: Double, expected: Int) {
        #expect(WarningNotificationText.roundedMeters(meters) == expected)
    }

    @Test("Titel: eine Kamera mit gerundeter Entfernung, mehrere mit Anzahl und nächster")
    func titles() {
        #expect(WarningNotificationText.title(for: alert(distances: [83])) == "Bekannte Kamera in ca. 80 m")
        #expect(WarningNotificationText.title(for: alert(distances: [42, 90, 120])) == "3 Kameras, nächste in ca. 40 m")
    }

    @Test("Details nennen nur die Bauform")
    func details() {
        #expect(WarningNotificationText.details(for: alert(distances: [50])) == "Kuppelkamera")
        #expect(WarningNotificationText.details(for: alert(distances: [50, 70])) == "Nächste: Kuppelkamera")
        #expect(WarningNotificationText.details(for: WarningAlert(hits: [], createdAt: WarningFixtures.start)).isEmpty)
    }

    /// Sperrbildschirm ohne Ort, Adresse, Koordinaten, Kamera-ID oder OSM-Verweis.
    @Test("Kein Ort, keine Koordinate, keine Kennung in Titel oder Details")
    func noLocationData() {
        let alert = alert(distances: [42, 90])
        let texts = [WarningNotificationText.title(for: alert), WarningNotificationText.details(for: alert)]
        for text in texts {
            #expect(!text.contains("52."), "Koordinate in „\(text)“")
            #expect(!text.contains("13."), "Koordinate in „\(text)“")
            #expect(!text.contains("node/"), "OSM-Verweis in „\(text)“")
            #expect(!text.lowercased().contains(camera.id.description.lowercased()), "Kamera-ID in „\(text)“")
        }
    }

    @Test("Bereichshinweis: Titel ohne Anzahl, Anzahl im Text, nie eine Entfernung")
    func areaTexts() {
        #expect(WarningNotificationText.areaTitle(cameraCount: 1) == "Bekannte Kamera in der Nähe")
        #expect(WarningNotificationText.areaTitle(cameraCount: 7) == "Bekannte Kameras in der Nähe")
        #expect(WarningNotificationText.areaBody(cameraCount: 1) == "Hinweis im Hintergrund, ohne genaue Entfernung.")
        #expect(
            WarningNotificationText.areaBody(cameraCount: 7)
                == "Etwa 7 im Umkreis – Hinweis im Hintergrund, ohne genaue Entfernung."
        )
    }

    @Test("Bauformen", arguments: [
        (CameraType.unknown, "Kamera, Bauform unbekannt"),
        (.fixed, "Feste Kamera"),
        (.dome, "Kuppelkamera"),
        (.panning, "Schwenkkamera"),
    ])
    func typeNames(type: CameraType, expected: String) {
        #expect(WarningNotificationText.cameraTypeName(type) == expected)
    }
}
