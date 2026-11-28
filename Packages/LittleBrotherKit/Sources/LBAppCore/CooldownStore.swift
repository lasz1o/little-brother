import Foundation
import LBDomain
import Synchronization

/// Speichert den Cooldown-Zustand über Prozessgrenzen (Hintergrundstarts) hinweg.
public protocol CooldownPersisting: Sendable {
    /// Liefert den gespeicherten Zustand ohne abgelaufene Einträge; bei Fehlern einen leeren Zustand.
    func load(now: Date) -> CooldownState
    func save(_ state: CooldownState, now: Date) throws
    func removeAll() throws
}

/// JSON-Datei in Application Support/Warnings mit nur Kamera-ID und Ablaufzeit.
/// Dateischutz `completeUntilFirstUserAuthentication` (Hinweise bei gesperrtem Gerät), kein Backup.
public struct CooldownStore: CooldownPersisting {
    public let directory: URL

    public init(directory: URL = CooldownStore.defaultDirectory) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Warnings", directoryHint: .isDirectory)
    }

    public var fileURL: URL { directory.appending(path: "cooldowns.json", directoryHint: .notDirectory) }

    private struct File: Codable {
        struct Entry: Codable {
            var id: String
            var expiresAt: Date
        }

        var version: Int
        var cameras: [Entry]
        /// Ende der globalen Drosselung; ebenfalls nur ein Ablaufzeitpunkt.
        var throttleUntil: Date?
    }

    public func load(now: Date) -> CooldownState {
        guard let data = try? Data(contentsOf: fileURL) else { return CooldownState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let file = try? decoder.decode(File.self, from: data), file.version == 1 else { return CooldownState() }
        var expiries: [CameraID: Date] = [:]
        for entry in file.cameras {
            if let id = CameraID(string: entry.id) { expiries[id] = entry.expiresAt }
        }
        var state = CooldownState(
            expiries: expiries,
            lastAlertAt: file.throttleUntil.map { $0.addingTimeInterval(-WarningEvaluator.globalThrottle) }
        )
        state.purgeExpired(now: now)
        return state
    }

    public func save(_ state: CooldownState, now: Date) throws {
        var state = state
        state.purgeExpired(now: now)
        guard !state.isEmpty else {
            try removeAll()
            return
        }
        let file = File(
            version: 1,
            cameras: state.expiries
                .map { File.Entry(id: $0.key.description, expiresAt: $0.value) }
                .sorted { $0.id < $1.id },
            throttleUntil: state.lastAlertAt.map { $0.addingTimeInterval(WarningEvaluator.globalThrottle) }
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(file)
        try prepareDirectory()
        #if os(iOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    public func removeAll() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    private func prepareDirectory() throws {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

/// Flüchtiger Cooldown-Speicher für Fixture-Modus, Previews und Tests.
public final class InMemoryCooldownStore: CooldownPersisting {
    private let state = Mutex(CooldownState())

    public init() {}

    public func load(now: Date) -> CooldownState {
        var current = state.withLock { $0 }
        current.purgeExpired(now: now)
        return current
    }

    public func save(_ newState: CooldownState, now: Date) throws {
        var newState = newState
        newState.purgeExpired(now: now)
        state.withLock { $0 = newState }
    }

    public func removeAll() throws {
        state.withLock { $0 = CooldownState() }
    }
}
