import Foundation
import Testing
@testable import LBDomain

@Suite("RegionPlanner")
struct RegionPlannerTests {
    let origin = Fixtures.berlin

    /// Kameras auf einem Gitter um `center`, Abstand `spacing` Meter, `count`×`count` Punkte.
    private func grid(around center: Coordinate, count: Int, spacing: Double, firstID: Int = 1) -> [Camera] {
        var cameras: [Camera] = []
        let half = Double(count - 1) / 2
        for row in 0..<count {
            for column in 0..<count {
                let coordinate = Fixtures.offset(
                    center,
                    north: (Double(row) - half) * spacing,
                    east: (Double(column) - half) * spacing
                )
                cameras.append(Fixtures.camera(firstID + row * count + column, at: coordinate))
            }
        }
        return cameras
    }

    private func plan(_ cameras: [Camera], origin: Coordinate? = nil, radius: Double = 100) -> MonitoringPlan {
        RegionPlanner.plan(origin: origin ?? self.origin, cameras: cameras, warningRadiusMeters: radius)!
    }

    /// Punkt innerhalb einer Rasterzelle; `fraction` jeweils in [0, 1) von der Südwestecke aus.
    private func point(in cell: RegionPlanner.Cell, north: Double = 0.5, east: Double = 0.5) -> Coordinate {
        let rowHeight = RegionPlanner.rowHeightDegrees
        let columnWidth = RegionPlanner.columnWidthDegrees(row: cell.row)
        return Coordinate(
            latitude: (Double(cell.row) + north) * rowHeight,
            longitude: (Double(cell.column) + east) * columnWidth
        )
    }

    /// Je eine Kamera in der Mitte von 18 verschiedenen Zellen um den Ursprung (5×4 ohne zwei Ecken).
    private func eighteenNearbyCells() -> [Camera] {
        let home = RegionPlanner.Cell(containing: origin)
        var cameras: [Camera] = []
        for rowOffset in -2...1 {
            for columnOffset in -2...2 {
                if (rowOffset, columnOffset) == (-2, -2) || (rowOffset, columnOffset) == (-2, 2) { continue }
                let cell = RegionPlanner.Cell(row: home.row + rowOffset, column: home.column + columnOffset)
                cameras.append(Fixtures.camera(cameras.count + 1, at: point(in: cell)))
            }
        }
        return cameras
    }

    // MARK: Grundfälle

    @Test func invalidInputYieldsNoPlan() {
        let invalid = Coordinate(latitude: .nan, longitude: 0)
        #expect(RegionPlanner.plan(origin: invalid, cameras: [], warningRadiusMeters: 100) == nil)
        #expect(RegionPlanner.plan(origin: origin, cameras: [], warningRadiusMeters: -1) == nil)
        #expect(RegionPlanner.plan(origin: origin, cameras: [], warningRadiusMeters: .infinity) == nil)
    }

    @Test func withoutCamerasOnlyTheRefreshRegionRemains() {
        let result = plan([])
        #expect(result.groups.isEmpty)
        #expect(result.refreshRegion.center == origin)
        #expect(result.refreshRegion.radiusMeters == RegionPlanner.planningRadiusMeters / 2)
        #expect(result.refreshRegion.kind == .refresh)
        #expect(result.allRegions.count == 1)
    }

    @Test func singleCameraGroupUsesMinimumOrRadiusPlusBuffer() {
        let camera = Fixtures.camera(1, at: Fixtures.offset(origin, north: 800))
        let small = plan([camera], radius: 50)
        #expect(small.groups.count == 1)
        #expect(small.groups[0].center == camera.coordinate)
        #expect(small.groups[0].radiusMeters == 150)
        #expect(small.groups[0].kind == .cameraGroup(cameraCount: 1))

        let large = plan([camera], radius: 300)
        #expect(large.groups[0].radiusMeters == 350)
        #expect(small.groups[0].id != large.groups[0].id)
    }

    @Test func groupCircleCoversEveryMemberPlusWarningRadius() throws {
        // Mehrere Kameras in derselben Zelle: Jeder Punkt im Hinweisradius einer Kamera liegt in der Region.
        let cell = RegionPlanner.Cell(containing: origin)
        let members = [
            Fixtures.camera(1, at: point(in: cell, north: 0.05, east: 0.1)),
            Fixtures.camera(2, at: point(in: cell, north: 0.9, east: 0.3)),
            Fixtures.camera(3, at: point(in: cell, north: 0.4, east: 0.95)),
        ]
        #expect(Set(members.map { RegionPlanner.Cell(containing: $0.coordinate) }) == [cell])
        let result = plan(members, radius: 100)
        let group = try #require(result.groups.first)
        #expect(result.groups.count == 1)
        #expect(group.kind == .cameraGroup(cameraCount: 3))
        for member in members {
            let distance = GeoMath.distance(group.center, member.coordinate)
            #expect(distance + 100 + RegionPlanner.groupBufferMeters <= group.radiusMeters + 0.001)
        }
        // Ein Zellmitglied liegt höchstens eine halbe Zelldiagonale vom Mittelpunkt entfernt.
        #expect(group.radiusMeters <= (200 * 2.0.squareRoot()).rounded(.up) + 150 + 1)
    }

    @Test func idsContainCellRadiusAndCount() {
        let camera = Fixtures.camera(1, at: Fixtures.offset(origin, east: 900))
        let group = plan([camera], radius: 200).groups[0]
        let cell = RegionPlanner.Cell(containing: camera.coordinate)
        #expect(group.id.hasPrefix("g.\(cell.row).\(cell.column).r250.n1."))
        #expect(MonitoringPlan.kind(forIdentifier: group.id) == .cameraGroup(cameraCount: 1))
        let refresh = plan([camera]).refreshRegion
        #expect(refresh.id.hasPrefix("r.r2500."))
        #expect(MonitoringPlan.kind(forIdentifier: refresh.id) == .refresh)
        #expect(MonitoringPlan.kind(forIdentifier: "x.1") == nil)
        #expect(MonitoringPlan.kind(forIdentifier: "g.1.2.r150") == nil)
    }

    @Test func refreshIDChangesWithOrigin() {
        let moved = Fixtures.offset(origin, north: 50)
        #expect(plan([], origin: origin).refreshRegion.id != plan([], origin: moved).refreshRegion.id)
        #expect(plan([], origin: origin).refreshRegion.id == plan([], origin: origin).refreshRegion.id)
    }

    // MARK: Raster

    @Test func cellIndexDoesNotDependOnOrigin() {
        let cameras = grid(around: Fixtures.offset(origin, north: 300, east: 300), count: 3, spacing: 250)
        let fromHere = plan(cameras, origin: origin)
        let fromThere = plan(cameras, origin: Fixtures.offset(origin, north: -1_500, east: 700))
        #expect(Set(fromHere.groups.map(\.id)) == Set(fromThere.groups.map(\.id)))
    }

    @Test func cellsAreRoughly400MetersSquare() {
        let rowHeight = RegionPlanner.rowHeightDegrees * GeoMath.metersPerDegreeLatitude
        #expect(abs(rowHeight - 400) < 0.001)
        let row = RegionPlanner.Cell(containing: origin).row
        let width = RegionPlanner.columnWidthDegrees(row: row) * GeoMath.metersPerDegreeLatitude
            * cos(origin.latitude * .pi / 180)
        #expect(abs(width - 400) < 5)
    }

    @Test func neighboringPointsAcrossABoundaryLandInDifferentCells() {
        let rowHeight = RegionPlanner.rowHeightDegrees
        let boundary = (origin.latitude / rowHeight).rounded(.down) * rowHeight
        let below = Coordinate(latitude: boundary - 1e-7, longitude: origin.longitude)
        let above = Coordinate(latitude: boundary + 1e-7, longitude: origin.longitude)
        #expect(RegionPlanner.Cell(containing: below).row + 1 == RegionPlanner.Cell(containing: above).row)
    }

    // MARK: Determinismus

    @Test func planIsIndependentOfCameraOrder() {
        let cameras = grid(around: origin, count: 12, spacing: 180)
        var generator = SeededGenerator(seed: 42)
        let shuffled = cameras.shuffled(using: &generator)
        #expect(plan(cameras) == plan(shuffled))
        #expect(plan(cameras) == plan(cameras + cameras))
    }

    @Test func duplicatesAndInvalidCoordinatesAreIgnored() {
        let valid = Fixtures.camera(1, at: Fixtures.offset(origin, north: 200))
        let invalid = Fixtures.camera(2, at: Coordinate(latitude: 200, longitude: 0))
        let result = plan([valid, valid, invalid])
        #expect(result.groups.count == 1)
        #expect(result.groups[0].kind == .cameraGroup(cameraCount: 1))
    }

    @Test func camerasBeyondPlanningRadiusAreIgnored() {
        let near = Fixtures.camera(1, at: Fixtures.offset(origin, north: 4_900))
        let far = Fixtures.camera(2, at: Fixtures.offset(origin, north: 5_100))
        let result = plan([near, far])
        #expect(result.groups.count == 1)
        #expect(result.groups[0].center == near.coordinate)
    }

    // MARK: Dichte und dünne Gebiete

    @Test func denseAreaKeepsEighteenNearestGroupsAndOneFreeSlot() throws {
        let cameras = grid(around: origin, count: 30, spacing: 150)
        let result = plan(cameras)
        let candidates = try #require(
            RegionPlanner.groupCandidates(origin: origin, cameras: cameras, warningRadiusMeters: 100)
        )
        #expect(candidates.count > MonitoringPlan.maxGroupRegions)
        #expect(result.groups.count == MonitoringPlan.maxGroupRegions)
        #expect(result.allRegions.count <= MonitoringPlan.maxConditions - 1)
        #expect(Set(result.allRegions.map(\.id)).count == result.allRegions.count)

        // Die 18 nächsten Kandidaten (Randabstand) werden überwacht, in dieser Reihenfolge.
        #expect(result.groups == candidates.prefix(18).map(\.region))
        let edges = candidates.map(\.edgeDistance)
        #expect(edges == edges.sorted())
        // Die Gruppe am Ursprung ist enthalten.
        #expect(!result.groups(containing: origin).isEmpty)
        assertRefreshEndsBeforeUnmonitoredGroups(result, candidates: candidates)
    }

    @Test func refreshRegionEndsBeforeTheNextUnmonitoredGroup() throws {
        let nearby = eighteenNearbyCells()
        try #require(plan(nearby).groups.count == 18)

        let distant = Fixtures.camera(100, at: Fixtures.offset(origin, east: 1_800))
        let cameras = nearby + [distant]
        let result = plan(cameras)
        #expect(result.groups.count == 18)
        #expect(!result.groups.contains { $0.center == distant.coordinate })
        let distantEdge = GeoMath.distance(origin, distant.coordinate) - 150
        let expected = (distantEdge - RegionPlanner.refreshBufferMeters).rounded(.down)
        #expect(result.refreshRegion.radiusMeters == expected)
        #expect(result.refreshRegion.radiusMeters + RegionPlanner.refreshBufferMeters <= distantEdge)
        let candidates = try #require(
            RegionPlanner.groupCandidates(origin: origin, cameras: cameras, warningRadiusMeters: 100)
        )
        assertRefreshEndsBeforeUnmonitoredGroups(result, candidates: candidates)
    }

    @Test func refreshRadiusIsClampedToUpperBound() throws {
        let nearby = eighteenNearbyCells()
        let distant = Fixtures.camera(100, at: Fixtures.offset(origin, east: 4_500))
        let result = plan(nearby + [distant])
        try #require(result.groups.count == 18)
        #expect(result.refreshRegion.radiusMeters == RegionPlanner.refreshRadiusRange.upperBound)
    }

    @Test func refreshRadiusIsClampedToLowerBound() throws {
        // 7×7 Zellen um den Ursprung, großer Hinweisradius: Die 19. Gruppe liegt
        // so nah, dass Randabstand minus Puffer unter dem Minimum liegt.
        let home = RegionPlanner.Cell(containing: origin)
        var cameras: [Camera] = []
        for rowOffset in -3...3 {
            for columnOffset in -3...3 {
                // Zwei Kameras an gegenüberliegenden Ecken: großer Mitgliedskreis je Zelle.
                let cell = RegionPlanner.Cell(row: home.row + rowOffset, column: home.column + columnOffset)
                cameras.append(Fixtures.camera(cameras.count + 1, at: point(in: cell, north: 0.02, east: 0.02)))
                cameras.append(Fixtures.camera(cameras.count + 1, at: point(in: cell, north: 0.98, east: 0.98)))
            }
        }
        let candidates = try #require(
            RegionPlanner.groupCandidates(origin: origin, cameras: cameras, warningRadiusMeters: 500)
        )
        #expect(candidates.count == 49)
        #expect(candidates[18].edgeDistance < RegionPlanner.refreshRadiusRange.lowerBound + RegionPlanner.refreshBufferMeters)
        let result = plan(cameras, radius: 500)
        #expect(result.refreshRegion.radiusMeters == RegionPlanner.refreshRadiusRange.lowerBound)
        #expect(result.groups.count == 18)
    }

    /// Wer in der Refresh-Region bleibt, ist in keiner nicht überwachten Gruppe – außer am unteren Anschlag.
    private func assertRefreshEndsBeforeUnmonitoredGroups(
        _ plan: MonitoringPlan,
        candidates: [RegionPlanner.GroupCandidate],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let refresh = plan.refreshRegion.radiusMeters
        #expect(RegionPlanner.refreshRadiusRange.contains(refresh), sourceLocation: sourceLocation)
        guard refresh > RegionPlanner.refreshRadiusRange.lowerBound else { return }
        for excluded in candidates.dropFirst(MonitoringPlan.maxGroupRegions) {
            #expect(excluded.edgeDistance >= refresh + RegionPlanner.refreshBufferMeters, sourceLocation: sourceLocation)
        }
    }

    @Test func sparseAreaPlansEveryGroupWithMaximumRefresh() {
        let cameras = [
            Fixtures.camera(1, at: Fixtures.offset(origin, north: 1_000)),
            Fixtures.camera(2, at: Fixtures.offset(origin, east: -3_000)),
            Fixtures.camera(3, at: Fixtures.offset(origin, north: -4_500)),
        ]
        let result = plan(cameras)
        #expect(result.groups.count == 3)
        #expect(result.refreshRegion.radiusMeters == 2_500)
        #expect(result.groups.map(\.center) == cameras.map(\.coordinate))
    }

    @Test func tieBreakIsDeterministicForEqualDistances() {
        // Zwei Kameras spiegelbildlich zum Ursprung: gleicher Abstand, Reihenfolge über die Kennung.
        let east = Fixtures.camera(1, at: Fixtures.offset(origin, east: 1_200))
        let west = Fixtures.camera(2, at: Fixtures.offset(origin, east: -1_200))
        let first = plan([east, west]).groups.map(\.id)
        let second = plan([west, east]).groups.map(\.id)
        #expect(first == second)
    }

    // MARK: groups(containing:)

    @Test func groupsContainingReturnsNearestFirst() {
        let a = Fixtures.camera(1, at: Fixtures.offset(origin, north: 450))
        let b = Fixtures.camera(2, at: Fixtures.offset(origin, north: 900))
        let result = plan([a, b], radius: 300)
        #expect(result.groups.count == 2)
        let probe = Fixtures.offset(origin, north: 650)
        let containing = result.groups(containing: probe)
        #expect(containing.count == 2)
        #expect(containing.first?.center == a.coordinate)
        #expect(result.groups(containing: Fixtures.offset(origin, north: -2_000)).isEmpty)
        #expect(result.region(id: containing[0].id) == containing[0])
        #expect(result.region(id: result.refreshRegion.id) == result.refreshRegion)
        #expect(result.region(id: "unbekannt") == nil)
    }

    @Test func approachingAGroupEntersItBeforeTheWarningRadius() {
        // Wer sich einer Kamera bis auf den Hinweisradius nähert, ist vorher in der Region.
        let camera = Fixtures.camera(1, at: Fixtures.offset(origin, north: 2_000))
        let result = plan([camera], radius: 200)
        let group = result.groups[0]
        for meters in stride(from: 0.0, through: 200, by: 10) {
            let position = Fixtures.offset(camera.coordinate, north: -meters)
            #expect(group.contains(position))
        }
        let warningEdge = Fixtures.offset(camera.coordinate, north: -(200 + RegionPlanner.groupBufferMeters - 1))
        #expect(group.contains(warningEdge))
    }
}

/// Deterministischer Zufallsgenerator (SplitMix64) für reproduzierbare Permutationen.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
