import Foundation
import LBDomain

/// `CameraQuerying` ohne Datenbank – für Previews, UI-Tests und Unit-Tests.
public struct InMemoryCameraStore: CameraQuerying {
    public let cameras: [Camera]

    public init(cameras: [Camera]) {
        self.cameras = cameras
    }

    public func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        Array(cameras.lazy.filter { rect.contains($0.coordinate) && filter.matches($0) }.prefix(max(0, limit)))
    }

    public func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        cameras.lazy.filter { rect.contains($0.coordinate) && filter.matches($0) }.count
    }

    public func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws
        -> [CameraAggregate]
    {
        guard cellSizeDegrees > 0 else { return [] }
        var cells: [String: (latSum: Double, lonSum: Double, count: Int, x: Int, y: Int)] = [:]
        for camera in cameras where rect.contains(camera.coordinate) && filter.matches(camera) {
            let y = Int((camera.coordinate.latitude / cellSizeDegrees).rounded(.down))
            let x = Int((camera.coordinate.longitude / cellSizeDegrees).rounded(.down))
            let key = "\(x):\(y)"
            var cell = cells[key] ?? (0, 0, 0, x, y)
            cell.latSum += camera.coordinate.latitude
            cell.lonSum += camera.coordinate.longitude
            cell.count += 1
            cells[key] = cell
        }
        return cells.map { key, cell in
            CameraAggregate(
                id: key,
                coordinate: Coordinate(
                    latitude: cell.latSum / Double(cell.count),
                    longitude: cell.lonSum / Double(cell.count)
                ),
                count: cell.count,
                bounds: GeoRect(
                    minLatitude: Double(cell.y) * cellSizeDegrees,
                    maxLatitude: Double(cell.y + 1) * cellSizeDegrees,
                    minLongitude: Double(cell.x) * cellSizeDegrees,
                    maxLongitude: Double(cell.x + 1) * cellSizeDegrees
                )
            )
        }
        .sorted { $0.id < $1.id }
    }

    public func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        let sorted = cameras
            .filter(filter.matches)
            .map { CameraDistance(camera: $0, distanceMeters: GeoMath.distance(center, $0.coordinate)) }
            .filter { $0.distanceMeters <= radiusMeters }
            .sorted { $0.distanceMeters < $1.distanceMeters }
        return Array(sorted.prefix(max(0, limit)))
    }

    public func camera(id: CameraID) async throws -> Camera? {
        cameras.first { $0.id == id }
    }
}

extension InMemoryCameraStore {
    /// Synthetische Beispielkameras rund um Berlin-Mitte für Previews und UI-Tests.
    /// Kamera 6 (Index 5, Zone „Öffentlicher Raum“) liegt fiktiv nahe einem Blitzer (`hintPolicy`).
    public static let preview: InMemoryCameraStore = {
        let base = Coordinate(latitude: 52.5200, longitude: 13.4050)
        let types: [CameraType] = [.dome, .fixed, .panning, .unknown]
        let zones: [SurveillanceZone] = [.town, .traffic, .shop, .parking, .building]
        var cameras: [Camera] = []
        for index in 0..<60 {
            let ring = Double(index % 12) * 0.0009
            let angle = Double(index) * 0.53
            let coordinate = Coordinate(
                latitude: base.latitude + ring * cos(angle),
                longitude: base.longitude + ring * 1.6 * sin(angle)
            )
            let uuid = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1))!
            cameras.append(
                Camera(
                    id: CameraID(rawValue: uuid),
                    coordinate: coordinate,
                    status: .imported,
                    type: types[index % types.count],
                    mount: index.isMultiple(of: 3) ? .pole : .wall,
                    zone: zones[index % zones.count],
                    area: index.isMultiple(of: 4) ? .outdoor : .public,
                    directionDegrees: index.isMultiple(of: 2) ? Double((index * 37) % 360) : nil,
                    alpr: index.isMultiple(of: 11) ? .yes : .unknown,
                    source: CameraSource(kind: .openStreetMap, reference: "node/\(900_000 + index)", version: 2),
                    hintPolicy: index == 5 ? .suppressedNearEnforcement : .allowed
                )
            )
        }
        return InMemoryCameraStore(cameras: cameras)
    }()
}
