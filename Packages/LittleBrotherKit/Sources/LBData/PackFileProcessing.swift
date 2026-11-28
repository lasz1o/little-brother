import Compression
import CryptoKit
import Foundation

/// Streamende Hash- und Entpackschritte für Pack-Dateien; nie die ganze Datei im Speicher.
enum PackFileProcessing {
    static let chunkSize = 256 * 1024

    /// SHA-256 (Hex, klein) und Länge einer Datei.
    static func sha256(of url: URL) throws -> (hex: String, byteCount: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var byteCount: Int64 = 0
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
            byteCount += Int64(chunk.count)
        }
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in hasher.finalize() {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0F)])
        }
        return (String(decoding: hex, as: UTF8.self), byteCount)
    }

    /// Entpackt raw DEFLATE (RFC 1951, `COMPRESSION_ZLIB`) von `source` nach `destination`.
    /// Bricht ab, bevor mehr als `maxOutputBytes` geschrieben würden; abgeschnittene Ströme und
    /// Restdaten nach dem Stromende gelten als Fehler. Liefert die Zahl der geschriebenen Bytes.
    static func inflateRawDeflate(from source: URL, to destination: URL, maxOutputBytes: Int64) throws -> Int64 {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let inputSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        // Der Decoder übernimmt jede Eingabe vollständig und verwirft Bytes nach dem Stromende im
        // selben Aufruf still. Deshalb wird das letzte Byte der Datei einzeln zugeführt: Endet der
        // Strom früher, bleibt es ungelesen und wird unten als Restdaten erkannt.
        let bulkEnd = inputSize > 0 ? inputSize - 1 : 0
        var offset: UInt64 = 0
        guard FileManager.default.createFile(
            atPath: destination.path(percentEncoded: false),
            contents: nil,
            attributes: PackStorage.protectionAttributes
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw PackError.decompressionFailed
        }
        defer { compression_stream_destroy(stream) }

        let outputCapacity = chunkSize
        let outputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: outputCapacity)
        defer { outputBuffer.deallocate() }
        // Gültiger Zeiger für den leeren Abschlussaufruf.
        let emptyInput = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { emptyInput.deallocate() }

        var written: Int64 = 0
        var finished = false

        // Der Decoder übernimmt Eingaben sofort in seinen Puffer und liefert die Ausgabe in
        // Teilstücken; „OK“ heißt daher nicht „Ausgabe voll“. Aufgerufen wird, bis ein Aufruf
        // weder Eingabe verbraucht noch Ausgabe erzeugt.
        func drain(isLast: Bool) throws {
            let flags = isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            while !finished {
                try Task.checkCancellation()
                stream.pointee.dst_ptr = outputBuffer
                stream.pointee.dst_size = outputCapacity
                let inputBefore = stream.pointee.src_size
                let status = compression_stream_process(stream, flags)
                let produced = outputCapacity - stream.pointee.dst_size
                let consumed = inputBefore - stream.pointee.src_size
                if produced > 0 {
                    guard written + Int64(produced) <= maxOutputBytes else {
                        throw PackError.limitExceeded("uncompressed_size")
                    }
                    try output.write(contentsOf: Data(bytes: outputBuffer, count: produced))
                    written += Int64(produced)
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    // Nach dem Stromende darf nichts mehr folgen.
                    guard stream.pointee.src_size == 0 else { throw PackError.decompressionFailed }
                    finished = true
                case COMPRESSION_STATUS_OK:
                    guard produced == 0, consumed == 0 else { continue }
                    // Kein Fortschritt: Mit Abschluss-Flag fehlt das Stromende (abgeschnitten),
                    // mit unverbrauchter Eingabe ist der Strom beschädigt, sonst nächster Block.
                    if isLast || stream.pointee.src_size > 0 { throw PackError.decompressionFailed }
                    return
                default:
                    throw PackError.decompressionFailed
                }
            }
        }

        while !finished {
            try Task.checkCancellation()
            let count = offset < bulkEnd ? Int(min(UInt64(chunkSize), bulkEnd - offset)) : 1
            let chunk = try input.read(upToCount: count) ?? Data()
            offset += UInt64(chunk.count)
            if chunk.isEmpty {
                stream.pointee.src_ptr = UnsafePointer(emptyInput)
                stream.pointee.src_size = 0
                try drain(isLast: true)
            } else {
                try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                        throw PackError.decompressionFailed
                    }
                    stream.pointee.src_ptr = base
                    stream.pointee.src_size = raw.count
                    try drain(isLast: false)
                }
            }
        }

        if let trailing = try input.read(upToCount: 1), !trailing.isEmpty {
            throw PackError.decompressionFailed
        }
        try output.synchronize()
        return written
    }
}
