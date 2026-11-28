import CoreLocation
import LBAppCore

/// Kompass für die Blickrichtung einer Meldung. Eigener `CLLocationManager`, damit Hinweise und
/// Karte unberührt bleiben; Werte werden nur angezeigt bzw. auf Wunsch übernommen, nie gespeichert.
@MainActor
final class CompassService: NSObject, CompassProviding {
    private let manager = CLLocationManager()
    private var continuations: [UUID: AsyncStream<CompassHeading>.Continuation] = [:]

    override init() {
        super.init()
        manager.delegate = self
        manager.headingFilter = 1
        manager.headingOrientation = .portrait
    }

    var isCompassAvailable: Bool { CLLocationManager.headingAvailable() }

    func headings() -> AsyncStream<CompassHeading> {
        let (stream, continuation) = AsyncStream.makeStream(of: CompassHeading.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.remove(id) }
        }
        manager.startUpdatingHeading()
        return stream
    }

    private func remove(_ id: UUID) {
        continuations[id] = nil
        if continuations.isEmpty { manager.stopUpdatingHeading() }
    }

    fileprivate func publish(_ heading: CompassHeading) {
        for continuation in continuations.values { continuation.yield(heading) }
    }
}

extension CompassService: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // Geografisch Nord, sobald iOS ihn kennt (OSM-Konvention); sonst magnetisch.
        let degrees = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        let accuracy = newHeading.headingAccuracy >= 0 ? newHeading.headingAccuracy : nil
        let heading = CompassHeading(degrees: degrees, accuracy: accuracy)
        Task { @MainActor in self.publish(heading) }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        true
    }
}
