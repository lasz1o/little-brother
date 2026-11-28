import Foundation
@testable import LBDomain

enum Fixtures {
    static let berlin = Coordinate(latitude: 52.5200, longitude: 13.4050)

    static func id(_ number: Int) -> CameraID {
        CameraID(rawValue: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!)
    }

    static func camera(
        _ number: Int,
        at coordinate: Coordinate,
        status: CameraStatus = .verified,
        type: CameraType = .dome,
        zone: SurveillanceZone = .town,
        alpr: ALPRCapability = .no,
        hintPolicy: HintPolicy = .allowed
    ) -> Camera {
        Camera(
            id: id(number),
            coordinate: coordinate,
            status: status,
            type: type,
            zone: zone,
            area: .public,
            alpr: alpr,
            source: CameraSource(kind: .openStreetMap, reference: "node/\(number)"),
            hintPolicy: hintPolicy
        )
    }

    /// Punkt `north`/`east` Meter vom Ursprung entfernt (lokale Näherung, für Tests genau genug).
    static func offset(_ origin: Coordinate, north: Double = 0, east: Double = 0) -> Coordinate {
        let latitude = origin.latitude + north / GeoMath.metersPerDegreeLatitude
        let longitude = origin.longitude
            + east / (GeoMath.metersPerDegreeLatitude * cos(origin.latitude * .pi / 180))
        return Coordinate(latitude: latitude, longitude: longitude)
    }

    static var berlinCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    /// Lokale Uhrzeit in Berlin an einem festen Tag.
    static func date(hour: Int, minute: Int, second: Int = 0) -> Date {
        berlinCalendar.date(from: DateComponents(year: 2026, month: 10, day: 17, hour: hour, minute: minute, second: second))!
    }

    static func fix(at coordinate: Coordinate, accuracy: Double = 10, timestamp: Date) -> LocationFix {
        LocationFix(coordinate: coordinate, horizontalAccuracy: accuracy, timestamp: timestamp)
    }
}
