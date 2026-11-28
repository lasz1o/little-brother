import CryptoKit
import Foundation

/// Ed25519-signierter Umschlag nach contracts/pack-format-v1.md §2.
enum SignedEnvelope {
    static let format = "lb-signed-envelope"
    static let version = 1
    static let manifestPurpose = "pack-manifest"

    /// Prüft Größe, Format, Version, Zweck, Schlüssel und Signatur (in dieser Reihenfolge)
    /// und liefert erst dann die exakten Nutzlast-Bytes.
    static func verify(_ data: Data, purpose expectedPurpose: String, trustStore: TrustStore, maxBytes: Int) throws -> Data {
        guard data.count <= maxBytes else { throw PackError.limitExceeded("envelope") }

        let wire: Wire
        do {
            wire = try JSONDecoder().decode(Wire.self, from: data)
        } catch {
            throw PackError.envelopeMalformed
        }
        guard wire.format == format else { throw PackError.envelopeMalformed }
        guard wire.version == version else { throw PackError.unsupportedVersion }
        guard wire.purpose == expectedPurpose else { throw PackError.purposeMismatch }
        guard let keyData = trustStore.key(for: wire.keyID),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else { throw PackError.untrustedKey(displayableKeyID(wire.keyID)) }

        guard let payload = Data(base64Encoded: wire.payload),
              let signature = Data(base64Encoded: wire.signature), signature.count == 64
        else { throw PackError.envelopeMalformed }

        guard publicKey.isValidSignature(signature, for: message(purpose: wire.purpose, payload: payload)) else {
            throw PackError.badSignature
        }
        return payload
    }

    /// Die Key-ID stammt aus ungeprüfter Eingabe und landet in Fehlertexten: nur kurze IDs aus
    /// `[A-Za-z0-9._-]` übernehmen, sonst einen Platzhalter (keine URLs oder Freitexte).
    static func displayableKeyID(_ keyID: String) -> String {
        let isPlain = (1...64).contains(keyID.utf8.count) && keyID.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                true
            default:
                false
            }
        }
        return isPlain ? keyID : "ungültig"
    }

    /// `"LBSIG1" || 0x00 || purpose || 0x00 || payload`
    static func message(purpose: String, payload: Data) -> Data {
        var message = Data("LBSIG1".utf8)
        message.append(0)
        message.append(contentsOf: Data(purpose.utf8))
        message.append(0)
        message.append(payload)
        return message
    }

    private struct Wire: Decodable {
        let format: String
        let version: Int
        let purpose: String
        let keyID: String
        let payload: String
        let signature: String

        enum CodingKeys: String, CodingKey {
            case format, version, purpose
            case keyID = "key_id"
            case payload, signature
        }
    }
}
