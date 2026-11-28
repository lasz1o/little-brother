import Foundation

/// WGS84-Koordinate in Grad.
public struct Coordinate: Hashable, Sendable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite
            && (-90.0...90.0).contains(latitude)
            && (-180.0...180.0).contains(longitude)
    }
}

/// Achsenparalleles Rechteck in Grad. `minLongitude > maxLongitude` bedeutet,
/// dass das Rechteck den 180. Längengrad überquert.
public struct GeoRect: Hashable, Sendable {
    public var minLatitude: Double
    public var maxLatitude: Double
    public var minLongitude: Double
    public var maxLongitude: Double

    public init(minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.maxLatitude = maxLatitude
        self.minLongitude = minLongitude
        self.maxLongitude = maxLongitude
    }

    public var crossesAntimeridian: Bool { minLongitude > maxLongitude }

    /// Zerlegt ein den 180. Längengrad überquerendes Rechteck in zwei normale Teile.
    public var normalizedParts: [GeoRect] {
        guard crossesAntimeridian else { return [self] }
        return [
            GeoRect(minLatitude: minLatitude, maxLatitude: maxLatitude, minLongitude: minLongitude, maxLongitude: 180),
            GeoRect(minLatitude: minLatitude, maxLatitude: maxLatitude, minLongitude: -180, maxLongitude: maxLongitude),
        ]
    }

    public func contains(_ coordinate: Coordinate) -> Bool {
        guard (minLatitude...maxLatitude).contains(coordinate.latitude) else { return false }
        if crossesAntimeridian {
            return coordinate.longitude >= minLongitude || coordinate.longitude <= maxLongitude
        }
        return (minLongitude...maxLongitude).contains(coordinate.longitude)
    }

    public var center: Coordinate {
        let latitude = (minLatitude + maxLatitude) / 2
        guard crossesAntimeridian else {
            return Coordinate(latitude: latitude, longitude: (minLongitude + maxLongitude) / 2)
        }
        var longitude = (minLongitude + maxLongitude + 360) / 2
        if longitude > 180 { longitude -= 360 }
        return Coordinate(latitude: latitude, longitude: longitude)
    }

    public var latitudeSpan: Double { maxLatitude - minLatitude }

    public var longitudeSpan: Double {
        crossesAntimeridian ? (180 - minLongitude) + (maxLongitude + 180) : maxLongitude - minLongitude
    }
}

public enum GeoMath {
    /// Mittlerer Erdradius (IUGG) in Metern.
    public static let earthRadiusMeters = 6_371_008.8
    public static let metersPerDegreeLatitude = earthRadiusMeters * .pi / 180

    /// Großkreisdistanz (Haversine) in Metern.
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusMeters * asin(min(1, sqrt(h)))
    }

    /// Rechteck, das alle Punkte im Abstand `radiusMeters` um `center` sicher enthält.
    public static func boundingRect(around center: Coordinate, radiusMeters: Double) -> GeoRect {
        let radius = max(0, radiusMeters)
        let dLat = radius / metersPerDegreeLatitude
        let minLat = max(-90, center.latitude - dLat)
        let maxLat = min(90, center.latitude + dLat)
        // Nahe den Polen deckt das Rechteck alle Längengrade ab.
        let maxAbsLat = max(abs(minLat), abs(maxLat))
        guard maxAbsLat < 89.9 else {
            return GeoRect(minLatitude: minLat, maxLatitude: maxLat, minLongitude: -180, maxLongitude: 180)
        }
        let dLon = dLat / cos(maxAbsLat * .pi / 180)
        guard dLon < 180 else {
            return GeoRect(minLatitude: minLat, maxLatitude: maxLat, minLongitude: -180, maxLongitude: 180)
        }
        var minLon = center.longitude - dLon
        var maxLon = center.longitude + dLon
        if minLon < -180 { minLon += 360 }
        if maxLon > 180 { maxLon -= 360 }
        return GeoRect(minLatitude: minLat, maxLatitude: maxLat, minLongitude: minLon, maxLongitude: maxLon)
    }
}
