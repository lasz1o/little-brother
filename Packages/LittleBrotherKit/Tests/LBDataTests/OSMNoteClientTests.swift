import Foundation
import LBDomain
import Synchronization
import Testing
@testable import LBData

/// URLProtocol-Attrappe für Notes; Antworten je Host, damit parallele Tests sich nicht stören.
/// Es geht nie eine Anfrage ins Netz.
final class NoteStubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case http(status: Int, headers: [String: String] = [:], body: Data = Data())
        case failure(URLError.Code)
    }

    struct Received: Sendable {
        var method: String?
        var url: URL?
        var headers: [String: String]
        var body: Data
    }

    static let replies = Mutex<[String: Reply]>([:])
    static let received = Mutex<[String: [Received]]>([:])

    static func register(host: String, _ reply: Reply) {
        replies.withLock { $0[host] = reply }
    }

    static func requests(host: String) -> [Received] {
        received.withLock { $0[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let reply = Self.replies.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let entry = Received(
            method: request.httpMethod,
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Self.read(request.httpBodyStream)
        )
        Self.received.withLock { $0[host, default: []].append(entry) }
        switch reply {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .http(let status, let headers, let body):
            let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// URLSession reicht den Body an URLProtocol als Stream weiter.
    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite("OSM-Notes-Client")
struct OSMNoteClientTests {
    private let note = OSMNoteDraft(
        coordinate: Coordinate(latitude: 52.52, longitude: 13.405),
        text: "Fehlende Überwachungskamera (gemeldet über die App LittleBrother).\nBeschreibung: A & B = 100% #1\n#LittleBrother"
    )

    /// Eigener, nie auflösbarer Host je Test.
    private func makeClient(host: String = "\(UUID().uuidString.lowercased()).notes.example.test") -> (URLSessionOSMNoteClient, String) {
        let client = URLSessionOSMNoteClient(
            baseURL: URL(string: "https://\(host)")!,
            appVersion: "1.0.0",
            requestTimeout: 5,
            protocolClasses: [NoteStubURLProtocol.self]
        )
        return (client, host)
    }

    private static let successBody = Data("""
        {"type":"Feature","geometry":{"type":"Point","coordinates":[13.405,52.52]},
         "properties":{"id":4242,"url":"https://api.openstreetmap.org/api/0.6/notes/4242.json",
         "date_created":"2026-10-29 12:00:00 UTC","status":"open","comments":[]}}
        """.utf8)

    @Test("Anfrage: POST /api/0.6/notes.json, Formular-Body, User-Agent, keine Cookies")
    func requestShape() async throws {
        let (client, host) = makeClient()
        NoteStubURLProtocol.register(host: host, .http(status: 200, body: Self.successBody))
        _ = try await client.submit(note)

        let request = try #require(NoteStubURLProtocol.requests(host: host).first)
        #expect(request.method == "POST")
        #expect(request.url?.absoluteString == "https://\(host)/api/0.6/notes.json")
        #expect(request.headers["Content-Type"] == "application/x-www-form-urlencoded; charset=utf-8")
        #expect(request.headers["Accept"] == "application/json")
        #expect(request.headers["User-Agent"] == "LittleBrother/1.0.0 (iOS)")
        #expect(request.headers["Cookie"] == nil)
        #expect(request.headers["Authorization"] == nil)

        let body = try #require(String(data: request.body, encoding: .utf8))
        var components = URLComponents()
        components.percentEncodedQuery = body
        let fields = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(fields == ["lat": "52.52", "lon": "13.405", "text": note.text])
        #expect(!body.contains("+"), "Leerzeichen werden als %20 kodiert, nicht als +")
    }

    @Test("Erfolg: Note-ID aus properties.id, Link auf www.openstreetmap.org")
    func successReceipt() async throws {
        let (client, host) = makeClient()
        NoteStubURLProtocol.register(host: host, .http(status: 200, body: Self.successBody))
        let receipt = try await client.submit(note)
        #expect(receipt.id == 4242)
        #expect(receipt.webURL.absoluteString == "https://\(host)/note/4242")
        #expect(URLSessionOSMNoteClient.webURL(forNote: 4242, apiBaseURL: URLSessionOSMNoteClient.productionBaseURL)
            .absoluteString == "https://www.openstreetmap.org/note/4242")
        #expect(URLSessionOSMNoteClient.webURL(forNote: 7, apiBaseURL: URL(string: "https://master.apis.dev.openstreetmap.org")!)
            .absoluteString == "https://master.apis.dev.openstreetmap.org/note/7")
    }

    @Test(
        "HTTP-Status → Fehlerart",
        arguments: [
            (400, OSMNoteError.rejected(status: 400)),
            (403, .forbidden),
            (404, .rejected(status: 404)),
            (405, .rejected(status: 405)),
            (429, .rateLimited),
            (500, .serverError(status: 500)),
            (503, .serverError(status: 503)),
            (302, .insecureConnection),
        ]
    )
    func statusMapping(status: Int, expected: OSMNoteError) async {
        let (client, host) = makeClient()
        NoteStubURLProtocol.register(host: host, .http(status: status, headers: status == 302 ? ["Location": "https://evil.example.test/"] : [:]))
        await #expect(throws: expected) { try await client.submit(note) }
        // Genau ein Versuch, keine automatische Wiederholung.
        #expect(NoteStubURLProtocol.requests(host: host).count == 1)
    }

    @Test("2xx ohne lesbare Note-ID → invalidResponse (möglicherweise trotzdem angelegt)")
    func invalidResponse() async {
        for body in ["", "{}", "<osm/>", #"{"properties":{"id":0}}"#] {
            let (client, host) = makeClient()
            NoteStubURLProtocol.register(host: host, .http(status: 200, body: Data(body.utf8)))
            await #expect(throws: OSMNoteError.invalidResponse) { try await client.submit(note) }
        }
        #expect(OSMNoteError.invalidResponse.mayHaveBeenCreated)
        #expect(OSMNoteError.timedOut.mayHaveBeenCreated)
        #expect(!OSMNoteError.offline.mayHaveBeenCreated)
        #expect(OSMNoteError.connectionLost.mayHaveBeenCreated)
    }

    @Test("Verbindungsfehler", arguments: [
        (URLError.Code.notConnectedToInternet, OSMNoteError.offline),
        (.networkConnectionLost, .connectionLost),
        (.cannotFindHost, .offline),
        (.timedOut, .timedOut),
        (.serverCertificateUntrusted, .insecureConnection),
        (.badServerResponse, .other),
    ])
    func connectionErrors(code: URLError.Code, expected: OSMNoteError) async {
        let (client, host) = makeClient()
        NoteStubURLProtocol.register(host: host, .failure(code))
        await #expect(throws: expected) { try await client.submit(note) }
    }

    @Test("Nur HTTPS; ungültige Koordinaten oder leerer Text werden nicht gesendet")
    func preconditions() async {
        let insecure = URLSessionOSMNoteClient(
            baseURL: URL(string: "http://api.example.test")!,
            appVersion: "1",
            requestTimeout: 5,
            protocolClasses: [NoteStubURLProtocol.self]
        )
        await #expect(throws: OSMNoteError.insecureConnection) { try await insecure.submit(note) }

        let (client, host) = makeClient()
        NoteStubURLProtocol.register(host: host, .http(status: 200, body: Self.successBody))
        await #expect(throws: OSMNoteError.rejected(status: 400)) {
            try await client.submit(OSMNoteDraft(coordinate: Coordinate(latitude: 95, longitude: 0), text: "x"))
        }
        await #expect(throws: OSMNoteError.rejected(status: 400)) {
            try await client.submit(OSMNoteDraft(coordinate: note.coordinate, text: ""))
        }
        #expect(NoteStubURLProtocol.requests(host: host).isEmpty)
    }

    @Test("Koordinaten immer mit Punkt und ohne Tausendertrennung")
    func coordinateFormatting() {
        #expect(URLSessionOSMNoteClient.coordinateString(52.123457) == "52.123457")
        #expect(URLSessionOSMNoteClient.coordinateString(-0.5) == "-0.5")
        #expect(URLSessionOSMNoteClient.coordinateString(13) == "13")
        #expect(URLSessionOSMNoteClient.coordinateString(179.123456789) == "179.1234568")
    }

    @Test("Formular-Kodierung")
    func formEncoding() {
        #expect(URLSessionOSMNoteClient.formBody([("text", "Ä b&c=d+e\n#x")]) == "text=%C3%84%20b%26c%3Dd%2Be%0A%23x")
    }
}
