import Foundation
import LBDomain
import Synchronization
import Testing
@testable import LBData

@Suite("Nebenläufigkeit: Abfragen während des Austauschs")
struct ConcurrencyTests {
    final class Counters: Sendable {
        let stop = Atomic(false)
        let errors = Atomic(0)
        let queries = Atomic(0)
    }

    /// Führt gemischte Abfragen aus, bis `stop` gesetzt ist; zählt Fehler und Abfragen.
    private static func hammer(_ store: any CameraQuerying, _ counters: Counters) async {
        let center = Coordinate(latitude: 52.52, longitude: 13.405)
        var round = 0
        while !counters.stop.load(ordering: .acquiring) {
            round += 1
            do {
                switch round % 5 {
                case 0: _ = try await store.cameras(in: germanyRect, filter: unfiltered, limit: 500)
                case 1: _ = try await store.count(in: germanyRect, filter: .default)
                case 2: _ = try await store.aggregates(in: germanyRect, cellSizeDegrees: 0.25, filter: .default)
                case 3: _ = try await store.cameras(near: center, radiusMeters: 50_000, filter: unfiltered, limit: 20)
                default: _ = try await store.camera(id: CameraID(rawValue: UUID()))
                }
                counters.queries.add(1, ordering: .relaxed)
            } catch {
                counters.errors.add(1, ordering: .relaxed)
            }
        }
    }

    @Test("Parallele Abfragen während mehrerer Pack-Updates ohne Fehler oder Absturz")
    func queriesDuringUpdates() async throws {
        let harness = PackHarness()
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        _ = try await manager.bootstrap()

        let counters = Counters()
        let store = manager.cameras

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { await Self.hammer(store, counters) }
            }
            group.addTask {
                defer { counters.stop.store(true, ordering: .releasing) }
                for generation in stride(from: Int64(2000), through: 6000, by: 1000) {
                    var generator = SeededGenerator(seed: UInt64(generation))
                    let cameras = (1...300).map {
                        TestCamera.synthetic(
                            $0,
                            latitude: Double.random(in: 52...53, using: &generator),
                            longitude: Double.random(in: 13...14, using: &generator)
                        )
                    }
                    harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: generation, cameras: cameras)))
                    let result = try await manager.checkForUpdate(force: true)
                    guard case .updated(let info) = result, info.generation == generation else {
                        throw PackError.noActivePack
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            try await group.waitForAll()
        }

        #expect(counters.errors.load(ordering: .relaxed) == 0)
        #expect(counters.queries.load(ordering: .relaxed) > 0)
        #expect(await manager.activeInfo()?.generation == 6000)
        #expect(harness.installedGenerations() == [6000])
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 300)
    }

    @Test("SwitchableCameraStore: schneller Austausch mit Schließen der alten Datenbank")
    func rapidSwapsWithClose() async throws {
        let directory = TemporaryDirectory()
        let bytes = try TestPackBuilder.makeDatabase(cameras: PackSpec.defaultCameras, meta: [:])
        var urls: [URL] = []
        for index in 0..<4 {
            let url = directory.url.appending(path: "db-\(index).sqlite")
            try bytes.write(to: url)
            urls.append(url)
        }
        let store = SwitchableCameraStore(try CameraDatabase(url: urls[0]))
        let counters = Counters()
        let swapURLs = urls

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { await Self.hammer(store, counters) }
            }
            group.addTask {
                defer { counters.stop.store(true, ordering: .releasing) }
                for round in 1...200 {
                    guard let next = try? CameraDatabase(url: swapURLs[round % swapURLs.count]) else { continue }
                    let previous = store.replace(with: next)
                    (previous as? CameraDatabase)?.close()
                    await Task.yield()
                }
            }
        }

        #expect(counters.errors.load(ordering: .relaxed) == 0)
        #expect(counters.queries.load(ordering: .relaxed) > 0)
        #expect(try await store.count(in: germanyRect, filter: unfiltered) == 4)
        (store.current as? CameraDatabase)?.close()
    }
}
