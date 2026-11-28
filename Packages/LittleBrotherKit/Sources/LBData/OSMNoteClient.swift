import Foundation
import LBDomain

/// Bestätigung von OpenStreetMap: Note-ID und öffentliche Seite der Note.
public struct OSMNoteReceipt: Hashable, Sendable {
    public var id: Int64
    public var webURL: URL

    public init(id: Int64, webURL: URL) {
        self.id = id
        self.webURL = webURL
    }
}

/// Fehler beim Anlegen einer Note. Texte erzeugt die Oberfläche; hier nur die Art.
public enum OSMNoteError: Error, Hashable, Sendable {
    /// Keine Verbindung (offline, Host nicht erreichbar); die Anfrage hat den Server nicht erreicht.
    case offline
    /// Verbindung während des Sendens abgebrochen; die Note kann trotzdem angelegt worden sein.
    case connectionLost
    /// Zeitüberschreitung; die Note kann trotzdem angelegt worden sein.
    case timedOut
    /// HTTP 429.
    case rateLimited
    /// HTTP 403: anonyme Notes an diesem Ort gesperrt (Moderationszone) oder Zugang gesperrt.
    case forbidden
    /// Übrige 4xx, z. B. 400 bei fehlendem Text.
    case rejected(status: Int)
    /// 5xx, z. B. Wartung (503).
    case serverError(status: Int)
    /// 2xx ohne lesbare Note-ID; die Note kann trotzdem angelegt worden sein.
    case invalidResponse
    /// TLS- oder Zertifikatsfehler, Weiterleitung oder unsichere Basis-URL.
    case insecureConnection
    case other

    /// `true`, wenn OpenStreetMap die Note möglicherweise schon angelegt hat. Dann warnt die
    /// Oberfläche vor einem erneuten Versuch (Duplikat).
    public var mayHaveBeenCreated: Bool {
        self == .timedOut || self == .invalidResponse || self == .connectionLost
    }
}

/// Legt eine anonyme Note an. Implementierungen senden genau einmal und wiederholen nie selbst.
public protocol OSMNoteSubmitting: Sendable {
    func submit(_ note: OSMNoteDraft) async throws(OSMNoteError) -> OSMNoteReceipt
}

/// Anonymer Client für `POST /api/0.6/notes.json` (wiki.openstreetmap.org/wiki/API_v0.6#Create_a_new_note:_Create:_POST_/api/0.6/notes).
/// Ephemere `URLSession` ohne Cookies, Cache und Zugangsdaten, nur HTTPS, keine Weiterleitungen,
/// eigener User-Agent. Die Antwort ist ein GeoJSON-Feature mit `properties.id`.
public final class URLSessionOSMNoteClient: OSMNoteSubmitting {
    /// Produktions-API; Entwicklung nur gegen `https://master.apis.dev.openstreetmap.org`.
    public static let productionBaseURL = URL(string: "https://api.openstreetmap.org")!
    /// Antworten sind wenige hundert Byte groß.
    static let maxResponseBytes = 64 * 1024

    private let baseURL: URL
    private let userAgent: String
    private let session: URLSession

    public convenience init(baseURL: URL = productionBaseURL, appVersion: String, requestTimeout: TimeInterval = 20) {
        self.init(baseURL: baseURL, appVersion: appVersion, requestTimeout: requestTimeout, protocolClasses: nil)
    }

    /// `protocolClasses` nur für Tests (URLProtocol-Attrappen).
    init(baseURL: URL, appVersion: String, requestTimeout: TimeInterval, protocolClasses: [AnyClass]?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout * 2
        configuration.waitsForConnectivity = false
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        self.baseURL = baseURL
        userAgent = Self.userAgent(appVersion: appVersion)
        session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    static func userAgent(appVersion: String) -> String {
        "LittleBrother/\(appVersion) (iOS)"
    }

    public func submit(_ note: OSMNoteDraft) async throws(OSMNoteError) -> OSMNoteReceipt {
        let request = try makeRequest(for: note)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Self.mapError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw .invalidResponse }
        switch http.statusCode {
        case 200..<300:
            guard data.count <= Self.maxResponseBytes, let id = Self.noteID(from: data) else { throw .invalidResponse }
            return OSMNoteReceipt(id: id, webURL: Self.webURL(forNote: id, apiBaseURL: baseURL))
        case 300..<400: throw .insecureConnection
        case 403: throw .forbidden
        case 429: throw .rateLimited
        case 400..<500: throw .rejected(status: http.statusCode)
        default: throw .serverError(status: http.statusCode)
        }
    }

    /// `POST {base}/api/0.6/notes.json` mit `lat`, `lon`, `text` als
    /// `application/x-www-form-urlencoded` im Body.
    func makeRequest(for note: OSMNoteDraft) throws(OSMNoteError) -> URLRequest {
        guard baseURL.scheme?.lowercased() == "https", baseURL.host() != nil else { throw .insecureConnection }
        guard note.coordinate.isValid, !note.text.isEmpty else { throw .rejected(status: 400) }
        let url = baseURL.appending(path: "api/0.6/notes.json")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(Self.formBody([
            ("lat", Self.coordinateString(note.coordinate.latitude)),
            ("lon", Self.coordinateString(note.coordinate.longitude)),
            ("text", note.text),
        ]).utf8)
        return request
    }

    /// Punkt als Dezimaltrennzeichen, unabhängig von der Gerätesprache.
    static func coordinateString(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...7)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// Formular-Kodierung; alles außer den nicht reservierten Zeichen (RFC 3986) wird prozentkodiert.
    static func formBody(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "-._~")
        return fields
            .map { key, value in
                let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                return "\(key)=\(encoded)"
            }
            .joined(separator: "&")
    }

    /// GeoJSON-Feature der API: `{"type":"Feature","geometry":…,"properties":{"id":123,…}}`.
    static func noteID(from data: Data) -> Int64? {
        struct Feature: Decodable {
            struct Properties: Decodable { var id: Int64 }
            var properties: Properties
        }
        guard let id = try? JSONDecoder().decode(Feature.self, from: data).properties.id, id > 0 else { return nil }
        return id
    }

    /// Öffentliche Seite der Note: Für die Produktions-API `www.openstreetmap.org`, sonst derselbe Host
    /// (der Dev-Server stellt API und Website unter einer Adresse bereit).
    static func webURL(forNote id: Int64, apiBaseURL: URL) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        let host = apiBaseURL.host()?.lowercased() ?? ""
        components.host = host == "api.openstreetmap.org" ? "www.openstreetmap.org" : host
        components.port = apiBaseURL.port
        components.path = "/note/\(id)"
        return components.url ?? URL(string: "https://www.openstreetmap.org/note/\(id)")!
    }

    static func mapError(_ error: any Error) -> OSMNoteError {
        guard let urlError = error as? URLError else { return .other }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return .offline
        // Abbruch nach dem Verbindungsaufbau: Der POST kann OpenStreetMap schon erreicht haben.
        case .networkConnectionLost:
            return .connectionLost
        case .timedOut:
            return .timedOut
        case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected,
             .httpTooManyRedirects, .redirectToNonExistentLocation:
            return .insecureConnection
        default:
            return .other
        }
    }
}

/// Ein POST wird nie weitergeleitet; eine 3xx-Antwort gilt als Fehler.
private final class RejectRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
