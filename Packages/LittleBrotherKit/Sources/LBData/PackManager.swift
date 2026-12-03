import Foundation
import LBDomain
import OSLog

/// Ergebnis eines bedingten Manifestabrufs.
public enum ManifestFetchResult: Sendable {
    case notModified
    case fetched(data: Data, etag: String?)
}

/// Netzwerkzugriff für Packs; in Tests ersetzbar. Implementierungen müssen Redirects auf
/// andere Hosts ablehnen und Größenlimits während des Ladens durchsetzen.
public protocol PackDownloading: Sendable {
    func fetchManifest(from url: URL, etag: String?, maxBytes: Int) async throws -> ManifestFetchResult
    func download(from url: URL, maxBytes: Int64, to destination: URL) async throws
}

/// Verwaltet installierte Pack-Generationen: Seed-Erstinstallation, Prüfung, Update und
/// atomarer Wechsel. Alle Dateioperationen laufen auf diesem Actor, nie auf dem Main Thread.
public actor PackManager {
    public let configuration: PackConfiguration
    /// Lesender Zugriff auf die jeweils aktive Generation; bleibt über Wechsel hinweg gültig.
    public nonisolated let cameras: any CameraQuerying

    private let store: SwitchableCameraStore
    private let storage: PackStorage
    private let clock: any WallClock
    private let availableCapacity: @Sendable (URL) -> Int64?
    private var downloader: (any PackDownloading)?

    private var state = PackState()
    private var stateLoaded = false
    private var active: ActivePack?

    /// Serialisiert Bootstrap, Update und Neuinstallation über `await`-Punkte hinweg.
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Reserve über den reinen Paketgrößen hinaus (Zustand, Dateisystem).
    private static let storageReserveBytes: Int64 = 4 * 1024 * 1024

    public init(
        configuration: PackConfiguration,
        downloader: (any PackDownloading)? = nil,
        clock: any WallClock = SystemWallClock()
    ) {
        self.init(
            configuration: configuration,
            downloader: downloader,
            clock: clock,
            availableCapacity: { PackStorage.availableCapacity(at: $0) }
        )
    }

    /// `availableCapacity` ist für Tests austauschbar.
    init(
        configuration: PackConfiguration,
        downloader: (any PackDownloading)?,
        clock: any WallClock,
        availableCapacity: @escaping @Sendable (URL) -> Int64?
    ) {
        self.configuration = configuration
        self.downloader = downloader
        self.clock = clock
        self.availableCapacity = availableCapacity
        storage = PackStorage(root: configuration.storageDirectory)
        let store = SwitchableCameraStore(UnavailableCameraStore())
        self.store = store
        cameras = store
    }

    /// Stellt eine aktive, geprüfte Generation sicher: vorhandene öffnen oder Seed installieren.
    /// Ein Seed mit höherer Generation (App-Update) ersetzt die aktive; ist die aktive
    /// Generation unbrauchbar, wird der Seed als Rückfall installiert.
    public func bootstrap() async throws -> PackInfo {
        await acquireLock()
        defer { releaseLock() }
        if let active { return active.info }
        try Task.checkCancellation()

        let country = try validatedCountry()
        try storage.prepare()
        loadStateIfNeeded()
        let seed = Result { try loadSeed(country: country) }

        if let generation = state.activeGeneration {
            do {
                let installed = try openInstalled(generation: generation, origin: state.origin ?? .downloaded, country: country)
                activateOpened(installed)
                if case .success(let seedPack) = seed, seedPack.manifest.generation > generation {
                    do {
                        _ = try installSeed(seedPack)
                    } catch {
                        Logger.pack.error("Neuerer Seed nicht installierbar: \(String(describing: error), privacy: .private)")
                    }
                }
                let current = active ?? installed
                storage.removeGenerations(except: current.generation)
                return current.info
            } catch PackError.untrustedKey {
                // Aktive Generation wurde mit einem inzwischen widerrufenen oder entfernten Schlüssel
                // signiert: Rückfall auf den Seed und Downgrade-Schutz auf die Seed-Generation
                // zurückverankern, damit ein Angreifer mit manipulierter hoher Generation keine
                // künftigen Updates mit dem Ersatzschlüssel blockiert.
                Logger.pack.error("Aktive Generation mit nicht mehr vertrauenswürdigem Schlüssel, Rückfall auf Seed")
                return try installSeed(try seed.get(), resetDowngradeFloor: true)
            } catch {
                Logger.pack.error("Aktive Generation unbrauchbar, Rückfall auf Seed: \(String(describing: error), privacy: .private)")
            }
        }
        return try installSeed(try seed.get())
    }

    /// Prüft höchstens einmal pro `automaticCheckInterval` (außer `force`) auf eine neue Generation.
    /// Nach einer fehlgeschlagenen Prüfung gilt nur das kürzere `failedCheckRetryInterval`.
    /// Bei jedem Fehler bleibt die bisherige Generation aktiv.
    public func checkForUpdate(force: Bool) async throws -> PackUpdateResult {
        guard let baseURL = configuration.remoteBaseURL else { return .disabled }
        await acquireLock()
        defer { releaseLock() }
        guard let current = active else { throw PackError.noActivePack }
        let country = try validatedCountry()

        let now = clock.now
        if !force {
            if let lastSuccess = state.lastSuccessfulCheckAt {
                let elapsed = now.timeIntervalSince(lastSuccess)
                if elapsed >= 0, elapsed < configuration.automaticCheckInterval { return .skipped }
            }
            if let lastCheck = state.lastCheckAt {
                let elapsed = now.timeIntervalSince(lastCheck)
                if elapsed >= 0, elapsed < configuration.failedCheckRetryInterval { return .skipped }
            }
        }
        state.lastCheckAt = now
        persistStateBestEffort()
        try Task.checkCancellation()

        let downloader = resolvedDownloader()
        let packsURL = baseURL.appending(path: "v1/packs/\(country)", directoryHint: .isDirectory)
        let fetchResult = try await downloader.fetchManifest(
            from: packsURL.appending(path: "manifest.json", directoryHint: .notDirectory),
            etag: state.etag,
            maxBytes: configuration.limits.maxEnvelopeBytes
        )
        try Task.checkCancellation()

        guard case .fetched(let envelope, let etag) = fetchResult else {
            state.lastSuccessfulCheckAt = now
            persistStateBestEffort()
            return .upToDate(current.info)
        }

        let manifest: PackManifest
        do {
            manifest = try verifiedManifest(envelope, country: country)
        } catch PackError.unsupportedVersion {
            return .appUpdateRequired
        }
        guard manifest.generation >= state.highestAcceptedGeneration else {
            throw PackError.downgrade(current: state.highestAcceptedGeneration, offered: manifest.generation)
        }
        if manifest.generation == current.generation {
            state.etag = etag
            state.lastSuccessfulCheckAt = now
            persistStateBestEffort()
            return .upToDate(current.info)
        }
        guard manifest.generation > current.generation else {
            throw PackError.downgrade(current: current.generation, offered: manifest.generation)
        }

        try ensureCapacity(bytes: manifest.pack.compressedSize + manifest.pack.uncompressedSize)
        let work = try storage.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let packFile = work.appending(path: "download.lbpack", directoryHint: .notDirectory)
        do {
            try await downloader.download(
                from: packsURL.appending(path: manifest.pack.path, directoryHint: .notDirectory),
                maxBytes: manifest.pack.compressedSize,
                to: packFile
            )
        } catch {
            throw Self.mapStorageError(error)
        }
        try Task.checkCancellation()
        try stage(manifest: manifest, envelope: envelope, packFile: packFile, into: work)
        try? FileManager.default.removeItem(at: packFile)
        try Task.checkCancellation()
        let info = try commit(staged: work, manifest: manifest, origin: .downloaded, etag: etag, checkedAt: now)
        Logger.pack.info("Pack-Update aktiviert: Generation \(manifest.generation, privacy: .private)")
        return .updated(info)
    }

    public func activeInfo() -> PackInfo? { active?.info }

    public func lastSuccessfulCheck() -> Date? {
        loadStateIfNeeded()
        return state.lastSuccessfulCheckAt
    }

    /// Belegter Speicher aller installierten Generationen in Bytes.
    public func storageSizeBytes() -> Int64 { storage.allocatedSize() }

    /// Verwirft heruntergeladene Generationen und installiert den Seed-Pack neu
    /// (Reparaturweg aus dem Fehlerbildschirm). Nutzerdaten sind nicht betroffen.
    /// Der Downgrade-Schutz (höchste akzeptierte Generation) bleibt erhalten.
    public func reinstallSeed() async throws -> PackInfo {
        await acquireLock()
        defer { releaseLock() }
        try Task.checkCancellation()
        let country = try validatedCountry()
        try storage.prepare()
        loadStateIfNeeded()
        return try installSeed(try loadSeed(country: country))
    }

    // MARK: - Installation

    private struct SeedPack {
        let manifest: PackManifest
        let envelope: Data
        let packURL: URL
    }

    private func loadSeed(country: String) throws -> SeedPack {
        guard let directory = configuration.seedDirectory else { throw PackError.seedMissing }
        let manifestURL = directory.appending(path: "seed-\(country).manifest.json", directoryHint: .notDirectory)
        guard let envelope = try? Data(contentsOf: manifestURL) else { throw PackError.seedMissing }
        let manifest = try verifiedManifest(envelope, country: country)
        let packURL = directory.appending(path: manifest.pack.path, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: packURL.path(percentEncoded: false)) else {
            throw PackError.seedMissing
        }
        return SeedPack(manifest: manifest, envelope: envelope, packURL: packURL)
    }

    /// Seed-Installation ist unabhängig von der höchsten akzeptierten Generation erlaubt
    /// (der Seed stammt aus dem signierten App-Bundle). Bei einem Schlüsselwiderruf wird
    /// der Downgrade-Schutz auf die vertrauenswürdige Seed-Generation zurückverankert.
    private func installSeed(_ seed: SeedPack, resetDowngradeFloor: Bool = false) throws -> PackInfo {
        try ensureCapacity(bytes: seed.manifest.pack.uncompressedSize)
        let work = try storage.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        try stage(manifest: seed.manifest, envelope: seed.envelope, packFile: seed.packURL, into: work)
        let info = try commit(
            staged: work,
            manifest: seed.manifest,
            origin: .bundled,
            etag: nil,
            checkedAt: nil,
            resetDowngradeFloor: resetDowngradeFloor
        )
        Logger.pack.info("Seed-Pack aktiviert: Generation \(seed.manifest.generation, privacy: .private)")
        return info
    }

    /// Schritte 4–6 aus contracts/pack-format-v1.md §5: Länge, SHA-256, begrenztes Entpacken,
    /// SQLite-Prüfung. Legt `camera.sqlite` und `manifest.json` in `work` ab.
    private func stage(manifest: PackManifest, envelope: Data, packFile: URL, into work: URL) throws {
        do {
            guard PackStorage.fileSize(at: packFile) == manifest.pack.compressedSize else { throw PackError.sizeMismatch }
            let digest = try PackFileProcessing.sha256(of: packFile)
            guard digest.byteCount == manifest.pack.compressedSize else { throw PackError.sizeMismatch }
            guard digest.hex == manifest.pack.sha256 else { throw PackError.hashMismatch }
            try Task.checkCancellation()

            let databaseURL = work.appending(path: PackStorage.databaseFileName, directoryHint: .notDirectory)
            let written = try PackFileProcessing.inflateRawDeflate(
                from: packFile,
                to: databaseURL,
                maxOutputBytes: min(manifest.pack.uncompressedSize, configuration.limits.maxUncompressedBytes)
            )
            guard written == manifest.pack.uncompressedSize else { throw PackError.sizeMismatch }
            try Task.checkCancellation()

            let database = try CameraDatabase(url: databaseURL, packSchema: manifest.pack.packSchema)
            defer { database.close() }
            try database.verifyInstallation(against: manifest)
            try PackStorage.writeProtected(
                envelope,
                to: work.appending(path: PackStorage.manifestFileName, directoryHint: .notDirectory)
            )
        } catch {
            throw Self.mapStorageError(error)
        }
    }

    /// Schritt 7: Zeiger atomar schreiben, Leser umschalten, alte Generation danach löschen.
    private func commit(
        staged: URL,
        manifest: PackManifest,
        origin: PackInfo.Origin,
        etag: String?,
        checkedAt: Date?,
        resetDowngradeFloor: Bool = false
    ) throws -> PackInfo {
        let generation = manifest.generation
        let target = storage.generationDirectory(generation)
        let fileManager = FileManager.default
        // Neuinstallation der aktiven Generation: deren Verzeichnis nur beiseitelegen, damit sie bei
        // einem Fehler aktiv bleibt (die offene Verbindung übersteht das Umbenennen). Ein Verzeichnis
        // einer inaktiven Generation gleicher Nummer ist ein Rest und wird verworfen.
        var displaced: URL?
        if active?.generation == generation {
            let aside = storage.stagingURL.appending(
                path: "previous-\(UUID().uuidString.lowercased())",
                directoryHint: .isDirectory
            )
            do {
                try fileManager.moveItem(at: target, to: aside)
            } catch {
                throw Self.mapStorageError(error)
            }
            displaced = aside
        } else {
            storage.removeGeneration(generation)
        }

        func rollBack() {
            storage.removeGeneration(generation)
            guard let displaced else { return }
            do {
                try fileManager.moveItem(at: displaced, to: target)
            } catch {
                Logger.pack.error("Bisherige Generation nicht wiederherstellbar: \(String(describing: error), privacy: .private)")
            }
        }

        let pack: ActivePack
        do {
            try fileManager.moveItem(at: staged, to: target)
            pack = try openPack(manifest: manifest, origin: origin)
        } catch {
            rollBack()
            throw Self.mapStorageError(error)
        }

        var newState = state
        newState.activeGeneration = generation
        newState.highestAcceptedGeneration = resetDowngradeFloor
            ? generation
            : max(newState.highestAcceptedGeneration, generation)
        newState.origin = origin
        newState.etag = etag
        if let checkedAt { newState.lastSuccessfulCheckAt = checkedAt }
        do {
            try storage.saveState(newState)
        } catch {
            pack.database.close()
            rollBack()
            throw Self.mapStorageError(error)
        }
        state = newState

        // Laufende Abfragen der bisherigen Datenbank enden noch auf ihr; gelöschte Dateien bleiben
        // bis zum Schließen lesbar.
        activateOpened(pack)
        if let displaced { try? fileManager.removeItem(at: displaced) }
        storage.removeGenerations(except: generation)
        return pack.info
    }

    private func activateOpened(_ pack: ActivePack) {
        let previous = active
        active = pack
        store.replace(with: pack.database)
        previous?.database.close()
    }

    private func openInstalled(generation: Int64, origin: PackInfo.Origin, country: String) throws -> ActivePack {
        guard let envelope = try? Data(contentsOf: storage.manifestURL(generation: generation)) else {
            throw PackError.databaseInvalid("manifest")
        }
        let manifest = try verifiedManifest(envelope, country: country)
        guard manifest.generation == generation else { throw PackError.metaMismatch("generation") }
        return try openPack(manifest: manifest, origin: origin)
    }

    private func openPack(manifest: PackManifest, origin: PackInfo.Origin) throws -> ActivePack {
        let url = storage.databaseURL(generation: manifest.generation)
        let database = try CameraDatabase(url: url, packSchema: manifest.pack.packSchema)
        do {
            try database.verifyOpened(against: manifest)
        } catch {
            database.close()
            throw error
        }
        let info = PackInfo(
            countryCode: manifest.country,
            generation: manifest.generation,
            packSchemaVersion: manifest.pack.packSchema,
            createdAt: manifest.createdAt,
            sourceSnapshotAt: manifest.source.snapshotAt,
            recordCount: manifest.pack.recordCount,
            license: manifest.source.license,
            attribution: manifest.source.attribution,
            sizeBytes: PackStorage.fileSize(at: url),
            origin: origin
        )
        return ActivePack(manifest: manifest, database: database, info: info)
    }

    private func verifiedManifest(_ envelope: Data, country: String) throws -> PackManifest {
        let payload = try SignedEnvelope.verify(
            envelope,
            purpose: SignedEnvelope.manifestPurpose,
            trustStore: configuration.trustStore,
            maxBytes: configuration.limits.maxEnvelopeBytes
        )
        return try PackManifest.decode(payload, expectedCountry: country, limits: configuration.limits)
    }

    // MARK: - Hilfen

    private func validatedCountry() throws -> String {
        let code = configuration.countryCode
        guard code.utf8.count == 2,
              code.utf8.allSatisfy({ (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) })
        else { throw PackError.countryMismatch }
        return code
    }

    private func ensureCapacity(bytes: Int64) throws {
        guard let available = availableCapacity(storage.root) else { return }
        guard available >= bytes + Self.storageReserveBytes else { throw PackError.insufficientStorage }
    }

    private func resolvedDownloader() -> any PackDownloading {
        if let downloader { return downloader }
        let created = URLSessionPackDownloader()
        downloader = created
        return created
    }

    private func loadStateIfNeeded() {
        guard !stateLoaded else { return }
        stateLoaded = true
        do {
            state = try storage.loadState() ?? PackState()
        } catch {
            // Unlesbarer Zustand: neu aufbauen, Downgrade-Schutz aus vorhandenen Generationen ableiten.
            Logger.pack.error("Pack-Zustand unlesbar, wird neu aufgebaut")
            state = PackState()
            state.highestAcceptedGeneration = storage.installedGenerations().max() ?? 0
        }
    }

    private func persistStateBestEffort() {
        do {
            try storage.saveState(state)
        } catch {
            Logger.pack.error("Pack-Zustand nicht gespeichert: \(String(describing: error), privacy: .private)")
        }
    }

    private static func mapStorageError(_ error: any Error) -> any Error {
        let nsError = error as NSError
        let outOfSpace = (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileWriteOutOfSpace.rawValue)
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC))
        return outOfSpace ? PackError.insufficientStorage : error
    }

    private func acquireLock() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseLock() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Aktive, geöffnete Generation.
private struct ActivePack: Sendable {
    let manifest: PackManifest
    let database: CameraDatabase
    let info: PackInfo

    var generation: Int64 { manifest.generation }
}

/// Platzhalter, solange kein Pack aktiv ist.
struct UnavailableCameraStore: CameraQuerying {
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
