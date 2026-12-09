import Foundation

public enum ProximityBand: String, Codable, Hashable, Sendable, Comparable {
    case far
    case medium
    case near

    private var rank: Int {
        switch self {
        case .far: 0
        case .medium: 1
        case .near: 2
        }
    }

    public static func < (lhs: ProximityBand, rhs: ProximityBand) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Glättet RSSI-Messwerte über ein gleitendes Median-Fenster und stuft mit Hysterese grob in
/// drei Nähebereiche ein (niemals in Meter).
public struct ProximityEstimator: Sendable, Equatable {
    private struct Sample: Sendable, Equatable {
        let timestamp: Date
        let rssi: Int
    }

    public let defaults: ProximityDefaults
    private var samples: [Sample] = []
    public private(set) var currentBand: ProximityBand?
    public private(set) var smoothedRSSI: Int?
    public private(set) var maxObservedRSSI: Int?

    public init(defaults: ProximityDefaults = .default) {
        self.defaults = defaults
    }

    @discardableResult
    public mutating func record(rssi: Int, at date: Date) -> ProximityBand? {
        // CoreBluetooth meldet 127 für nicht verfügbaren RSSI; Werte > 0 oder < minValidRSSI verwerfen.
        guard rssi != 127, rssi <= 0, rssi >= defaults.minValidRSSI else {
            return currentBand
        }

        if let existingMax = maxObservedRSSI {
            maxObservedRSSI = max(existingMax, rssi)
        } else {
            maxObservedRSSI = rssi
        }

        let cutoff = date.addingTimeInterval(-defaults.windowSeconds)
        samples.removeAll { $0.timestamp < cutoff }
        // Je voller Sekunde zählt nur der stärkste Wert. Sonst füllte ein Gerät, das alle 20 ms
        // sendet, das Fenster in 0,2 s, und der „Median über 10 s“ spränge mit jedem Ausreißer.
        if let last = samples.last, Self.second(of: last.timestamp) == Self.second(of: date) {
            samples[samples.count - 1] = Sample(timestamp: last.timestamp, rssi: max(last.rssi, rssi))
        } else {
            samples.append(Sample(timestamp: date, rssi: rssi))
        }
        if samples.count > defaults.maxSamples {
            samples.removeFirst(samples.count - defaults.maxSamples)
        }

        let median = Self.median(of: samples.map(\.rssi))
        smoothedRSSI = median

        let nextBand = classify(median: median, previous: currentBand)
        currentBand = nextBand
        return nextBand
    }

    private func classify(median: Int, previous: ProximityBand?) -> ProximityBand {
        let near = defaults.nearThresholdDB
        let medium = defaults.mediumThresholdDB
        let hysteresis = defaults.hysteresisDB

        guard let previous else {
            if median >= near { return .near }
            if median >= medium { return .medium }
            return .far
        }

        switch previous {
        case .far:
            if median >= near + hysteresis { return .near }
            if median >= medium + hysteresis { return .medium }
            return .far
        case .medium:
            if median >= near + hysteresis { return .near }
            if median < medium - hysteresis { return .far }
            return .medium
        case .near:
            if median < medium - hysteresis { return .far }
            if median < near - hysteresis { return .medium }
            return .near
        }
    }

    private static func second(of date: Date) -> Int {
        Int(date.timeIntervalSinceReferenceDate.rounded(.down))
    }

    private static func median(of values: [Int]) -> Int {
        let sorted = values.sorted()
        let count = sorted.count
        precondition(count > 0)
        if count.isMultiple(of: 2) {
            let sum = sorted[count / 2 - 1] + sorted[count / 2]
            return Int((Double(sum) / 2.0).rounded())
        }
        return sorted[count / 2]
    }
}
