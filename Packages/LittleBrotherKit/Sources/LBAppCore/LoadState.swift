import Foundation

/// Ladezustand eines Screens. `previous` hält den zuletzt gezeigten Inhalt, damit
/// Neuladen und Fehler den Bildschirm nicht leeren.
public enum LoadState<Value: Sendable>: Sendable {
    case idle
    case loading(previous: Value?)
    case loaded(Value)
    /// Erfolgreich geladen, aber ohne Treffer.
    case empty
    case failed(message: String, previous: Value?)

    /// Aktueller oder zuletzt gültiger Inhalt.
    public var value: Value? {
        switch self {
        case .idle, .empty: nil
        case .loading(let previous), .failed(_, let previous): previous
        case .loaded(let value): value
        }
    }

    public var isLoading: Bool {
        if case .loading = self { true } else { false }
    }

    public var errorMessage: String? {
        if case .failed(let message, _) = self { message } else { nil }
    }
}

extension LoadState: Equatable where Value: Equatable {}
