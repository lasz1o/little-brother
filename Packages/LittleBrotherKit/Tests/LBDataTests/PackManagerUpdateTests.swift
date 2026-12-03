import Foundation
import LBDomain
import Testing
@testable import LBData

@Suite("PackManager: Update-Fluss")
struct PackManagerUpdateTests {
    let harness = PackHarness()

    /// Manager mit installiertem Fixture-Seed (Generation 1000).
    private func bootstrappedManager(
        remote: URL? = PackHarness.baseURL,
        limits: PackLimits = PackLimits(),
        availableCapacity: @escaping @Sendable (URL) -> Int64? = { _ in nil }
    ) async throws -> PackManager {
        try harness.installFixtureSeed()
        let manager = harness.makeManager(remote: remote, limits: limits, availableCapacity: availableCapacity)
        _ = try await manager.bootstrap()
        return manager
    }

    /// Nach einem Fehler: alte Generation aktiv, abfragbar, keine Reste.
    private func expectStillActive(_ manager: PackManager, generation: Int64 = 1000) async throws {
        #expect(await manager.activeInfo()?.generation == generation)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) > 0)
        #expect(harness.installedGenerations() == [generation])
        #expect(harness.stagingContents().isEmpty)
        #expect(try harness.state().activeGeneration == generation)
    }

    @Test("Neuere Generation wird geladen, geprüft und atomar aktiviert")
    func updatesToNewerGeneration() async throws {
        let manager = try await bootstrappedManager()
        let cameras = (1...25).map { TestCamera.synthetic($0, latitude: 52 + Double($0) * 0.01, longitude: 13) }
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, cameras: cameras)), etag: "\"g2000\"")

        let result = try await manager.checkForUpdate(force: false)
        guard case .updated(let info) = result else {
            Issue.record("Erwartet .updated, erhalten \(result)")
            return
        }
        #expect(info.generation == 2000)
        #expect(info.origin == .downloaded)
        #expect(info.recordCount == 25)
        #expect(await manager.activeInfo() == info)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 25)
        #expect(harness.installedGenerations() == [2000])
        #expect(harness.stagingContents().isEmpty)

        let state = try harness.state()
        #expect(state.activeGeneration == 2000)
        #expect(state.highestAcceptedGeneration == 2000)
        #expect(state.origin == .downloaded)
        #expect(state.etag == "\"g2000\"")
        #expect(state.lastSuccessfulCheckAt == harness.clock.now)
        #expect(await manager.lastSuccessfulCheck() == harness.clock.now)

        #expect(harness.downloader.manifestRequests.map(\.url.absoluteString) == [
            "https://packs.example.test/base/v1/packs/DE/manifest.json",
        ])
        #expect(harness.downloader.manifestRequests.first?.etag == nil)
        #expect(harness.downloader.downloadURLs.map(\.absoluteString) == [
            "https://packs.example.test/base/v1/packs/DE/DE-2000.lbpack",
        ])

        // Neustart öffnet die heruntergeladene Generation.
        let restarted = harness.makeManager()
        let reopened = try await restarted.bootstrap()
        #expect(reopened.generation == 2000)
        #expect(reopened.origin == .downloaded)
    }

    @Test("Kleinere Generation als die höchste akzeptierte → downgrade")
    func rejectsDowngrade() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 3000)))
        _ = try await manager.checkForUpdate(force: true)

        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2500)))
        await #expect(throws: PackError.downgrade(current: 3000, offered: 2500)) {
            try await manager.checkForUpdate(force: true)
        }
        try await expectStillActive(manager, generation: 3000)

        // Auch nach Neustart (Zustand liegt außerhalb der Pack-Datei).
        let restarted = harness.makeManager()
        _ = try await restarted.bootstrap()
        await #expect(throws: PackError.downgrade(current: 3000, offered: 2500)) {
            try await restarted.checkForUpdate(force: true)
        }
    }

    @Test("Gleiche Generation → upToDate, ETag wird übernommen")
    func sameGenerationIsUpToDate() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publishManifest(try Contracts.data("fixtures/pack/manifest.json"), etag: "\"g1000\"")
        let result = try await manager.checkForUpdate(force: true)
        #expect(result == .upToDate(try #require(await manager.activeInfo())))
        #expect(try harness.state().etag == "\"g1000\"")
        #expect(harness.downloader.downloadURLs.isEmpty)
    }

    @Test("ETag: 304 → upToDate, If-None-Match wird gesendet")
    func notModified() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000)), etag: "\"g2000\"")
        _ = try await manager.checkForUpdate(force: true)
        harness.clock.advance(by: 60)

        let result = try await manager.checkForUpdate(force: true)
        #expect(result == .upToDate(try #require(await manager.activeInfo())))
        #expect(harness.downloader.manifestRequests.last?.etag == "\"g2000\"")
        #expect(harness.downloader.downloadURLs.count == 1)
        #expect(await manager.lastSuccessfulCheck() == harness.clock.now)
    }

    @Test("Automatische Prüfung innerhalb des Intervalls → skipped; force prüft trotzdem")
    func skippedWithinInterval() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publishManifest(try Contracts.data("fixtures/pack/manifest.json"))

        #expect(try await manager.checkForUpdate(force: false) != .skipped)
        harness.clock.advance(by: 60 * 60)
        #expect(try await manager.checkForUpdate(force: false) == .skipped)
        #expect(harness.downloader.manifestRequests.count == 1)
        #expect(try await manager.checkForUpdate(force: true) != .skipped)
        #expect(harness.downloader.manifestRequests.count == 2)
        harness.clock.advance(by: 24 * 60 * 60)
        #expect(try await manager.checkForUpdate(force: false) != .skipped)
        #expect(harness.downloader.manifestRequests.count == 3)
    }

    @Test("Fehlgeschlagene Prüfung drosselt kurz, sperrt aber keine 24 Stunden")
    func failedCheckCountsForInterval() async throws {
        let manager = try await bootstrappedManager()
        await #expect(throws: PackError.network("HTTP 404")) { try await manager.checkForUpdate(force: false) }
        #expect(try await manager.checkForUpdate(force: false) == .skipped)
        #expect(await manager.lastSuccessfulCheck() == nil)

        // Nach Ablauf des kurzen Rückfallintervalls (15 min) darf automatisch neu geprüft werden.
        harness.clock.advance(by: 16 * 60)
        harness.downloader.publishManifest(try Contracts.data("fixtures/pack/manifest.json"))
        #expect(try await manager.checkForUpdate(force: false) != .skipped)
        #expect(await manager.lastSuccessfulCheck() == harness.clock.now)

        // Nach erfolgreicher Prüfung greift wieder das volle 24-Stunden-Intervall.
        harness.clock.advance(by: 60 * 60)
        #expect(try await manager.checkForUpdate(force: false) == .skipped)
    }

    @Test("Ohne Basis-URL → disabled")
    func disabledWithoutURL() async throws {
        let manager = try await bootstrappedManager(remote: nil)
        #expect(try await manager.checkForUpdate(force: true) == .disabled)
        #expect(harness.downloader.manifestRequests.isEmpty)
    }

    @Test("Vor dem Bootstrap → noActivePack")
    func requiresBootstrap() async throws {
        try harness.installFixtureSeed()
        let manager = harness.makeManager()
        await #expect(throws: PackError.noActivePack) { try await manager.checkForUpdate(force: true) }
    }

    @Test("Falsches Land → countryMismatch")
    func wrongCountry() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, country: "AT")))
        await #expect(throws: PackError.countryMismatch) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("SHA-256 passt nicht → hashMismatch")
    func hashMismatch() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, sha256Override: String(repeating: "0", count: 64)))
        )
        await #expect(throws: PackError.hashMismatch) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Deklarierte Größe über der Client-Grenze → limitExceeded, kein Download")
    func compressedSizeOverLimit() async throws {
        // Grenze knapp über dem Fixture-Seed (1555 Bytes), das Update ist deutlich größer.
        let manager = try await bootstrappedManager(limits: PackLimits(maxCompressedBytes: 2000))
        var generator = SeededGenerator(seed: 7)
        let cameras = (1...400).map {
            TestCamera.synthetic(
                $0,
                latitude: Double.random(in: 47...55, using: &generator),
                longitude: Double.random(in: 6...15, using: &generator)
            )
        }
        let large = try TestPackBuilder.build(PackSpec(generation: 2000, cameras: cameras))
        #expect(large.packData.count > 2000)
        harness.downloader.publish(large)
        await #expect(throws: PackError.limitExceeded("compressed_size")) { try await manager.checkForUpdate(force: true) }
        #expect(harness.downloader.downloadURLs.isEmpty)
        try await expectStillActive(manager)
    }

    @Test("Geladene Datei größer bzw. kleiner als deklariert")
    func downloadSizeMismatch() async throws {
        let manager = try await bootstrappedManager()
        let actual = try TestPackBuilder.build(PackSpec(generation: 2000))
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, compressedSizeOverride: Int64(actual.packData.count - 10)))
        )
        await #expect(throws: PackError.limitExceeded("download")) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)

        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, compressedSizeOverride: Int64(actual.packData.count + 10)))
        )
        await #expect(throws: PackError.sizeMismatch) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Dekompressionsbombe: entpackt größer als deklariert → limitExceeded")
    func decompressionBomb() async throws {
        let manager = try await bootstrappedManager()
        let honest = try TestPackBuilder.build(PackSpec(generation: 2000))
        harness.downloader.publish(
            try TestPackBuilder.build(
                PackSpec(generation: 2000, uncompressedSizeOverride: Int64(honest.databaseBytes.count / 2))
            )
        )
        await #expect(throws: PackError.limitExceeded("uncompressed_size")) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Entpackt kleiner als deklariert → sizeMismatch")
    func uncompressedTooSmall() async throws {
        let manager = try await bootstrappedManager()
        let honest = try TestPackBuilder.build(PackSpec(generation: 2000))
        harness.downloader.publish(
            try TestPackBuilder.build(
                PackSpec(generation: 2000, uncompressedSizeOverride: Int64(honest.databaseBytes.count + 4096))
            )
        )
        await #expect(throws: PackError.sizeMismatch) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Kaputte SQLite mit gültiger Signatur → databaseInvalid, alte Generation bleibt abfragbar")
    func corruptDatabase() async throws {
        let manager = try await bootstrappedManager()

        // a) Kein SQLite.
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, databaseBytes: Data(repeating: 0x5A, count: 8192)))
        )
        let garbageError = await packError { try await manager.checkForUpdate(force: true) }
        guard case .databaseInvalid = garbageError else {
            Issue.record("Erwartet databaseInvalid, erhalten \(String(describing: garbageError))")
            return
        }
        try await expectStillActive(manager)

        // b) Gültiger Header, beschädigte Seiten.
        var damaged = try TestPackBuilder.build(PackSpec(generation: 2000)).databaseBytes
        for offset in stride(from: 4096, to: damaged.count, by: 4096) {
            damaged.replaceSubrange(offset..<(offset + 64), with: Data(repeating: 0xA5, count: 64))
        }
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, databaseBytes: damaged)))
        let damagedError = await packError { try await manager.checkForUpdate(force: true) }
        guard case .databaseInvalid = damagedError else {
            Issue.record("Erwartet databaseInvalid, erhalten \(String(describing: damagedError))")
            return
        }
        try await expectStillActive(manager)
        let ids = try await manager.cameras.cameras(in: germanyRect, filter: unfiltered, limit: 10).map(\.id)
        #expect(Set(ids) == Set([101, 102, 103].map { Contracts.testKeys.cameraID(node: $0) }))
    }

    @Test("pack_meta passt nicht zum Manifest → metaMismatch")
    func metaMismatch() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, metaOverrides: ["generation": "1999"])))
        await #expect(throws: PackError.metaMismatch("generation")) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)

        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, recordCountOverride: 5)))
        await #expect(throws: PackError.metaMismatch("record_count")) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)

        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, metaOverrides: ["attribution": nil])))
        await #expect(throws: PackError.metaMismatch("attribution")) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Pfad mit ../ → invalidPath")
    func pathTraversal() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, path: "../DE-2000.lbpack")))
        await #expect(throws: PackError.invalidPath) { try await manager.checkForUpdate(force: true) }
        #expect(harness.downloader.downloadURLs.isEmpty)
        try await expectStillActive(manager)
    }

    @Test("manifest_version 2 bzw. pack_schema 3 → appUpdateRequired, keine Datenänderung")
    func appUpdateRequired() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, manifestVersion: 2)), etag: "\"v2\"")
        #expect(try await manager.checkForUpdate(force: true) == .appUpdateRequired)
        try await expectStillActive(manager)
        #expect(try harness.state().etag == nil)

        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, packSchema: 3, databaseSchema: 2))
        )
        #expect(try await manager.checkForUpdate(force: true) == .appUpdateRequired)
        try await expectStillActive(manager)
        #expect(await manager.lastSuccessfulCheck() == nil)
    }

    @Test("Pack-Schema 1 wird weiter gelesen: hint_policy = allowed, zone=traffic sperrt weiter")
    func readsSchema1Pack() async throws {
        let manager = try await bootstrappedManager()
        var traffic = TestCamera.synthetic(1, latitude: 52.520, longitude: 13.405)
        traffic.zone = 3
        var town = TestCamera.synthetic(2, latitude: 52.521, longitude: 13.406)
        town.zone = 1
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, cameras: [traffic, town], packSchema: 1))
        )
        let result = try await manager.checkForUpdate(force: true)
        guard case .updated(let info) = result else {
            Issue.record("Erwartet .updated, erhalten \(result)")
            return
        }
        #expect(info.packSchemaVersion == 1)

        let oldTraffic = try #require(try await manager.cameras.camera(id: CameraID(string: traffic.id)!))
        #expect(oldTraffic.zone == .traffic)
        #expect(oldTraffic.hintPolicy == .allowed)
        #expect(WarningPolicy.exclusion(for: oldTraffic) == .trafficZone)
        let oldTown = try #require(try await manager.cameras.camera(id: CameraID(string: town.id)!))
        #expect(oldTown.hintPolicy == .allowed)
        #expect(WarningPolicy.allows(oldTown))

        // Neustart öffnet die Schema-1-Generation erneut (verifyOpened mit Schema 1).
        let restarted = harness.makeManager()
        let reopened = try await restarted.bootstrap()
        #expect(reopened.generation == 2000 && reopened.packSchemaVersion == 1)
        #expect(try await restarted.cameras.count(in: germanyRect, filter: unfiltered) == 2)
    }

    @Test("Pack-Schema 2 ohne Spalte hint_policy → databaseInvalid, alte Generation bleibt")
    func schema2WithoutHintPolicyColumn() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000, packSchema: 2, databaseSchema: 1)))
        await #expect(throws: PackError.databaseInvalid("schema")) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Manifest mit nicht vertrauenswürdigem Schlüssel → untrustedKey")
    func untrustedManifest() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(
            try TestPackBuilder.build(PackSpec(generation: 2000, keyID: TestKeys.unknownKeyID))
        )
        await #expect(throws: PackError.untrustedKey(TestKeys.unknownKeyID)) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Zu wenig Speicher für das Update → insufficientStorage")
    func insufficientStorageForUpdate() async throws {
        _ = try await bootstrappedManager()
        // Neustart mit vollem Speicher: Öffnen geht, das Update nicht.
        let manager = harness.makeManager(availableCapacity: { _ in 1024 })
        _ = try await manager.bootstrap()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000)))
        await #expect(throws: PackError.insufficientStorage) { try await manager.checkForUpdate(force: true) }
        #expect(harness.downloader.downloadURLs.isEmpty)
        try await expectStillActive(manager)
    }

    @Test("Zustand nicht speicherbar → Update verworfen, Downgrade-Schutz unverändert")
    func stateWriteFailureKeepsOldGeneration() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000)))
        try harness.blockStateFile()
        await #expect(throws: (any Error).self) { try await manager.checkForUpdate(force: true) }
        #expect(await manager.activeInfo()?.generation == 1000)
        #expect(try await manager.cameras.count(in: germanyRect, filter: unfiltered) == 3)
        #expect(harness.installedGenerations() == [1000])
        #expect(harness.stagingContents().isEmpty)

        // Die höchste akzeptierte Generation wurde nicht erhöht: Ein älteres Manifest gilt weiter als neu.
        try harness.unblockStateFile()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 1500)))
        guard case .updated(let info) = try await manager.checkForUpdate(force: true) else {
            Issue.record("Erwartet .updated")
            return
        }
        #expect(info.generation == 1500)
        #expect(try harness.state().highestAcceptedGeneration == 1500)
    }

    @Test("Schreibfehler beim Download wegen vollem Speicher → insufficientStorage")
    func outOfSpaceDuringDownload() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000)))
        harness.downloader.setDownloadError(CocoaError(.fileWriteOutOfSpace))
        await #expect(throws: PackError.insufficientStorage) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)

        harness.downloader.setDownloadError(POSIXError(.ENOSPC))
        await #expect(throws: PackError.insufficientStorage) { try await manager.checkForUpdate(force: true) }
        try await expectStillActive(manager)
    }

    @Test("Abbruch während des Downloads lässt die alte Generation aktiv")
    func cancellationDuringDownload() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000)))
        harness.downloader.setDownloadDelay(.seconds(30))

        let task = Task { try await manager.checkForUpdate(force: true) }
        while harness.downloader.downloadURLs.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        let outcome = await task.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        try await expectStillActive(manager)

        // Danach funktioniert ein neuer Versuch normal.
        harness.downloader.setDownloadDelay(nil)
        guard case .updated(let info) = try await manager.checkForUpdate(force: true) else {
            Issue.record("Erwartet .updated nach Abbruch")
            return
        }
        #expect(info.generation == 2000)
    }

    @Test("Mehrere Updates nacheinander; parallele Aufrufe werden serialisiert")
    func serializedConcurrentChecks() async throws {
        let manager = try await bootstrappedManager()
        harness.downloader.publish(try TestPackBuilder.build(PackSpec(generation: 2000)))
        async let first = manager.checkForUpdate(force: true)
        async let second = manager.checkForUpdate(force: true)
        let results = try await [first, second]
        let updatedCount = results.filter { if case .updated = $0 { true } else { false } }.count
        #expect(updatedCount == 1)
        #expect(results.contains { if case .upToDate = $0 { true } else { false } })
        #expect(harness.installedGenerations() == [2000])
        #expect(harness.downloader.downloadURLs.count == 1)
    }
}

