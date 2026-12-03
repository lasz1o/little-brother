import Foundation
import LBDomain

/// Vertrauenswürdige Pack-Signierschlüssel (Ed25519, 32 Byte roh) je Key-ID.
public struct TrustStore: Sendable {
    public var trustedKeys: [String: Data]
    public var revokedKeyIDs: Set<String>

    public init(trustedKeys: [String: Data], revokedKeyIDs: Set<String> = []) {
        self.trustedKeys = trustedKeys
        self.revokedKeyIDs = revokedKeyIDs
    }

    /// Öffentlicher Schlüssel für `keyID`, sofern vertrauenswürdig und nicht widerrufen.
    public func key(for keyID: String) -> Data? {
        guard !revokedKeyIDs.contains(keyID) else { return nil }
        return trustedKeys[keyID]
    }
}

/// Harte Client-Grenzen; ein signiertes Manifest kann sie nicht aufheben (contracts/pack-format-v1.md §5).
public struct PackLimits: Sendable {
    public var maxEnvelopeBytes: Int
    public var maxCompressedBytes: Int64
    public var maxUncompressedBytes: Int64
    public var maxRecords: Int

    public init(
        maxEnvelopeBytes: Int = 64 * 1024,
        maxCompressedBytes: Int64 = 50 * 1024 * 1024,
        maxUncompressedBytes: Int64 = 256 * 1024 * 1024,
        maxRecords: Int = 2_000_000
    ) {
        self.maxEnvelopeBytes = maxEnvelopeBytes
        self.maxCompressedBytes = maxCompressedBytes
        self.maxUncompressedBytes = maxUncompressedBytes
        self.maxRecords = maxRecords
    }
}

public struct PackConfiguration: Sendable {
    public var countryCode: String
    /// Rekonstruierbarer Speicher, z. B. Application Support/Packs. Vom Backup ausgeschlossen,
    /// Dateischutz `completeUntilFirstUserAuthentication` (Hintergrundwarnungen bei gesperrtem Gerät).
    public var storageDirectory: URL
    /// Verzeichnis mit `seed-<country>.manifest.json` und der referenzierten Pack-Datei.
    public var seedDirectory: URL?
    /// Basis-URL für Updates; `nil` deaktiviert Netzwerkupdates vollständig.
    public var remoteBaseURL: URL?
    public var trustStore: TrustStore
    public var limits: PackLimits
    /// Mindestabstand automatischer Manifestprüfungen nach einer erfolgreichen Prüfung.
    public var automaticCheckInterval: TimeInterval
    /// Kürzeres Rückfallintervall nach einer fehlgeschlagenen Prüfung (z. B. Erststart ohne Netz).
    public var failedCheckRetryInterval: TimeInterval

    public init(
        countryCode: String = "DE",
        storageDirectory: URL,
        seedDirectory: URL?,
        remoteBaseURL: URL?,
        trustStore: TrustStore,
        limits: PackLimits = PackLimits(),
        automaticCheckInterval: TimeInterval = 24 * 60 * 60,
        failedCheckRetryInterval: TimeInterval = 15 * 60
    ) {
        self.countryCode = countryCode
        self.storageDirectory = storageDirectory
        self.seedDirectory = seedDirectory
        self.remoteBaseURL = remoteBaseURL
        self.trustStore = trustStore
        self.limits = limits
        self.automaticCheckInterval = automaticCheckInterval
        self.failedCheckRetryInterval = failedCheckRetryInterval
    }
}

public enum PackError: Error, Hashable, Sendable {
    case envelopeMalformed
    case untrustedKey(String)
    case purposeMismatch
    case badSignature
    case payloadMalformed(String)
    /// Manifest- oder Pack-Schema neuer als unterstützt: App-Update nötig, kein Datenverlust.
    case unsupportedVersion
    case countryMismatch
    case downgrade(current: Int64, offered: Int64)
    case invalidPath
    case limitExceeded(String)
    case sizeMismatch
    case hashMismatch
    case decompressionFailed
    case databaseInvalid(String)
    case metaMismatch(String)
    case seedMissing
    case updatesDisabled
    case network(String)
    case insufficientStorage
    case noActivePack
}

public enum PackUpdateResult: Hashable, Sendable {
    case upToDate(PackInfo)
    case updated(PackInfo)
    /// Automatische Prüfung übersprungen (Intervall noch nicht abgelaufen).
    case skipped
    case disabled
    case appUpdateRequired
}
