import Foundation
import LBDomain
import Synchronization

/// Stabile `CameraQuerying`-Instanz, deren Datenquelle atomar ausgetauscht wird.
/// Scheitert eine Abfrage, weil die Quelle währenddessen ersetzt (und geschlossen) wurde,
/// wird sie mit der neuen Quelle wiederholt.
final class SwitchableCameraStore: CameraQuerying, Sendable {
    private struct Slot: Sendable {
        var store: any CameraQuerying
        var version: UInt64
    }

    private static let maxAttempts = 3
    private let slot: Mutex<Slot>

    init(_ initial: any CameraQuerying) {
        slot = Mutex(Slot(store: initial, version: 0))
    }

    var current: any CameraQuerying {
        slot.withLock { $0.store }
    }

    /// Setzt die neue Quelle und liefert die bisherige zurück.
    @discardableResult
    func replace(with store: any CameraQuerying) -> any CameraQuerying {
        slot.withLock { slot in
            let previous = slot.store
            slot.store = store
            slot.version &+= 1
            return previous
        }
    }

    func cameras(in rect: GeoRect, filter: CameraFilter, limit: Int) async throws -> [Camera] {
        try await perform { try await $0.cameras(in: rect, filter: filter, limit: limit) }
    }

    func count(in rect: GeoRect, filter: CameraFilter) async throws -> Int {
        try await perform { try await $0.count(in: rect, filter: filter) }
    }

    func aggregates(in rect: GeoRect, cellSizeDegrees: Double, filter: CameraFilter) async throws -> [CameraAggregate] {
        try await perform { try await $0.aggregates(in: rect, cellSizeDegrees: cellSizeDegrees, filter: filter) }
    }

    func cameras(near center: Coordinate, radiusMeters: Double, filter: CameraFilter, limit: Int) async throws
        -> [CameraDistance]
    {
        try await perform {
            try await $0.cameras(near: center, radiusMeters: radiusMeters, filter: filter, limit: limit)
        }
    }

    func camera(id: CameraID) async throws -> Camera? {
        try await perform { try await $0.camera(id: id) }
    }

    private func perform<T: Sendable>(_ operation: (any CameraQuerying) async throws -> T) async throws -> T {
        var attempt = slot.withLock { $0 }
        for _ in 1..<Self.maxAttempts {
            do {
                return try await operation(attempt.store)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let latest = slot.withLock { $0 }
                guard latest.version != attempt.version else { throw error }
                attempt = latest
            }
        }
        return try await operation(attempt.store)
    }
}
