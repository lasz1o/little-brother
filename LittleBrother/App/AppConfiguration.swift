import Foundation
import LBData

/// Build- und Umgebungswerte. Signierschlüssel: siehe docs/operations/pack-signing.md.
enum AppConfiguration {
    static let countryCode = "DE"

    /// Basis-URL für Pack-Updates aus `LBPackBaseURL` (Build-Setting `LB_PACK_BASE_URL`).
    /// Leer bedeutet: keine Netzwerkupdates, nur der Seed-Pack. Debug und Release setzen
    /// `https://packs.little-brother.de`.
    static var packBaseURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "LBPackBaseURL") as? String,
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme == "https"
        else { return nil }
        return url
    }

    /// Basis-URL der OSM-API für Meldungen aus `LBOSMAPIBaseURL` (Build-Setting `LB_OSM_API_BASE_URL`).
    /// Debug-Builds zeigen auf den Dev-Server, Release auf die Produktions-API; fehlt der Wert, gilt
    /// die Produktions-API. Nur HTTPS.
    static var osmAPIBaseURL: URL {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "LBOSMAPIBaseURL") as? String,
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme == "https", url.host() != nil
        else { return URLSessionOSMNoteClient.productionBaseURL }
        return url
    }

    /// Versionsnummer für den User-Agent, z. B. „1.0.0“ (ohne Build).
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func packConfiguration() -> PackConfiguration {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PackConfiguration(
            countryCode: countryCode,
            storageDirectory: support.appending(path: "Packs", directoryHint: .isDirectory),
            seedDirectory: Bundle.main.resourceURL,
            remoteBaseURL: packBaseURL,
            trustStore: TrustedPackKeys.trustStore
        )
    }
}
