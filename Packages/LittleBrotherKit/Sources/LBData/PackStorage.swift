import Foundation
import LBDomain

/// Persistenter Zustand außerhalb der Pack-Dateien (u. a. Downgrade-Schutz).
struct PackState: Codable, Hashable, Sendable {
    var formatVersion = 1
    var activeGeneration: Int64?
    /// Höchste je akzeptierte Generation; kleinere Manifeste werden abgelehnt.
    var highestAcceptedGeneration: Int64 = 0
    var origin: PackInfo.Origin?
    /// ETag des zuletzt erfolgreich verarbeiteten Manifests.
    var etag: String?
    var lastCheckAt: Date?
    var lastSuccessfulCheckAt: Date?
}

/// Dateilayout unter `storageDirectory`:
/// `state.json`, `gen-<N>/camera.sqlite` + `gen-<N>/manifest.json`, `staging/` für Temporäres.
struct PackStorage: Sendable {
    static let databaseFileName = "camera.sqlite"
    static let manifestFileName = "manifest.json"
    private static let generationPrefix = "gen-"

    let root: URL

    var stateURL: URL { root.appending(path: "state.json", directoryHint: .notDirectory) }
    var stagingURL: URL { root.appending(path: "staging", directoryHint: .isDirectory) }

    func generationDirectory(_ generation: Int64) -> URL {
        root.appending(path: "\(Self.generationPrefix)\(generation)", directoryHint: .isDirectory)
    }

    func databaseURL(generation: Int64) -> URL {
        generationDirectory(generation).appending(path: Self.databaseFileName, directoryHint: .notDirectory)
    }

    func manifestURL(generation: Int64) -> URL {
        generationDirectory(generation).appending(path: Self.manifestFileName, directoryHint: .notDirectory)
    }

    /// Legt die Verzeichnisse an, schließt sie vom Backup aus und leert `staging/`.
    func prepare() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true, attributes: Self.protectionAttributes)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var rootURL = root
        try rootURL.setResourceValues(excluded)
        if fileManager.fileExists(atPath: stagingURL.path(percentEncoded: false)) {
            try fileManager.removeItem(at: stagingURL)
        }
        try fileManager.createDirectory(
            at: stagingURL,
            withIntermediateDirectories: true,
            attributes: Self.protectionAttributes
        )
    }

    /// Neues, leeres Arbeitsverzeichnis unter `staging/`.
    func makeStagingDirectory() throws -> URL {
        let url = stagingURL.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: Self.protectionAttributes)
        return url
    }

    /// `nil`, wenn keine Zustandsdatei existiert. Wirft bei unlesbarem Inhalt.
    func loadState() throws -> PackState? {
        guard FileManager.default.fileExists(atPath: stateURL.path(percentEncoded: false)) else { return nil }
        let data = try Data(contentsOf: stateURL)
        return try JSONDecoder().decode(PackState.self, from: data)
    }

    /// Schreibt den Zustand atomar (temporäre Datei + Umbenennen).
    func saveState(_ state: PackState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try Self.writeProtected(try encoder.encode(state), to: stateURL)
    }

    /// Generationen, für die ein Verzeichnis existiert.
    func installedGenerations() -> [Int64] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.compactMap { name in
            guard name.hasPrefix(Self.generationPrefix) else { return nil }
            return Int64(name.dropFirst(Self.generationPrefix.count))
        }
        .sorted()
    }

    func removeGeneration(_ generation: Int64) {
        try? FileManager.default.removeItem(at: generationDirectory(generation))
    }

    /// Entfernt alle Generationsverzeichnisse außer `kept`.
    func removeGenerations(except kept: Int64?) {
        for generation in installedGenerations() where generation != kept {
            removeGeneration(generation)
        }
    }

    /// Belegter Speicher aller Dateien unterhalb von `root`.
    func allocatedSize() -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// Freier Speicher für wichtige Daten auf dem Volume von `root`, falls ermittelbar.
    static func availableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Über `URLResourceValues` statt `attributesOfItem`, das auch Zeitstempel liest (Required-Reason-API).
    static func fileSize(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    /// Dateischutz bis zur ersten Entsperrung, damit Hinweise bei gesperrtem Gerät funktionieren.
    static var protectionAttributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        nil
        #endif
    }

    static func writeProtected(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }
}
