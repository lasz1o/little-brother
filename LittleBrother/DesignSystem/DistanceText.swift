import Foundation
import LBAppCore

/// Entfernungsformat ohne Scheinpräzision: „ca. 80 m“, „ca. 1,2 km“; Dezimaltrennzeichen und
/// Einheitenschreibweise folgen der Locale. Rundung: `ApproximateDistance`.
nonisolated enum DistanceText {
    static func short(_ meters: Double, locale: Locale = .current) -> String {
        String(localized: "ca. \(formatted(meters, width: .abbreviated, locale: locale))")
    }

    /// Gerundeter Wert ohne „ca.“, z. B. für eine Genauigkeit „± 1,5 km“.
    static func rounded(_ meters: Double, locale: Locale = .current) -> String {
        formatted(meters, width: .abbreviated, locale: locale)
    }

    /// Für VoiceOver ausgeschrieben, z. B. „ungefähr 120 Meter“.
    static func spoken(_ meters: Double, locale: Locale = .current) -> String {
        String(localized: "ungefähr \(formatted(meters, width: .wide, locale: locale))")
    }

    private static func formatted(
        _ meters: Double,
        width: Measurement<UnitLength>.FormatStyle.UnitWidth,
        locale: Locale
    ) -> String {
        let distance = ApproximateDistance(meters: meters)
        let unit: UnitLength = distance.unit == .meters ? .meters : .kilometers
        return Measurement(value: distance.value, unit: unit).formatted(
            .measurement(width: width, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...1)))
                .locale(locale)
        )
    }
}

nonisolated enum RadiusText {
    static func label(for radius: NearbyModel.Radius, locale: Locale = .current) -> String {
        let measurement = radius.meters < 1_000
            ? Measurement(value: radius.meters, unit: UnitLength.meters)
            : Measurement(value: radius.meters / 1_000, unit: UnitLength.kilometers)
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(locale))
    }
}
