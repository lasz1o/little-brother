import Foundation
import LBDomain
import Observation

/// Kameradetail und Kurzinfo: Laden per stabiler ID, ungefähre Entfernung zum aktuellen Standort.
@MainActor
@Observable
public final class CameraDetailModel {
    public enum State: Equatable, Sendable {
        case loading
        case loaded(Camera)
        /// ID im aktiven Datenstand unbekannt (z. B. nach Update entfernt oder ungültiger Link).
        case notFound
        case failed(String)
    }

    public let cameraID: CameraID
    public private(set) var state: State
    /// Entfernung zum aktuellen Standort; nur mit erteilter Berechtigung, nie gespeichert.
    public private(set) var distanceMeters: Double?

    @ObservationIgnored private let cameras: any CameraQuerying
    @ObservationIgnored private let location: any LocationAccessProviding

    public init(cameraID: CameraID, cameras: any CameraQuerying, location: any LocationAccessProviding) {
        self.cameraID = cameraID
        self.cameras = cameras
        self.location = location
        self.state = .loading
    }

    /// Mit bereits bekannter Kamera (Kurzinfo aus der Karte); `load()` aktualisiert trotzdem.
    public init(camera: Camera, cameras: any CameraQuerying, location: any LocationAccessProviding) {
        self.cameraID = camera.id
        self.cameras = cameras
        self.location = location
        self.state = .loaded(camera)
    }

    public var camera: Camera? {
        if case .loaded(let camera) = state { camera } else { nil }
    }

    public func load() async {
        if camera == nil { state = .loading }
        do {
            guard let camera = try await cameras.camera(id: cameraID) else {
                state = .notFound
                distanceMeters = nil
                return
            }
            state = .loaded(camera)
            await updateDistance(to: camera)
        } catch {
            // Abbruch oder Fehler beim Neuladen: bereits gezeigte Daten bleiben sichtbar.
            guard !(error is CancellationError), camera == nil else { return }
            state = .failed(String(localized: "Kameradaten konnten nicht geladen werden."))
        }
    }

    private func updateDistance(to camera: Camera) async {
        guard location.access.authorization.allowsForegroundUse else {
            distanceMeters = nil
            return
        }
        // Nur mit genauem Fix: Bei „Ungefährer Standort“ (± mehrere Kilometer) wäre die Entfernung
        // irreführend.
        guard let fix = await location.currentFix(timeout: .seconds(5)),
              location.access.isFullAccuracy,
              fix.horizontalAccuracy <= NearbyModel.preciseReferenceMeters
        else {
            distanceMeters = nil
            return
        }
        distanceMeters = GeoMath.distance(fix.coordinate, camera.coordinate)
    }
}
