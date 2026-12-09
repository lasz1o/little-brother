import Foundation
import LBDomain

/// Manuell gewählter Bezugsort für die Umgebungsliste. Wird nur aus bewusster Auswahl
/// (Suche, Kartenmitte) gespeichert, nie aus einem GPS-Fix.
public struct ManualPlace: Hashable, Sendable, Codable {
    public var name: String
    public var coordinate: Coordinate

    public init(name: String, coordinate: Coordinate) {
        self.name = name
        self.coordinate = coordinate
    }
}

/// Lokale Einstellungen für die experimentelle Kamerabrillen-Suche.
public struct GlassesPreferences: Hashable, Sendable, Codable {
    public var hasCompletedIntro: Bool
    public var showUncertainMatches: Bool
    public var offerReports: Bool

    public static let `default` = GlassesPreferences(
        hasCompletedIntro: false,
        showUncertainMatches: false,
        offerReports: false
    )

    public init(
        hasCompletedIntro: Bool = false,
        showUncertainMatches: Bool = false,
        offerReports: Bool = false
    ) {
        self.hasCompletedIntro = hasCompletedIntro
        self.showUncertainMatches = showUncertainMatches
        self.offerReports = offerReports
    }
}

/// Lokale Einstellungen in `UserDefaults`. Thread-sicher; von UI und Warn-Engine nutzbar.
/// Enthält keine Standortverläufe, keine Warnhistorie und keine Kennungen.
public final class PreferencesStore: Sendable {
    private enum Key {
        static let onboardingCompleted = "lb.onboarding.completed.v1"
        static let warningSettings = "lb.warnings.settings.v1"
        static let mapFilter = "lb.map.filter.v1"
        static let manualPlace = "lb.nearby.manualPlace.v1"
        static let glassesPreferences = "lb.glasses.preferences.v1"
    }

    // UserDefaults ist laut Apple thread-sicher.
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Key.onboardingCompleted) }
        set { defaults.set(newValue, forKey: Key.onboardingCompleted) }
    }

    public var warningSettings: WarningSettings {
        get { decode(WarningSettings.self, forKey: Key.warningSettings) ?? .default }
        set { encode(newValue, forKey: Key.warningSettings) }
    }

    public var mapFilter: CameraFilter {
        get { decode(CameraFilter.self, forKey: Key.mapFilter) ?? .default }
        set { encode(newValue, forKey: Key.mapFilter) }
    }

    public var manualPlace: ManualPlace? {
        get { decode(ManualPlace.self, forKey: Key.manualPlace) }
        set {
            if let newValue { encode(newValue, forKey: Key.manualPlace) } else { defaults.removeObject(forKey: Key.manualPlace) }
        }
    }

    public var glassesPreferences: GlassesPreferences {
        get { decode(GlassesPreferences.self, forKey: Key.glassesPreferences) ?? .default }
        set { encode(newValue, forKey: Key.glassesPreferences) }
    }

    /// Setzt alle App-Einstellungen zurück (Datenschutz-Cockpit).
    public func resetAll() {
        for key in [Key.onboardingCompleted, Key.warningSettings, Key.mapFilter, Key.manualPlace, Key.glassesPreferences] {
            defaults.removeObject(forKey: key)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func encode<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
