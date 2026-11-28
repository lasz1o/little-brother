import Foundation
import Synchronization
import Testing
@testable import LBData

/// URLProtocol-Attrappe; Antworten je absoluter URL, damit parallele Tests sich nicht stören.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
    }

    static let routes = Mutex<[String: Response]>([:])
    static let receivedHeaders = Mutex<[String: [String: String]]>([:])

    static func register(_ url: URL, _ response: Response) {
        routes.withLock { $0[url.absoluteString] = response }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let response = Self.routes.withLock({ $0[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        Self.receivedHeaders.withLock { $0[url.absoluteString] = request.allHTTPHeaderFields ?? [:] }
        let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        if (300..<400).contains(response.status), let location = response.headers["Location"], let target = URL(string: location) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: http)
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("URLSessionPackDownloader")
struct URLSessionPackDownloaderTests {
    let downloader = URLSessionPackDownloader(requestTimeout: 10, resourceTimeout: 20, protocolClasses: [StubURLProtocol.self])
    let directory = TemporaryDirectory()

    private func uniqueURL(_ name: String, host: String = "packs.example.test") -> URL {
        URL(string: "https://\(host)/\(UUID().uuidString)/\(name)")!
    }

    @Test("Manifest mit ETag; If-None-Match wird gesendet; 304 → notModified")
    func manifestWithETag() async throws {
        let url = uniqueURL("manifest.json")
        StubURLProtocol.register(url, .init(status: 200, headers: ["ETag": "\"abc\""], body: Data("{}".utf8)))
        guard case .fetched(let data, let etag) = try await downloader.fetchManifest(from: url, etag: nil, maxBytes: 1024) else {
            Issue.record("Erwartet .fetched")
            return
        }
        #expect(data == Data("{}".utf8))
        #expect(etag == "\"abc\"")

        StubURLProtocol.register(url, .init(status: 304))
        let second = try await downloader.fetchManifest(from: url, etag: "\"abc\"", maxBytes: 1024)
        guard case .notModified = second else {
            Issue.record("Erwartet .notModified")
            return
        }
        let headers = StubURLProtocol.receivedHeaders.withLock { $0[url.absoluteString] } ?? [:]
        #expect(headers["If-None-Match"] == "\"abc\"")
        #expect(headers["Cookie"] == nil)
    }

    @Test("HTTP-Fehler → PackError.network ohne URL im Text")
    func httpErrors() async throws {
        let url = uniqueURL("manifest.json")
        StubURLProtocol.register(url, .init(status: 404))
        await #expect(throws: PackError.network("HTTP 404")) {
            try await downloader.fetchManifest(from: url, etag: nil, maxBytes: 1024)
        }
        // 304 ist nur beim Manifest eine gültige Antwort.
        StubURLProtocol.register(url, .init(status: 304))
        await #expect(throws: PackError.network("HTTP 304")) {
            try await downloader.download(from: url, maxBytes: 1024, to: directory.url.appending(path: "x"))
        }
    }

    @Test("Nur HTTPS")
    func httpsOnly() async throws {
        await #expect(throws: PackError.network("Nur HTTPS erlaubt")) {
            try await downloader.fetchManifest(from: URL(string: "http://packs.example.test/m.json")!, etag: nil, maxBytes: 10)
        }
    }

    @Test("Größengrenze während des Ladens; Teildatei wird entfernt")
    func sizeLimit() async throws {
        let url = uniqueURL("DE-1.lbpack")
        let body = Data(repeating: 7, count: 200_000)
        StubURLProtocol.register(url, .init(status: 200, body: body))
        let destination = directory.url.appending(path: "pack.lbpack")

        try await downloader.download(from: url, maxBytes: 200_000, to: destination)
        #expect(try Data(contentsOf: destination) == body)

        await #expect(throws: PackError.limitExceeded("download")) {
            try await downloader.download(from: url, maxBytes: 199_999, to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))

        await #expect(throws: PackError.limitExceeded("download")) {
            try await downloader.fetchManifest(from: url, etag: nil, maxBytes: 1000)
        }
    }

    @Test("Redirect auf fremden Host wird nicht verfolgt")
    func rejectsCrossHostRedirect() async throws {
        let url = uniqueURL("manifest.json")
        let foreign = uniqueURL("manifest.json", host: "evil.example.test")
        StubURLProtocol.register(url, .init(status: 302, headers: ["Location": foreign.absoluteString]))
        StubURLProtocol.register(foreign, .init(status: 200, body: Data("{}".utf8)))
        let error = await packError { try await downloader.fetchManifest(from: url, etag: nil, maxBytes: 1024) }
        guard case .network = error else {
            Issue.record("Erwartet network-Fehler, erhalten \(String(describing: error))")
            return
        }
        #expect(StubURLProtocol.receivedHeaders.withLock { $0[foreign.absoluteString] } == nil)
    }

    @Test(
        "Gleicher Ursprung für Redirects",
        arguments: [
            ("https://a.example/x", "https://a.example/y", true),
            ("https://a.example/x", "https://A.EXAMPLE/y", true),
            ("https://a.example/x", "https://a.example:443/y", true),
            ("https://a.example/x", "https://b.example/y", false),
            ("https://a.example/x", "http://a.example/y", false),
            ("https://a.example/x", "https://a.example:8443/y", false),
            ("https://a.example/x", "https://a.example.evil.test/y", false),
        ]
    )
    func sameOrigin(original: String, target: String, allowed: Bool) {
        #expect(URLSessionPackDownloader.isSameOrigin(URL(string: original)!, URL(string: target)!) == allowed)
    }

    @Test("Fehlerabbildung")
    func errorMapping() {
        #expect(URLSessionPackDownloader.mapError(URLError(.timedOut)) as? PackError == .network("Zeitüberschreitung"))
        #expect(URLSessionPackDownloader.mapError(URLError(.notConnectedToInternet)) as? PackError == .network("Keine Verbindung"))
        #expect(URLSessionPackDownloader.mapError(URLError(.cancelled)) is CancellationError)
        #expect(URLSessionPackDownloader.mapError(PackError.hashMismatch) as? PackError == .hashMismatch)
        // Schreibfehler bleiben erhalten, damit der PackManager „Speicher voll“ erkennt.
        #expect(URLSessionPackDownloader.mapError(POSIXError(.ENOSPC)) is POSIXError)
        #expect(URLSessionPackDownloader.mapError(CocoaError(.fileWriteOutOfSpace)) is CocoaError)
        #expect(URLSessionPackDownloader.mapError(URLError(.badServerResponse)) as? PackError == .network("URLError -1011"))
    }
}
