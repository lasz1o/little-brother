import Foundation
import LBDomain

/// Autorisierungsstand für Standortdienste, plattformneutral.
public enum LocationAuthorization: String, Hashable, Sendable {
    case notDetermined
    case restricted
    case denied
    case whenInUse
    case always

    public var allowsForegroundUse: Bool { self == .whenInUse || self == .always }
}

public struct LocationAccess: Hashable, Sendable {
    public var authorization: LocationAuthorization
    /// `false` bei „Ungefährer Standort“ – dann sind Hinweise nicht möglich.
    public var isFullAccuracy: Bool

    public init(authorization: LocationAuthorization, isFullAccuracy: Bool) {
        self.authorization = authorization
        self.isFullAccuracy = isFullAccuracy
    }

    public static let unknown = LocationAccess(authorization: .notDetermined, isFullAccuracy: true)
}

/// Zugriff auf den aktuellen Standort für Karte und Umgebungsliste. Implementierungen
/// liefern Fixes nur flüchtig; nichts davon wird gespeichert oder übertragen.
@MainActor
public protocol LocationAccessProviding: AnyObject {
    var access: LocationAccess { get }
    /// Fragt „Beim Verwenden“ an, falls noch nicht entschieden; sonst sofortige Rückgabe.
    func requestWhenInUse() async -> LocationAccess
    /// Erster ausreichend genauer Fix (≤ 100 m) oder der beste bis zum Timeout; `nil` ohne Berechtigung.
    func currentFix(timeout: Duration) async -> LocationFix?
    /// Wie `currentFix(timeout:)`, endet aber schon beim ersten Fix mit höchstens `acceptableAccuracy`
    /// Metern; spart GPS-Zeit, wo ein grober Standort genügt (passive Planung).
    func currentFix(timeout: Duration, acceptableAccuracy: Double) async -> LocationFix?
}

extension LocationAccessProviding {
    /// Ohne eigene Umsetzung (Fakes, Previews) genügt der gewöhnliche Fix.
    public func currentFix(timeout: Duration, acceptableAccuracy: Double) async -> LocationFix? {
        await currentFix(timeout: timeout)
    }
}

/// Fester Standort für Previews, Fixture-Modus und Tests.
@MainActor
public final class FixedLocationProvider: LocationAccessProviding {
    public var access: LocationAccess
    public var fix: LocationFix?
    /// Erteilt „Beim Verwenden“ auf Anfrage, wenn noch nicht entschieden (UI-Tests des Primers).
    public var grantsOnRequest: Bool

    public init(
        access: LocationAccess = LocationAccess(authorization: .whenInUse, isFullAccuracy: true),
        fix: LocationFix?,
        grantsOnRequest: Bool = false
    ) {
        self.access = access
        self.fix = fix
        self.grantsOnRequest = grantsOnRequest
    }

    public func requestWhenInUse() async -> LocationAccess {
        if grantsOnRequest, access.authorization == .notDetermined {
            access = LocationAccess(authorization: .whenInUse, isFullAccuracy: true)
        }
        return access
    }

    public func currentFix(timeout: Duration) async -> LocationFix? {
        guard access.authorization.allowsForegroundUse, var fix else { return nil }
        fix.timestamp = Date()
        return fix
    }
}
