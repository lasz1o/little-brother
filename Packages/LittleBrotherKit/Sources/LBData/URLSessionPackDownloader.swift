import Foundation

/// `PackDownloading` über eine ephemere `URLSession`: ohne Cookies, Cache und Zugangsdaten,
/// nur HTTPS, Redirects nur auf denselben Host, Größengrenzen während des Ladens.
public final class URLSessionPackDownloader: PackDownloading {
    private let session: URLSession
    private let requestTimeout: TimeInterval

    public convenience init(requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 300) {
        self.init(requestTimeout: requestTimeout, resourceTimeout: resourceTimeout, protocolClasses: nil)
    }

    /// `protocolClasses` nur für Tests (URLProtocol-Attrappen).
    init(requestTimeout: TimeInterval, resourceTimeout: TimeInterval, protocolClasses: [AnyClass]?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.waitsForConnectivity = false
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        self.requestTimeout = requestTimeout
        session = URLSession(configuration: configuration, delegate: SameHostRedirectGuard(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func fetchManifest(from url: URL, etag: String?, maxBytes: Int) async throws -> ManifestFetchResult {
        var data = Data()
        let response = try await load(url, etag: etag, maxBytes: Int64(maxBytes), acceptsNotModified: true) { chunk in
            data.append(chunk)
        }
        guard let response else { return .notModified }
        return .fetched(data: data, etag: response.value(forHTTPHeaderField: "ETag"))
    }

    public func download(from url: URL, maxBytes: Int64, to destination: URL) async throws {
        let path = destination.path(percentEncoded: false)
        guard FileManager.default.createFile(atPath: path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }
            _ = try await load(url, etag: nil, maxBytes: maxBytes, acceptsNotModified: false) { chunk in
                try handle.write(contentsOf: chunk)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Lädt `url` streamend in `sink`. Liefert `nil` bei 304 (nur mit `acceptsNotModified`).
    private func load(
        _ url: URL,
        etag: String?,
        maxBytes: Int64,
        acceptsNotModified: Bool,
        sink: (Data) throws -> Void
    ) async throws -> HTTPURLResponse? {
        guard url.scheme?.lowercased() == "https", url.host() != nil else {
            throw PackError.network("Nur HTTPS erlaubt")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        request.httpShouldHandleCookies = false
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw PackError.network("Ungültige Antwort") }
            // Zusätzlich zum Redirect-Delegate: Die Antwort muss vom angefragten Host stammen.
            if let finalURL = http.url, !Self.isSameOrigin(url, finalURL) {
                throw PackError.network("Antwort von fremdem Host")
            }
            if http.statusCode == 304, acceptsNotModified { return nil }
            guard http.statusCode == 200 else { throw PackError.network("HTTP \(http.statusCode)") }
            if http.expectedContentLength > maxBytes { throw PackError.limitExceeded("download") }

            var received: Int64 = 0
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            var filled = 0
            for try await byte in bytes {
                received += 1
                guard received <= maxBytes else { throw PackError.limitExceeded("download") }
                buffer[filled] = byte
                filled += 1
                if filled == buffer.count {
                    try Task.checkCancellation()
                    try sink(Data(buffer))
                    filled = 0
                }
            }
            if filled > 0 { try sink(Data(buffer[0..<filled])) }
            return http
        } catch {
            throw Self.mapError(error)
        }
    }

    static func mapError(_ error: any Error) -> any Error {
        switch error {
        case is CancellationError, is PackError:
            return error
        case let urlError as URLError:
            switch urlError.code {
            case .cancelled: return CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return PackError.network("Keine Verbindung")
            case .timedOut: return PackError.network("Zeitüberschreitung")
            case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
                 .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                return PackError.network("TLS-Fehler")
            case .httpTooManyRedirects, .redirectToNonExistentLocation:
                return PackError.network("Unzulässige Weiterleitung")
            default:
                return PackError.network("URLError \(urlError.code.rawValue)")
            }
        default:
            // Datei- und Systemfehler beim Schreiben bleiben erhalten (z. B. voller Speicher).
            let domain = (error as NSError).domain
            if domain == NSCocoaErrorDomain || domain == NSPOSIXErrorDomain { return error }
            return PackError.network("Unbekannter Fehler")
        }
    }

    /// Redirects sind nur innerhalb desselben HTTPS-Hosts (inkl. Port) erlaubt.
    static func isSameOrigin(_ original: URL, _ target: URL) -> Bool {
        guard target.scheme?.lowercased() == "https", original.scheme?.lowercased() == "https",
              let originalHost = original.host()?.lowercased(), let targetHost = target.host()?.lowercased()
        else { return false }
        return originalHost == targetHost && (original.port ?? 443) == (target.port ?? 443)
    }
}

/// Lehnt Weiterleitungen auf andere Hosts ab; die 3xx-Antwort wird dann als Fehler gewertet.
private final class SameHostRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let original = task.originalRequest?.url, let target = request.url,
              URLSessionPackDownloader.isSameOrigin(original, target)
        else { return nil }
        return request
    }
}
