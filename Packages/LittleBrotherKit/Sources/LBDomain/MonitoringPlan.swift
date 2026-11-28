import Foundation

/// Plan für die passive Überwachung: höchstens 18 Kameragruppen plus eine
/// Refresh-Region; ein Slot der 20er-Grenze bleibt für den Wechsel frei.
public struct MonitoringPlan: Hashable, Sendable {
    public struct Region: Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            case cameraGroup(cameraCount: Int)
            case refresh
        }

        /// Deterministische Kennung; ändert sich, sobald Zentrum oder Radius sich ändern.
        public var id: String
        public var center: Coordinate
        public var radiusMeters: Double
        public var kind: Kind

        public init(id: String, center: Coordinate, radiusMeters: Double, kind: Kind) {
            self.id = id
            self.center = center
            self.radiusMeters = radiusMeters
            self.kind = kind
        }

        public func contains(_ coordinate: Coordinate) -> Bool {
            GeoMath.distance(center, coordinate) <= radiusMeters
        }
    }

    public static let maxConditions = 20
    public static let maxGroupRegions = 18

    public var origin: Coordinate
    public var groups: [Region]
    public var refreshRegion: Region

    public init(origin: Coordinate, groups: [Region], refreshRegion: Region) {
        self.origin = origin
        self.groups = groups
        self.refreshRegion = refreshRegion
    }

    public var allRegions: [Region] { groups + [refreshRegion] }

    public func region(id: String) -> Region? {
        allRegions.first { $0.id == id }
    }

    /// Gruppen, in denen sich `coordinate` bereits befindet, nächste zuerst. Wichtig, weil iOS beim
    /// Neuregistrieren kein Eintrittsereignis für bereits betretene Regionen garantiert.
    public func groups(containing coordinate: Coordinate) -> [Region] {
        var matches: [(region: Region, distance: Double)] = []
        for region in groups {
            let distance = GeoMath.distance(region.center, coordinate)
            if distance <= region.radiusMeters { matches.append((region, distance)) }
        }
        matches.sort { lhs, rhs in
            lhs.distance == rhs.distance ? lhs.region.id < rhs.region.id : lhs.distance < rhs.distance
        }
        return matches.map(\.region)
    }

    /// Art einer Region allein aus ihrer Kennung, z. B. für Ereignisse nach einem Neustart,
    /// wenn der Plan nicht mehr im Speicher liegt. Format siehe `RegionPlanner`.
    public static func kind(forIdentifier identifier: String) -> Region.Kind? {
        let parts = identifier.split(separator: ".")
        switch parts.first {
        case "g":
            guard let countPart = parts.first(where: { $0.hasPrefix("n") }),
                  let count = Int(countPart.dropFirst())
            else { return nil }
            return .cameraGroup(cameraCount: count)
        case "r":
            return .refresh
        default:
            return nil
        }
    }
}
