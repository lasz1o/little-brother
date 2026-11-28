import Foundation

/// Anzeige- und Warnfilter. Gespeichert werden Ausschlüsse, damit künftige
/// Enum-Werte standardmäßig sichtbar bleiben.
public struct CameraFilter: Hashable, Sendable, Codable {
    public enum ALPRMode: String, Hashable, Sendable, Codable, CaseIterable {
        /// Alle Kameras, unabhängig von Kennzeichenerfassung.
        case include
        /// Nur Kameras mit bekannter Kennzeichenerfassung.
        case only
        /// Kameras mit bekannter Kennzeichenerfassung ausblenden.
        case exclude
    }

    public var excludedTypes: Set<CameraType>
    public var excludedZones: Set<SurveillanceZone>
    public var excludedStatuses: Set<CameraStatus>
    public var alprMode: ALPRMode

    public init(
        excludedTypes: Set<CameraType> = [],
        excludedZones: Set<SurveillanceZone> = [],
        excludedStatuses: Set<CameraStatus> = [.removed, .unknown],
        alprMode: ALPRMode = .include
    ) {
        self.excludedTypes = excludedTypes
        self.excludedZones = excludedZones
        self.excludedStatuses = excludedStatuses
        self.alprMode = alprMode
    }

    /// Standard für die Karte: alles außer entfernten und unbekannten Status.
    public static let `default` = CameraFilter()

    public var isDefault: Bool { self == .default }

    public func matches(_ camera: Camera) -> Bool {
        guard !excludedStatuses.contains(camera.status),
              !excludedTypes.contains(camera.type),
              !excludedZones.contains(camera.zone)
        else { return false }
        switch alprMode {
        case .include: return true
        case .only: return camera.alpr == .yes
        case .exclude: return camera.alpr != .yes
        }
    }

    private enum CodingKeys: String, CodingKey {
        case excludedTypes, excludedZones, excludedStatuses, alprMode
    }

    // Tolerant gegenüber fehlenden Schlüsseln und unbekannten Werten älterer/neuerer Versionen.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CameraFilter()
        excludedTypes = Set((try container.decodeIfPresent([Int].self, forKey: .excludedTypes))?
            .compactMap(CameraType.init(rawValue:)) ?? Array(defaults.excludedTypes))
        excludedZones = Set((try container.decodeIfPresent([Int].self, forKey: .excludedZones))?
            .compactMap(SurveillanceZone.init(rawValue:)) ?? Array(defaults.excludedZones))
        excludedStatuses = Set((try container.decodeIfPresent([Int].self, forKey: .excludedStatuses))?
            .compactMap(CameraStatus.init(rawValue:)) ?? Array(defaults.excludedStatuses))
        alprMode = (try? container.decodeIfPresent(ALPRMode.self, forKey: .alprMode)) ?? defaults.alprMode
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(excludedTypes.map(\.rawValue).sorted(), forKey: .excludedTypes)
        try container.encode(excludedZones.map(\.rawValue).sorted(), forKey: .excludedZones)
        try container.encode(excludedStatuses.map(\.rawValue).sorted(), forKey: .excludedStatuses)
        try container.encode(alprMode, forKey: .alprMode)
    }
}
