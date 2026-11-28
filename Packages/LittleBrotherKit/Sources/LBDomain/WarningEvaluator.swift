import Foundation

/// Ein Standortfix. Wird nur flüchtig verarbeitet und nie persistiert oder übertragen.
public struct LocationFix: Hashable, Sendable {
    public var coordinate: Coordinate
    /// Horizontale Genauigkeit in Metern; negativ bedeutet ungültig.
    public var horizontalAccuracy: Double
    public var timestamp: Date
    /// Geschwindigkeit in m/s, `nil` wenn unbekannt.
    public var speed: Double?

    public init(coordinate: Coordinate, horizontalAccuracy: Double, timestamp: Date, speed: Double? = nil) {
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
        self.speed = speed
    }
}

/// Wodurch eine Auswertung ausgelöst wurde. Ruhezeiten gelten nur für die passive Überwachung;
/// eine ausdrücklich gestartete Unterwegs-Sitzung wird von ihnen nicht unterdrückt.
public enum WarningTrigger: Hashable, Sendable {
    case session
    case passive
}

public enum FixAssessment: Hashable, Sendable {
    case usable
    case invalid
    case stale
    case inFuture
    case tooInaccurate(accuracy: Double, required: Double)
}

public struct WarningHit: Hashable, Sendable {
    public var camera: Camera
    public var distanceMeters: Double

    public init(camera: Camera, distanceMeters: Double) {
        self.camera = camera
        self.distanceMeters = distanceMeters
    }
}

/// Zusammengefasster Hinweis für alle gleichzeitig neuen Treffer, nächster zuerst.
public struct WarningAlert: Hashable, Sendable {
    public var hits: [WarningHit]
    public var createdAt: Date

    public init(hits: [WarningHit], createdAt: Date) {
        self.hits = hits
        self.createdAt = createdAt
    }

    public var nearest: WarningHit? { hits.first }
}

public enum WarningEvaluation: Hashable, Sendable {
    case disabled
    case unusableFix(FixAssessment)
    case quietHours
    case noHits
    /// Alle Treffer sind im Kamera-Cooldown.
    case coolingDown
    /// Neue Treffer, aber die globale Drosselung ist aktiv; kein Cooldown setzen.
    case throttled([WarningHit])
    case alert(WarningAlert)
}

/// Kurzlebiger Hinweiszustand: nur Kamera-ID und Ablaufzeit, keine Historie.
public struct CooldownState: Hashable, Sendable, Codable {
    public var expiries: [CameraID: Date]
    /// Zeitpunkt des letzten zugestellten Hinweises; nur für die globale Drosselung.
    public var lastAlertAt: Date?

    /// Längster einstellbarer Cooldown. Weiter in der Zukunft liegende Abläufe stammen aus einer
    /// zurückgestellten Uhr und werden ignoriert, statt Hinweise stundenlang zu unterdrücken.
    public static let maximumCooldown: TimeInterval = WarningCooldown.allCases.map(\.seconds).max() ?? 3_600

    public init(expiries: [CameraID: Date] = [:], lastAlertAt: Date? = nil) {
        self.expiries = expiries
        self.lastAlertAt = lastAlertAt
    }

    public func isCoolingDown(_ id: CameraID, now: Date) -> Bool {
        guard let expiry = expiries[id] else { return false }
        let remaining = expiry.timeIntervalSince(now)
        return remaining > 0 && remaining <= Self.maximumCooldown
    }

    /// Globale Drosselung aktiv? Ein letzter Hinweis „in der Zukunft“ (Uhr zurückgestellt) zählt nicht.
    public func isThrottled(now: Date, globalThrottle: TimeInterval = WarningEvaluator.globalThrottle) -> Bool {
        guard let last = lastAlertAt else { return false }
        let elapsed = now.timeIntervalSince(last)
        return elapsed >= 0 && elapsed < globalThrottle
    }

    /// Erst nach erfolgreich eingereihter Notification aufrufen.
    public mutating func record(_ alert: WarningAlert, cooldown: TimeInterval) {
        record(cameraIDs: alert.hits.map(\.camera.id), at: alert.createdAt, cooldown: cooldown)
    }

    /// Erst nach erfolgreich eingereihter Notification aufrufen (z. B. Bereichshinweis).
    public mutating func record(cameraIDs: some Sequence<CameraID>, at date: Date, cooldown: TimeInterval) {
        let expiry = date.addingTimeInterval(min(max(0, cooldown), Self.maximumCooldown))
        for id in cameraIDs {
            expiries[id] = expiry
        }
        lastAlertAt = date
    }

    public mutating func purgeExpired(now: Date, globalThrottle: TimeInterval = WarningEvaluator.globalThrottle) {
        expiries = expiries.filter { _, expiry in
            let remaining = expiry.timeIntervalSince(now)
            return remaining > 0 && remaining <= Self.maximumCooldown
        }
        if lastAlertAt != nil, !isThrottled(now: now, globalThrottle: globalThrottle) {
            lastAlertAt = nil
        }
    }

    public var isEmpty: Bool { expiries.isEmpty && lastAlertAt == nil }
}

/// Reine Hinweislogik. Kein I/O; die Kandidatensuche erfolgt vorher per R-Tree.
public enum WarningEvaluator {
    public static let maxFixAge: TimeInterval = 30
    public static let maxFutureSkew: TimeInterval = 5
    public static let maxUsableAccuracy: Double = 100
    public static let globalThrottle: TimeInterval = 60

    public static func assess(_ fix: LocationFix, radiusMeters: Double, now: Date) -> FixAssessment {
        guard fix.coordinate.isValid, fix.horizontalAccuracy >= 0, fix.horizontalAccuracy.isFinite else {
            return .invalid
        }
        let age = now.timeIntervalSince(fix.timestamp)
        guard age.isFinite else { return .invalid }
        if age > maxFixAge { return .stale }
        if age < -maxFutureSkew { return .inFuture }
        let required = min(maxUsableAccuracy, radiusMeters)
        if fix.horizontalAccuracy > required {
            return .tooInaccurate(accuracy: fix.horizontalAccuracy, required: required)
        }
        return .usable
    }

    /// Suchradius für die Kandidatenvorauswahl; vergrößert nie den Hinweisradius selbst.
    public static func candidateSearchRadius(for fix: LocationFix, settings: WarningSettings) -> Double {
        settings.radius.meters + max(0, fix.horizontalAccuracy)
    }

    public static func evaluate(
        fix: LocationFix,
        candidates: [Camera],
        settings: WarningSettings,
        trigger: WarningTrigger,
        cooldowns: CooldownState,
        now: Date,
        calendar: Calendar
    ) -> WarningEvaluation {
        guard settings.isActive(for: trigger) else { return .disabled }
        let assessment = assess(fix, radiusMeters: settings.radius.meters, now: now)
        guard assessment == .usable else { return .unusableFix(assessment) }
        if trigger == .passive, let quietHours = settings.quietHours, quietHours.contains(now, calendar: calendar) {
            return .quietHours
        }

        var seen = Set<CameraID>()
        let inRadius = candidates
            .filter { settings.isWarnable($0) && seen.insert($0.id).inserted }
            .map { WarningHit(camera: $0, distanceMeters: GeoMath.distance(fix.coordinate, $0.coordinate)) }
            .filter { $0.distanceMeters <= settings.radius.meters }
        guard !inRadius.isEmpty else { return .noHits }

        let fresh = inRadius
            .filter { !cooldowns.isCoolingDown($0.camera.id, now: now) }
            .sorted { lhs, rhs in
                lhs.distanceMeters == rhs.distanceMeters
                    ? lhs.camera.id.description < rhs.camera.id.description
                    : lhs.distanceMeters < rhs.distanceMeters
            }
        guard !fresh.isEmpty else { return .coolingDown }

        if cooldowns.isThrottled(now: now) {
            return .throttled(fresh)
        }
        return .alert(WarningAlert(hits: fresh, createdAt: now))
    }
}
