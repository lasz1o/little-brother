import Foundation

/// Gerundete Entfernung für die Anzeige („ca. 80 m“, „ca. 1,2 km“), ohne Scheinpräzision:
/// unter 1 km auf 10 m, bis 10 km auf 100 m, darüber auf ganze Kilometer.
public struct ApproximateDistance: Hashable, Sendable {
    public enum Unit: Hashable, Sendable {
        case meters
        case kilometers
    }

    public var value: Double
    public var unit: Unit

    public init(meters: Double) {
        let meters = meters.isFinite ? max(0, meters) : 0
        if meters < 995 {
            value = max(10, (meters / 10).rounded() * 10)
            unit = .meters
        } else if meters < 9_950 {
            value = (meters / 100).rounded() / 10
            unit = .kilometers
        } else {
            value = (meters / 1_000).rounded()
            unit = .kilometers
        }
    }
}
