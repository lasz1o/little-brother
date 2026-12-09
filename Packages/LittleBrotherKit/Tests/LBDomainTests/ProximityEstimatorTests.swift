import Foundation
import Testing
@testable import LBDomain

@Suite("Kamerabrillen: RSSI-Näheschätzung")
struct ProximityEstimatorTests {
    private let start = Date(timeIntervalSince1970: 1_764_000_000)

    @Test("Ungültige RSSI-Werte (127, positiv, unter -90) werden verworfen")
    func invalidRSSIDiscarded() {
        var estimator = ProximityEstimator()
        #expect(estimator.record(rssi: 127, at: start) == nil)
        #expect(estimator.record(rssi: 5, at: start.addingTimeInterval(1)) == nil)
        #expect(estimator.record(rssi: -91, at: start.addingTimeInterval(2)) == nil)
        #expect(estimator.smoothedRSSI == nil)
        #expect(estimator.maxObservedRSSI == nil)
    }

    @Test("Gleitender Median über 10 Sekunden glättet einzelne Ausreißer")
    func medianSmoothsSingleOutlier() {
        var estimator = ProximityEstimator()
        _ = estimator.record(rssi: -68, at: start)
        _ = estimator.record(rssi: -69, at: start.addingTimeInterval(1))
        _ = estimator.record(rssi: -88, at: start.addingTimeInterval(2)) // Ausreißer durch Abschattung
        _ = estimator.record(rssi: -67, at: start.addingTimeInterval(3))
        let band = estimator.record(rssi: -70, at: start.addingTimeInterval(4))

        #expect(estimator.smoothedRSSI == -69)
        #expect(band == .medium)
        #expect(estimator.maxObservedRSSI == -67)
    }

    @Test("Alte Messwerte außerhalb des 10-Sekunden-Fensters fallen heraus")
    func oldSamplesExpire() {
        var estimator = ProximityEstimator()
        _ = estimator.record(rssi: -55, at: start)
        #expect(estimator.currentBand == .near)

        // Nach 15 Sekunden zählt nur noch das neue Fenster.
        let later = start.addingTimeInterval(15)
        let band = estimator.record(rssi: -82, at: later)
        #expect(estimator.smoothedRSSI == -82)
        #expect(band == .far)
    }

    @Test("Hysterese von 3 dB verhindert Hin-und-Her-Springen an Schwellen")
    func hysteresisPreventsFlickering() {
        var estimator = ProximityEstimator()
        // Erster Wert ordnet direkt zu: -63 -> mittel.
        #expect(estimator.record(rssi: -63, at: start) == .medium)

        // Innerhalb der Hysterese (-62..<-59) bleibt mittel.
        _ = estimator.record(rssi: -61, at: start.addingTimeInterval(12))
        _ = estimator.record(rssi: -61, at: start.addingTimeInterval(13))
        #expect(estimator.currentBand == .medium)

        // Ab >= -59 wechselt es auf nah.
        #expect(estimator.record(rssi: -58, at: start.addingTimeInterval(25)) == .near)
        #expect(estimator.record(rssi: -58, at: start.addingTimeInterval(26)) == .near)

        // Leichtes Absinken (-64, über -65) hält nah.
        #expect(estimator.record(rssi: -64, at: start.addingTimeInterval(40)) == .near)

        // Erst unter -65 wechselt es zurück zu mittel.
        #expect(estimator.record(rssi: -66, at: start.addingTimeInterval(55)) == .medium)

        // Innerhalb Hysterese bei mittel/-75 (-77) hält mittel.
        #expect(estimator.record(rssi: -77, at: start.addingTimeInterval(70)) == .medium)

        // Unter -78 wechselt es zu fern.
        #expect(estimator.record(rssi: -79, at: start.addingTimeInterval(85)) == .far)

        // Wieder stärker auf -73 (innerhalb Hysterese < -72) hält fern.
        #expect(estimator.record(rssi: -73, at: start.addingTimeInterval(100)) == .far)

        // Ab >= -72 zurück auf mittel.
        #expect(estimator.record(rssi: -71, at: start.addingTimeInterval(115)) == .medium)
    }
}
