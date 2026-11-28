import Foundation
import LBData

/// Vertrauenswürdige Pack-Signierschlüssel (Ed25519, öffentlich). Rotation per App-Update,
/// siehe docs/operations/pack-signing.md. Niemals Testschlüssel aus contracts/fixtures eintragen.
enum TrustedPackKeys {
    /// Aktiver Produktionsschlüssel (signiert den Seed-Pack im Bundle und tägliche Updates).
    private static let production = (
        id: "lb-pack-prod-2026-11",
        publicKey: "Ip9JzAxtui3uNdcG9m7wH4MTB10aITiUVk9Ym0+W39U="
    )

    /// Ersatzschlüssel für Rotation oder Kompromittierung; im Pipeline-Workflow nicht hinterlegt.
    private static let backup = (
        id: "lb-pack-backup-2026-11",
        publicKey: "F5GgALYYXfA0zXG7NVBgVcc1l3qP91nehF3aR86a3LI="
    )

    static let trustStore = TrustStore(
        trustedKeys: [
            production.id: Data(base64Encoded: production.publicKey),
            backup.id: Data(base64Encoded: backup.publicKey),
        ].compactMapValues { $0 },
        revokedKeyIDs: ["lb-pack-dev-2026-10"]
    )
}
