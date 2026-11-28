import CryptoKit
import Foundation
import Testing
@testable import LBData

@Suite("Begrenzte Streaming-Dekompression")
struct DecompressionTests {
    let directory = TemporaryDirectory()

    private func randomishData(count: Int, seed: UInt64) -> Data {
        // Teilweise komprimierbar: Zufallsbytes aus einem kleinen Alphabet.
        var generator = SeededGenerator(seed: seed)
        return Data((0..<count).map { _ in UInt8.random(in: 65...80, using: &generator) })
    }

    private func write(_ data: Data, name: String) throws -> URL {
        let url = directory.url.appending(path: name)
        try data.write(to: url)
        return url
    }

    @Test("Roundtrip über mehrere Puffer hinweg")
    func roundTrip() throws {
        let original = randomishData(count: 1_300_000, seed: 1)
        let source = try write(try TestPackBuilder.deflate(original), name: "a.deflate")
        let output = directory.url.appending(path: "a.out")
        let written = try PackFileProcessing.inflateRawDeflate(from: source, to: output, maxOutputBytes: Int64(original.count))
        #expect(written == Int64(original.count))
        #expect(try Data(contentsOf: output) == original)
    }

    @Test("Dekompressionsbombe: Abbruch an der Grenze, nicht danach")
    func bombStopsAtLimit() throws {
        let original = Data(repeating: 0, count: 8 * 1024 * 1024)
        let packed = try TestPackBuilder.deflate(original)
        #expect(packed.count < 64 * 1024)
        let source = try write(packed, name: "bomb.deflate")
        let output = directory.url.appending(path: "bomb.out")
        let limit: Int64 = 1_000_000
        #expect(throws: PackError.limitExceeded("uncompressed_size")) {
            try PackFileProcessing.inflateRawDeflate(from: source, to: output, maxOutputBytes: limit)
        }
        #expect(PackStorage.fileSize(at: output) <= limit)
    }

    @Test("Abgeschnittener Strom → decompressionFailed")
    func truncatedStream() throws {
        let packed = try TestPackBuilder.deflate(randomishData(count: 200_000, seed: 2))
        let source = try write(packed.prefix(packed.count / 2), name: "cut.deflate")
        #expect(throws: PackError.decompressionFailed) {
            try PackFileProcessing.inflateRawDeflate(
                from: source,
                to: directory.url.appending(path: "cut.out"),
                maxOutputBytes: 10_000_000
            )
        }
    }

    @Test("Weitere Dateiblöcke nach dem Stromende → decompressionFailed")
    func trailingData() throws {
        var packed = try TestPackBuilder.deflate(randomishData(count: 10_000, seed: 3))
        packed.append(Data(repeating: 0x11, count: PackFileProcessing.chunkSize + 1000))
        let source = try write(packed, name: "trailing.deflate")
        #expect(throws: PackError.decompressionFailed) {
            try PackFileProcessing.inflateRawDeflate(
                from: source,
                to: directory.url.appending(path: "trailing.out"),
                maxOutputBytes: 10_000_000
            )
        }
    }

    @Test("Restdaten im selben Lesepuffer nach dem Stromende → decompressionFailed", arguments: [1, 7, 100, 5000])
    func trailingBytesInSameBuffer(count: Int) throws {
        var packed = try TestPackBuilder.deflate(randomishData(count: 10_000, seed: 5))
        #expect(packed.count + count < PackFileProcessing.chunkSize)
        packed.append(Data(repeating: 0x11, count: count))
        let source = try write(packed, name: "rest-\(count).deflate")
        #expect(throws: PackError.decompressionFailed) {
            try PackFileProcessing.inflateRawDeflate(
                from: source,
                to: directory.url.appending(path: "rest-\(count).out"),
                maxOutputBytes: 10_000_000
            )
        }
    }

    @Test("Zwei aneinandergehängte Ströme → decompressionFailed")
    func concatenatedStreams() throws {
        let packed = try TestPackBuilder.deflate(randomishData(count: 20_000, seed: 6))
        let source = try write(packed + packed, name: "twice.deflate")
        #expect(throws: PackError.decompressionFailed) {
            try PackFileProcessing.inflateRawDeflate(
                from: source,
                to: directory.url.appending(path: "twice.out"),
                maxOutputBytes: 10_000_000
            )
        }
    }

    @Test("Sehr kleine und schlecht komprimierbare Ströme werden vollständig entpackt", arguments: [1, 5, 300, 600_000])
    func smallAndIncompressible(count: Int) throws {
        var generator = SeededGenerator(seed: UInt64(count))
        let original = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
        let source = try write(try TestPackBuilder.deflate(original), name: "plain-\(count).deflate")
        let output = directory.url.appending(path: "plain-\(count).out")
        let written = try PackFileProcessing.inflateRawDeflate(from: source, to: output, maxOutputBytes: Int64(count))
        #expect(written == Int64(count))
        #expect(try Data(contentsOf: output) == original)
    }

    @Test("Kein DEFLATE bzw. leere Datei → decompressionFailed")
    func garbageAndEmpty() throws {
        for (name, data) in [("garbage", Data(repeating: 0xFF, count: 4096)), ("empty", Data())] {
            let source = try write(data, name: "\(name).deflate")
            #expect(throws: PackError.decompressionFailed) {
                try PackFileProcessing.inflateRawDeflate(
                    from: source,
                    to: directory.url.appending(path: "\(name).out"),
                    maxOutputBytes: 10_000_000
                )
            }
        }
    }

    @Test("SHA-256 streamend über mehrere Blöcke")
    func streamingHash() throws {
        let data = randomishData(count: 700_000, seed: 4)
        let url = try write(data, name: "hash.bin")
        let digest = try PackFileProcessing.sha256(of: url)
        let expected = SHA256Hex.of(data)
        #expect(digest.hex == expected)
        #expect(digest.byteCount == Int64(data.count))
    }
}

enum SHA256Hex {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
