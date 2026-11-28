import Foundation
import LBAppCore
import LBData
import LBDomain

// Hilfen für SwiftUI-Previews (Inhalt, Leer- und Fehlerzustände) und UI-Tests mit synthetischen Daten.

nonisolated extension InMemoryCameraStore {
    /// 4.000 deterministisch verteilte Beispielkameras um Berlin (ca. 50 × 50 km) – genug, damit
    /// die Karte bei weitem Zoom aggregiert (`-LBFixtureMode -LBFixtureDense`).
    static let denseFixture: InMemoryCameraStore = {
        var generator = SplitMix64(seed: 0x4C42)
        let types: [CameraType] = [.dome, .fixed, .panning, .unknown]
        let zones: [SurveillanceZone] = [.town, .traffic, .shop, .parking, .building]
        let cameras = (0..<4_000).map { index in
            let latitude = 52.30 + 0.45 * generator.nextUnit()
            let longitude = 13.05 + 0.75 * generator.nextUnit()
            let uuid = UUID(uuidString: String(format: "00000000-0000-4000-9000-%012d", index + 1)) ?? UUID()
            return Camera(
                id: CameraID(rawValue: uuid),
                coordinate: Coordinate(latitude: latitude, longitude: longitude),
                status: .imported,
                type: types[index % types.count],
                mount: .pole,
                zone: zones[index % zones.count],
                area: .public,
                alpr: index.isMultiple(of: 13) ? .yes : .unknown,
                source: CameraSource(kind: .openStreetMap, reference: "node/\(800_000 + index)", version: 1)
            )
        }
        return InMemoryCameraStore(cameras: cameras)
    }()
}

/// Kleiner deterministischer Zufallsgenerator für reproduzierbare Beispieldaten.
nonisolated private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Gleichverteilt in [0, 1).
    mutating func nextUnit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

extension NearbyModel {
    static func preview(
        cameras: any CameraQuerying = InMemoryCameraStore.preview,
        location: any LocationAccessProviding
    ) -> NearbyModel {
        let defaults = UserDefaults(suiteName: "lb.preview.nearby") ?? .standard
        defaults.removePersistentDomain(forName: "lb.preview.nearby")
        return NearbyModel(
            cameras: cameras,
            preferences: PreferencesStore(defaults: defaults),
            location: location,
            mapCenter: { nil }
        )
    }
}

extension LocationFix {
    static var previewBerlin: LocationFix {
        LocationFix(coordinate: Coordinate(latitude: 52.5200, longitude: 13.4050), horizontalAccuracy: 10, timestamp: Date())
    }
}

/// Kamera-Store, dessen Abfragen immer fehlschlagen (Fehler-Previews).
struct UnavailablePreviewStore: CameraQuerying {
    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        throw PackError.noActivePack
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        throw PackError.noActivePack
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        throw PackError.noActivePack
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        throw PackError.noActivePack
    }

    func camera(id: CameraID) async throws -> Camera? {
        throw PackError.noActivePack
    }
}
