import Foundation
import LBDomain
import Observation

/// Ortssuche mit entprellten Vorschlägen. Anfragen gehen an Apple; es gibt keine eigene Suchhistorie.
@MainActor
@Observable
public final class PlaceSearchModel {
    nonisolated public static let defaultDebounce = Duration.milliseconds(250)
    nonisolated public static let minimumQueryLength = 2

    public private(set) var suggestions: LoadState<[PlaceSuggestion]> = .idle
    public private(set) var isResolving = false
    public private(set) var resolveFailed = false

    private var storedQuery = ""

    @ObservationIgnored private let searcher: any PlaceSearching
    @ObservationIgnored private let debouncer: any Debouncing
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?

    public init(searcher: any PlaceSearching, debouncer: any Debouncing = SleepDebouncer(PlaceSearchModel.defaultDebounce)) {
        self.searcher = searcher
        self.debouncer = debouncer
    }

    public var query: String {
        get { storedQuery }
        set {
            guard newValue != storedQuery else { return }
            storedQuery = newValue
            resolveFailed = false
            scheduleSearch()
        }
    }

    /// Löst einen Vorschlag in einen Ort auf; `nil` bei Fehler oder ohne Treffer.
    public func select(_ suggestion: PlaceSuggestion) async -> ManualPlace? {
        isResolving = true
        defer { isResolving = false }
        do {
            guard let place = try await searcher.resolve(suggestion) else {
                resolveFailed = true
                return nil
            }
            return place
        } catch {
            resolveFailed = true
            return nil
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let trimmed = storedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minimumQueryLength else {
            suggestions = .idle
            searchTask = nil
            return
        }
        let debouncer = self.debouncer
        searchTask = Task { [weak self] in
            do { try await debouncer.wait() } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.suggestions = .loading(previous: self.suggestions.value)
            do {
                let results = try await self.searcher.suggestions(for: trimmed)
                guard !Task.isCancelled else { return }
                self.suggestions = results.isEmpty ? .empty : .loaded(results)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.suggestions = .failed(
                    message: String(localized: "Die Suche ist gerade nicht verfügbar. Prüfe die Internetverbindung."),
                    previous: nil
                )
            }
        }
    }
}

/// Feste Ortsliste ohne Netz für Fixture-Modus, Previews und Tests.
@MainActor
public final class StaticPlaceSearch: PlaceSearching {
    public let places: [ManualPlace]

    public init(places: [ManualPlace]) {
        self.places = places
    }

    public func suggestions(for query: String) async throws -> [PlaceSuggestion] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return places
            .filter { $0.name.localizedStandardContains(needle) }
            .map { PlaceSuggestion(id: $0.name, title: $0.name, subtitle: String(localized: "Beispielort")) }
    }

    public func resolve(_ suggestion: PlaceSuggestion) async throws -> ManualPlace? {
        places.first { $0.name == suggestion.id }
    }

    /// Orte rund um die Beispielkameras von `InMemoryCameraStore.preview`.
    public static var preview: StaticPlaceSearch {
        StaticPlaceSearch(places: [
            ManualPlace(name: "Alexanderplatz, Berlin", coordinate: Coordinate(latitude: 52.5219, longitude: 13.4132)),
            ManualPlace(name: "Berliner Dom, Berlin", coordinate: Coordinate(latitude: 52.5191, longitude: 13.4010)),
            ManualPlace(name: "Hamburg Hauptbahnhof", coordinate: Coordinate(latitude: 53.5528, longitude: 10.0067)),
        ])
    }
}
