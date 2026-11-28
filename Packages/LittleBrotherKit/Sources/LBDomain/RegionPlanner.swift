import Foundation

/// Plant die Bedingungen der passiven Überwachung. Rein und deterministisch:
/// Gleiche Eingaben ergeben unabhängig von der Reihenfolge der Kameras denselben Plan.
///
/// Kennungen (kein Ortsklartext, aber aus Zelle und Hash ableitbar – daher nie loggen):
/// - Gruppe: `g.<Zeile>.<Spalte>.r<Radius m>.n<Anzahl>.<Hash Mittelpunkt>`
/// - Refresh: `r.r<Radius m>.<Hash Ursprung>`
public enum RegionPlanner {
    /// Kameras weiter entfernt als dieser Radius werden nicht geplant.
    public static let planningRadiusMeters: Double = 5_000
    public static let cellSizeMeters: Double = 400
    /// Zuschlag auf Mitgliedskreis + Hinweisradius, damit der Eintritt vor dem ersten Treffer erkannt wird.
    public static let groupBufferMeters: Double = 50
    public static let minimumGroupRadiusMeters: Double = 150
    /// Abstand, um den die Refresh-Region vor der nächsten nicht überwachten Gruppe endet.
    public static let refreshBufferMeters: Double = 100
    /// Die Obergrenze sorgt dafür, dass beim Verlassen alle Kameras im Umkreis von 2,5 km eingeplant waren.
    public static let refreshRadiusRange: ClosedRange<Double> = 300...(planningRadiusMeters / 2)

    /// Zelle des festen globalen Rasters. Zeilen sind ~400 m hoch; die Spaltenbreite in Grad hängt
    /// nur von der Zeile ab, nie vom Planungsursprung.
    public struct Cell: Hashable, Sendable, Comparable {
        public var row: Int
        public var column: Int

        public init(row: Int, column: Int) {
            self.row = row
            self.column = column
        }

        public init(containing coordinate: Coordinate) {
            let rowHeight = RegionPlanner.rowHeightDegrees
            let row = Int((coordinate.latitude / rowHeight).rounded(.down))
            let columnWidth = RegionPlanner.columnWidthDegrees(row: row)
            self.init(row: row, column: Int((coordinate.longitude / columnWidth).rounded(.down)))
        }

        public static func < (lhs: Cell, rhs: Cell) -> Bool {
            (lhs.row, lhs.column) < (rhs.row, rhs.column)
        }
    }

    static let rowHeightDegrees = cellSizeMeters / GeoMath.metersPerDegreeLatitude

    static func columnWidthDegrees(row: Int) -> Double {
        let centerLatitude = (Double(row) + 0.5) * rowHeightDegrees
        return rowHeightDegrees / max(cos(centerLatitude * .pi / 180), 0.01)
    }

    /// Erstellt den Plan um `origin`. `cameras` müssen bereits hinweisfähig sein; Kameras außerhalb von
    /// `planningRadiusMeters` oder mit ungültiger Koordinate werden ignoriert. `nil` bei ungültigem Ursprung.
    public static func plan(origin: Coordinate, cameras: [Camera], warningRadiusMeters: Double) -> MonitoringPlan? {
        guard let candidates = groupCandidates(origin: origin, cameras: cameras, warningRadiusMeters: warningRadiusMeters)
        else { return nil }

        let groups = candidates.prefix(MonitoringPlan.maxGroupRegions).map(\.region)
        let refreshRadius: Double
        if candidates.count > MonitoringPlan.maxGroupRegions {
            let nextUnmonitored = candidates[MonitoringPlan.maxGroupRegions].edgeDistance
            refreshRadius = min(
                max((nextUnmonitored - refreshBufferMeters).rounded(.down), refreshRadiusRange.lowerBound),
                refreshRadiusRange.upperBound
            )
        } else {
            refreshRadius = refreshRadiusRange.upperBound
        }
        let refresh = MonitoringPlan.Region(
            id: "r.r\(Int(refreshRadius)).\(shortHash(origin))",
            center: origin,
            radiusMeters: refreshRadius,
            kind: .refresh
        )
        return MonitoringPlan(origin: origin, groups: Array(groups), refreshRegion: refresh)
    }

    struct GroupCandidate: Hashable {
        var region: MonitoringPlan.Region
        /// Abstand vom Ursprung zum Rand des Regionskreises; 0, wenn der Ursprung darin liegt.
        var edgeDistance: Double
        var centerDistance: Double
    }

    /// Alle Gruppen im Planungsradius, sortiert nach Randabstand, Mittelpunktabstand und Kennung.
    static func groupCandidates(origin: Coordinate, cameras: [Camera], warningRadiusMeters: Double) -> [GroupCandidate]? {
        guard origin.isValid, warningRadiusMeters.isFinite, warningRadiusMeters >= 0 else { return nil }

        var members: [Cell: [Camera]] = [:]
        var seen = Set<CameraID>()
        for camera in cameras.sorted(by: { $0.id.description < $1.id.description })
        where camera.coordinate.isValid
            && seen.insert(camera.id).inserted
            && GeoMath.distance(origin, camera.coordinate) <= planningRadiusMeters
        {
            members[Cell(containing: camera.coordinate), default: []].append(camera)
        }

        return members
            .map { cell, cameras in
                candidate(cell: cell, cameras: cameras, warningRadiusMeters: warningRadiusMeters, origin: origin)
            }
            .sorted { lhs, rhs in
                if lhs.edgeDistance != rhs.edgeDistance { return lhs.edgeDistance < rhs.edgeDistance }
                if lhs.centerDistance != rhs.centerDistance { return lhs.centerDistance < rhs.centerDistance }
                return lhs.region.id < rhs.region.id
            }
    }

    private static func candidate(
        cell: Cell,
        cameras: [Camera],
        warningRadiusMeters: Double,
        origin: Coordinate
    ) -> GroupCandidate {
        // Mittelpunkt des umschließenden Rechtecks: unabhängig von der Reihenfolge der Mitglieder.
        let latitudes = cameras.map(\.coordinate.latitude)
        let longitudes = cameras.map(\.coordinate.longitude)
        let center = Coordinate(
            latitude: ((latitudes.min() ?? 0) + (latitudes.max() ?? 0)) / 2,
            longitude: ((longitudes.min() ?? 0) + (longitudes.max() ?? 0)) / 2
        )
        let spread = cameras.map { GeoMath.distance(center, $0.coordinate) }.max() ?? 0
        let radius = max(minimumGroupRadiusMeters, (spread + warningRadiusMeters + groupBufferMeters).rounded(.up))
        let region = MonitoringPlan.Region(
            id: "g.\(cell.row).\(cell.column).r\(Int(radius)).n\(cameras.count).\(shortHash(center))",
            center: center,
            radiusMeters: radius,
            kind: .cameraGroup(cameraCount: cameras.count)
        )
        let centerDistance = GeoMath.distance(origin, center)
        return GroupCandidate(region: region, edgeDistance: max(0, centerDistance - radius), centerDistance: centerDistance)
    }

    /// FNV-1a über die auf ~1 m gerundete Koordinate; stabil über Prozesse (anders als `Hasher`).
    static func shortHash(_ coordinate: Coordinate) -> String {
        let latitude = Int64((coordinate.latitude * 100_000).rounded())
        let longitude = Int64((coordinate.longitude * 100_000).rounded())
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(latitude),\(longitude)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash & 0xffff_ffff, radix: 16)
        return String(repeating: "0", count: max(0, 8 - hex.count)) + hex
    }
}
