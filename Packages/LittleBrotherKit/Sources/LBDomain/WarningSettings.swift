import Foundation

public enum WarningRadius: Int, CaseIterable, Hashable, Sendable, Codable {
    case m50 = 50
    case m100 = 100
    case m150 = 150
    case m200 = 200
    case m250 = 250
    case m300 = 300
    case m350 = 350
    case m400 = 400
    case m450 = 450
    case m500 = 500

    public static let `default` = WarningRadius.m100
    public var meters: Double { Double(rawValue) }
}

public enum WarningCooldown: Int, CaseIterable, Hashable, Sendable, Codable {
    case minutes15 = 15
    case minutes30 = 30
    case minutes60 = 60

    public static let `default` = WarningCooldown.minutes30
    public var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

/// Wirkt auf die passive Überwachung.
public enum BatteryMode: String, CaseIterable, Hashable, Sendable, Codable {
    /// Nur Einzelposition beim Regionsereignis.
    case economy
    /// Genaue Verfolgung innerhalb einer Kameragruppe, zeitlich begrenzt.
    case balanced
    /// Genaue Verfolgung, bis die Kameragruppe verlassen wird.
    case precise

    public static let `default` = BatteryMode.balanced
}

/// Fortbewegungsart der aktiven Unterwegs-Sitzung; steuert die Core-Location-Konfiguration.
public enum TravelMode: String, CaseIterable, Hashable, Sendable, Codable {
    case walking
    case cycling
    case driving

    public static let `default` = TravelMode.walking
}

/// Gewählte Laufzeit einer aktiven Unterwegs-Sitzung (in Minuten).
/// Obergrenze sind 8 Stunden (Apple-Systemgrenze für Live Activities).
public enum WarningSessionDuration: Int, CaseIterable, Hashable, Sendable, Codable {
    case hours1 = 60
    case hours2 = 120
    case hours4 = 240
    case hours8 = 480

    public static let `default` = WarningSessionDuration.hours4
    public var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

/// Ruhezeit in lokalen Minuten seit Mitternacht; darf Mitternacht überspannen.
public struct QuietHours: Hashable, Sendable, Codable {
    public var startMinute: Int
    public var endMinute: Int

    public init(startMinute: Int, endMinute: Int) {
        self.startMinute = ((startMinute % 1440) + 1440) % 1440
        self.endMinute = ((endMinute % 1440) + 1440) % 1440
    }

    /// Gleicher Start und Ende bedeutet: keine Ruhezeit.
    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        guard startMinute != endMinute else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if startMinute < endMinute {
            return minute >= startMinute && minute < endMinute
        }
        return minute >= startMinute || minute < endMinute
    }
}

public struct WarningSettings: Hashable, Sendable, Codable {
    /// Hauptschalter: aus bedeutet weder Unterwegs-Sitzung noch passive Überwachung.
    public var isEnabled: Bool
    /// Passive Hintergrundüberwachung (experimentell, benötigt „Immer“).
    public var passiveMonitoringEnabled: Bool
    public var radius: WarningRadius
    public var cooldown: WarningCooldown
    public var filter: CameraFilter
    public var warnableStatuses: Set<CameraStatus>
    public var quietHours: QuietHours?
    public var playsSound: Bool
    /// Ausführliche Inhalte (Kameratyp) auch auf dem Sperrbildschirm.
    public var showsDetailsOnLockScreen: Bool
    public var batteryMode: BatteryMode
    public var travelMode: TravelMode
    public var sessionDuration: WarningSessionDuration

    public init(
        isEnabled: Bool = true,
        passiveMonitoringEnabled: Bool = false,
        radius: WarningRadius = .default,
        cooldown: WarningCooldown = .default,
        filter: CameraFilter = .default,
        warnableStatuses: Set<CameraStatus> = CameraStatus.defaultWarnable,
        quietHours: QuietHours? = nil,
        playsSound: Bool = true,
        showsDetailsOnLockScreen: Bool = false,
        batteryMode: BatteryMode = .default,
        travelMode: TravelMode = .default,
        sessionDuration: WarningSessionDuration = .default
    ) {
        self.isEnabled = isEnabled
        self.passiveMonitoringEnabled = passiveMonitoringEnabled
        self.radius = radius
        self.cooldown = cooldown
        self.filter = filter
        self.warnableStatuses = warnableStatuses
        self.quietHours = quietHours
        self.playsSound = playsSound
        self.showsDetailsOnLockScreen = showsDetailsOnLockScreen
        self.batteryMode = batteryMode
        self.travelMode = travelMode
        self.sessionDuration = sessionDuration
    }

    public static let `default` = WarningSettings()

    /// Ausschlüsse aus `WarningPolicy` (Verkehr, ALPR, Blitzer-Nähe, unsichere Status) gelten immer,
    /// auch wenn gespeicherte Einstellungen etwas anderes enthalten.
    public func isWarnable(_ camera: Camera) -> Bool {
        WarningPolicy.allows(camera) && warnableStatuses.contains(camera.status) && filter.matches(camera)
    }

    /// Ob Hinweise für `trigger` grundsätzlich eingeschaltet sind.
    public func isActive(for trigger: WarningTrigger) -> Bool {
        switch trigger {
        case .session: isEnabled
        case .passive: isEnabled && passiveMonitoringEnabled
        }
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, passiveMonitoringEnabled, radius, cooldown, filter, warnableStatuses
        case quietHours, playsSound, showsDetailsOnLockScreen, batteryMode, travelMode, sessionDuration
    }

    // Fehlende oder unbekannte Werte fallen auf Standardwerte zurück.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WarningSettings.default
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? d.isEnabled
        passiveMonitoringEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .passiveMonitoringEnabled))
            ?? d.passiveMonitoringEnabled
        radius = (try? c.decodeIfPresent(WarningRadius.self, forKey: .radius)) ?? d.radius
        cooldown = (try? c.decodeIfPresent(WarningCooldown.self, forKey: .cooldown)) ?? d.cooldown
        filter = (try? c.decodeIfPresent(CameraFilter.self, forKey: .filter)) ?? d.filter
        warnableStatuses = (try? c.decodeIfPresent([Int].self, forKey: .warnableStatuses))
            .map { Set($0.compactMap(CameraStatus.init(rawValue:))) } ?? d.warnableStatuses
        quietHours = try? c.decodeIfPresent(QuietHours.self, forKey: .quietHours)
        playsSound = (try? c.decodeIfPresent(Bool.self, forKey: .playsSound)) ?? d.playsSound
        showsDetailsOnLockScreen = (try? c.decodeIfPresent(Bool.self, forKey: .showsDetailsOnLockScreen))
            ?? d.showsDetailsOnLockScreen
        batteryMode = (try? c.decodeIfPresent(BatteryMode.self, forKey: .batteryMode)) ?? d.batteryMode
        travelMode = (try? c.decodeIfPresent(TravelMode.self, forKey: .travelMode)) ?? d.travelMode
        sessionDuration = (try? c.decodeIfPresent(WarningSessionDuration.self, forKey: .sessionDuration))
            ?? d.sessionDuration
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(passiveMonitoringEnabled, forKey: .passiveMonitoringEnabled)
        try c.encode(radius, forKey: .radius)
        try c.encode(cooldown, forKey: .cooldown)
        try c.encode(filter, forKey: .filter)
        try c.encode(warnableStatuses.map(\.rawValue).sorted(), forKey: .warnableStatuses)
        try c.encodeIfPresent(quietHours, forKey: .quietHours)
        try c.encode(playsSound, forKey: .playsSound)
        try c.encode(showsDetailsOnLockScreen, forKey: .showsDetailsOnLockScreen)
        try c.encode(batteryMode, forKey: .batteryMode)
        try c.encode(travelMode, forKey: .travelMode)
        try c.encode(sessionDuration, forKey: .sessionDuration)
    }
}
