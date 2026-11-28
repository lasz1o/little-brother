import Foundation

/// Wartezeit vor einer entprellten Abfrage; in Tests ersetzbar.
public protocol Debouncing: Sendable {
    /// Kehrt nach der Wartezeit zurück oder wirft `CancellationError`, wenn die Aufgabe abgebrochen wurde.
    func wait() async throws
}

public struct SleepDebouncer: Debouncing {
    public var duration: Duration

    public init(_ duration: Duration) {
        self.duration = duration
    }

    public func wait() async throws {
        try await Task.sleep(for: duration)
    }
}
