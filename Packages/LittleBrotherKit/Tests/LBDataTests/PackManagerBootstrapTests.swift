import Foundation
import LBDomain
import Testing
@testable import LBData

@Suite("PackManager: Seed und Bootstrap")
struct PackManagerBootstrapTests {
    let harness = PackHarness()

    @Test("Vertragsfixture als Seed → drei Kameras mit erwarteten Attributen")
    func fixtureSeedBootstrap() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        let info = try await manager.bootstrap()

        #expect(info.countryCode == "DE")
        #expect(info.generation == 1000)
        #expect(info.packSchemaVersion == 2)
        #expect(info.recordCount == 3)
        #expect(info.origin == .bundled)
        #expect(info.sizeBytes == 28672)
        #expect(info.license == "ODbL-1.0")
        #expect(info.attribution == "© OpenStreetMap-Mitwirkende")
        #expect(info.createdAt == Date(timeIntervalSince1970: 1_792_234_800))
        #expect(info.sourceSnapshotAt == Date(timeIntervalSince1970: 1_792_182_062))
        #expect(await manager.activeInfo() == info)

        let keys = Contracts.testKeys
        let cameras = try await manager.cameras.cameras(in: germanyRect, filter: unfiltered, limit: 100)
        #expect(Set(cameras.map(\.id)) == Set([101, 102, 103].map { keys.cameraID(node: $0) }))

        let camera102 = try #require(try await manager.cameras.camera(id: keys.cameraID(node: 102)))
        #expect(camera102.alpr == .yes)
        #expect(camera102.directionDegrees == 90)
        #expect(camera102.zone == .traffic)
        #expect(camera102.type == .fixed)
        #expect(camera102.mount == .pole)
        #expect(camera102.area == .public)
        #expect(camera102.status == .imported)
        #expect(camera102.coordinate == Coordinate(latitude: 52.521, longitude: 13.406))
        #expect(camera102.source.kind == .openStreetMap)
        #expect(camera102.source.reference == "node/102")
        #expect(camera102.source.version == 3)
        #expect(camera102.source.updatedAt == Date(timeIntervalSince1970: 1_760_000_000))
        #expect(camera102.confirmationCount == 0)
        #expect(camera102.lastConfirmedAt == nil)
        #expect(camera102.hintPolicy == .allowed)

        let camera101 = try #require(try await manager.cameras.camera(id: keys.cameraID(node: 101)))
        #expect(camera101.type == .dome)
        #expect(camera101.mount == .wall)
        #expect(camera101.zone == .town)
        #expect(camera101.directionDegrees == nil)
        #expect(camera101.alpr == .unknown)
        // Zone town bleibt, die Blitzer-Nähe steht in hint_policy (ADR 0001).
        #expect(camera101.hintPolicy == .suppressedNearEnforcement)
        #expect(WarningPolicy.exclusion(for: camera101) == .nearSpeedEnforcement)

        let camera103 = try #require(try await manager.cameras.camera(id: keys.cameraID(node: 103)))
        #expect(camera103.area == .outdoor)
        #expect(camera103.type == .unknown)
        #expect(camera103.zone == .unknown)
        #expect(camera103.coordinate == Coordinate(latitude: 48.137154, longitude: 11.576124))

        let nearby = try await manager.cameras.cameras(
            near: Coordinate(latitude: 52.5200, longitude: 13.4049),
            radiusMeters: 500,
            filter: .default,
            limit: 10
        )
        #expect(nearby.map(\.id) == [keys.cameraID(node: 101), keys.cameraID(node: 102)])
    }

    @Test("Dateilayout: state.json, gen-<N>/, leeres staging/, Backup-Ausschluss")
    func fileLayout() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        _ = try await manager.bootstrap()

        let fileManager = FileManager.default
        let generation = harness.storageURL.appending(path: "gen-1000")
        #expect(fileManager.fileExists(atPath: generation.appending(path: "camera.sqlite").path(percentEncoded: false)))
        #expect(fileManager.fileExists(atPath: generation.appending(path: "manifest.json").path(percentEncoded: false)))
        #expect(harness.stagingContents().isEmpty)
        #expect(harness.installedGenerations() == [1000])

        let state = try harness.state()
        #expect(state.activeGeneration == 1000)
        #expect(state.highestAcceptedGeneration == 1000)
        #expect(state.origin == .bundled)
        #expect(state.etag == nil)

        let values = try harness.storageURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        #expect(await manager.storageSizeBytes() >= 28672)
        #expect(await manager.lastSuccessfulCheck() == nil)
    }

    @Test("Zweiter Start öffnet die vorhandene Generation; Bootstrap ist idempotent")
    func reopensInstalledGeneration() async throws {
        try harness.installFixtureSeed()
        let first = harness.makeManager()
        _ = try await first.bootstrap()
        // Seed entfernen: Der zweite Start darf ihn nicht brauchen.
        try FileManager.default.removeItem(at: harness.seedURL)

        let second = harness.makeManager()
        let info = try await second.bootstrap()
        #expect(info.generation == 1000)
        #expect(info.origin == .bundled)
        #expect(try await second.bootstrap() == info)
        #expect(try await second.cameras.count(in: germanyRect, filter: unfiltered) == 3)
    }

    @Test("Ohne Seed und ohne aktive Generation → seedMissing; Abfragen → noActivePack")
    func missingSeed() async throws {
        let manager = harness.makeManager()
        await #expect(throws: PackError.seedMissing) { try await manager.bootstrap() }
        await #expect(throws: PackError.noActivePack) {
            try await manager.cameras.cameras(in: germanyRect, filter: unfiltered, limit: 10)
        }
        #expect(await manager.activeInfo() == nil)
    }

    @Test("Seed mit höherer Generation (App-Update) ersetzt die aktive")
    func newerSeedReplacesActive() async throws {
        try harness.installFixtureSeed()
        _ = try await harness.makeManager().bootstrap()

        try harness.installSeed(try TestPackBuilder.build(PackSpec(generation: 2000)))
        let manager = harness.makeManager()
        let info = try await manager.bootstrap()
        #expect(info.generation == 2000)
        #expect(info.origin == .bundled)
        #expect(harness.installedGenerations() == [2000])
        #expect(try harness.state().highestAcceptedGeneration == 2000)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == PackSpec.defaultCameras.count)
    }

    @Test("Seed mit kleinerer Generation lässt eine neuere heruntergeladene aktiv")
    func olderSeedKeepsDownloaded() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        _ = try await manager.bootstrap()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 3000)))
        _ = try await manager.checkForUpdate(force: true)

        try harness.installSeed(try TestPackBuilder.build(PackSpec(generation: 2000)))
        let restarted = harness.makeManager()
        let info = try await restarted.bootstrap()
        #expect(info.generation == 3000)
        #expect(info.origin == .downloaded)
        #expect(harness.installedGenerations() == [3000])
    }

    @Test("Unbrauchbare aktive Generation → Seed als Rückfall")
    func brokenActiveFallsBackToSeed() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        _ = try await manager.bootstrap()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 3000)))
        _ = try await manager.checkForUpdate(force: true)

        // Datenbank der aktiven Generation zerstören.
        try Data(repeating: 0x42, count: 4096).write(
            to: harness.storageURL.appending(path: "gen-3000/camera.sqlite")
        )
        let restarted = harness.makeManager()
        let info = try await restarted.bootstrap()
        #expect(info.generation == 1000)
        #expect(info.origin == .bundled)
        #expect(harness.installedGenerations() == [1000])
        // Downgrade-Schutz bleibt bestehen; ETag ist verworfen.
        let state = try harness.state()
        #expect(state.highestAcceptedGeneration == 3000)
        #expect(state.etag == nil)
        #expect(try await restarted.cameras.count(in: germanyRect, filter: unfiltered) == 3)
    }

    @Test("Manipuliertes manifest.json der aktiven Generation → Seed als Rückfall")
    func tamperedInstalledManifestFallsBack() async throws {
        try harness.installFixtureSeed()
        _ = try await harness.makeManager().bootstrap()
        try Contracts.data("fixtures/envelope-tampered-payload.json")
            .write(to: harness.storageURL.appending(path: "gen-1000/manifest.json"))

        let info = try await harness.makeManager().bootstrap()
        #expect(info.generation == 1000)
        #expect(harness.installedGenerations() == [1000])
    }

    @Test("reinstallSeed verwirft heruntergeladene Generationen, behält den Downgrade-Schutz")
    func reinstallSeed() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        _ = try await manager.bootstrap()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 3000)), etag: "\"e3000\"")
        _ = try await manager.checkForUpdate(force: true)

        let info = try await manager.reinstallSeed()
        #expect(info.generation == 1000)
        #expect(info.origin == .bundled)
        #expect(await manager.activeInfo() == info)
        #expect(harness.installedGenerations() == [1000])
        let state = try harness.state()
        #expect(state.highestAcceptedGeneration == 3000)
        #expect(state.etag == nil)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 3)

        // Dieselbe Generation erneut installieren ersetzt das Verzeichnis sauber.
        let again = try await manager.reinstallSeed()
        #expect(again.generation == 1000)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 3)
    }

    @Test("Scheitert die Neuinstallation der aktiven Generation, bleibt diese aktiv und abfragbar")
    func failedReinstallOfActiveGenerationKeepsIt() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        let before = try await manager.bootstrap()

        try harness.blockStateFile()
        await #expect(throws: (any Error).self) { try await manager.reinstallSeed() }
        #expect(await manager.activeInfo() == before)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 3)
        #expect(harness.installedGenerations() == [1000])
        #expect(harness.stagingContents().isEmpty)
        let database = harness.storageURL.appending(path: "gen-1000/camera.sqlite")
        #expect(PackStorage.fileSize(at: database) == 28672)

        // Ohne Blockade gelingt sie, und ein Neustart öffnet die Generation wieder.
        try harness.unblockStateFile()
        #expect(try await manager.reinstallSeed() == before)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 3)
        #expect(harness.stagingContents().isEmpty)
        try FileManager.default.removeItem(at: harness.seedURL)
        #expect(try await harness.makeManager().bootstrap() == before)
    }

    @Test("Zu wenig freier Speicher → insufficientStorage")
    func insufficientStorage() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager(availableCapacity: { _ in 1024 })
        await #expect(throws: PackError.insufficientStorage) { try await manager.bootstrap() }
        #expect(harness.stagingContents().isEmpty)
    }

    @Test("Seed mit widerrufenem Schlüssel wird nicht installiert")
    func revokedSeedKey() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager(trustStore: Contracts.testKeys.trustStore(revoking: [TestKeys.trustedKeyID]))
        await #expect(throws: PackError.untrustedKey(TestKeys.trustedKeyID)) { try await manager.bootstrap() }
    }

    @Test("Widerruf des aktiven Schlüssels verankert den Downgrade-Schutz auf den Seed zurück")
    func revokedActiveKeyResetsDowngradeFloorForBackupUpdates() async throws {
        let keys = Contracts.testKeys
        let backupKeyID = TestKeys.unknownKeyID
        let backupPublicKey = Data(base64Encoded: try #require(keys.untrusted[backupKeyID]))!
        var bothKeys = keys.trustStore().trustedKeys
        bothKeys[backupKeyID] = backupPublicKey
        let initialStore = TrustStore(trustedKeys: bothKeys)

        // Seed ist mit dem Ersatzschlüssel signiert (Generation 1500), aktives Update zuvor
        // mit dem später kompromittierten Schlüssel in extrem hoher Generation (9_000_000).
        try harness.installSeed(try TestPackBuilder.build(PackSpec(generation: 1500, keyID: backupKeyID)))
        let initialManager = harness.makeManager(trustStore: initialStore)
        _ = try await initialManager.bootstrap()
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 9_000_000, keyID: TestKeys.trustedKeyID)),
            etag: "\"evil\""
        )
        _ = try await initialManager.checkForUpdate(force: true)
        #expect(try harness.state().highestAcceptedGeneration == 9_000_000)

        // Nach dem App-Update wird der kompromittierte Schlüssel widerrufen.
        let revokedStore = TrustStore(trustedKeys: bothKeys, revokedKeyIDs: [TestKeys.trustedKeyID])
        let updatedManager = harness.makeManager(trustStore: revokedStore)
        let booted = try await updatedManager.bootstrap()
        #expect(booted.generation == 1500)
        #expect(booted.origin == .bundled)
        #expect(try harness.state().highestAcceptedGeneration == 1500)
        #expect(try harness.state().etag == nil)

        // Legitime Updates mit dem Ersatzschlüssel (2000 < 9_000_000) müssen wieder greifen.
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, keyID: backupKeyID)),
            etag: "\"backup2000\""
        )
        let result = try await updatedManager.checkForUpdate(force: true)
        guard case .updated(let info) = result else {
            Issue.record("Erwartet .updated, erhalten \(result)")
            return
        }
        #expect(info.generation == 2000)
        #expect(try harness.state().highestAcceptedGeneration == 2000)
    }
}
