import LBAppCore
import LBDomain
import MapKit

/// Ortssuche über Apple MapKit, auf Deutschland beschränkt. Suchbegriffe und Ergebnisse
/// werden weder gespeichert noch geloggt.
@MainActor
final class MapKitPlaceSearch: NSObject, PlaceSearching {
    private static let germany = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 51.16, longitude: 10.45),
        span: MKCoordinateSpan(latitudeDelta: 8.4, longitudeDelta: 9.8)
    )

    private var completer: MKLocalSearchCompleter?
    private var pending: (request: Int, continuation: CheckedContinuation<[PlaceSuggestion], any Error>)?
    private var requestCounter = 0
    /// Vorschläge der letzten Antwort, um sie per ID wieder aufzulösen.
    private var completions: [String: MKLocalSearchCompletion] = [:]
    private var lastSuggestions: (fragment: String, suggestions: [PlaceSuggestion])?

    func suggestions(for query: String) async throws -> [PlaceSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var completer = activeCompleter()
        // Ein unveränderter Suchtext löst beim Completer keine neue Antwort aus: letzte Antwort
        // wiederverwenden bzw. nach einem Fehler mit frischem Completer erneut suchen.
        if completer.queryFragment == trimmed, pending == nil, !completer.isSearching {
            if let last = lastSuggestions, last.fragment == trimmed { return last.suggestions }
            completer.delegate = nil
            self.completer = nil
            completer = activeCompleter()
        }
        requestCounter += 1
        let request = requestCounter
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending?.continuation.resume(throwing: CancellationError())
                pending = (request, continuation)
                completer.queryFragment = trimmed
            }
        } onCancel: {
            // Nur die eigene Anfrage beenden, nie eine inzwischen neuere.
            Task { @MainActor [weak self] in self?.finish(request: request, with: .failure(CancellationError())) }
        }
    }

    func resolve(_ suggestion: PlaceSuggestion) async throws -> ManualPlace? {
        guard let completion = completions[suggestion.id] else { return nil }
        let request = MKLocalSearch.Request(completion: completion)
        request.region = Self.germany
        request.regionPriority = .required
        let response: MKLocalSearch.Response
        do {
            response = try await MKLocalSearch(request: request).start()
        } catch let error as MKError where error.code == .placemarkNotFound {
            return nil
        }
        guard let item = response.mapItems.first else { return nil }
        let coordinate = item.location.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return ManualPlace(
            name: suggestion.title,
            coordinate: Coordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
        )
    }

    private func activeCompleter() -> MKLocalSearchCompleter {
        if let completer { return completer }
        let completer = MKLocalSearchCompleter()
        completer.region = Self.germany
        completer.regionPriority = .required
        completer.resultTypes = [.address, .pointOfInterest]
        completer.delegate = self
        self.completer = completer
        return completer
    }

    private func finish(request: Int? = nil, with result: Result<[PlaceSuggestion], any Error>) {
        guard let pending, request == nil || pending.request == request else { return }
        self.pending = nil
        pending.continuation.resume(with: result)
    }

    private func deliver(_ results: [MKLocalSearchCompletion], for fragment: String) {
        var lookup: [String: MKLocalSearchCompletion] = [:]
        var suggestions: [PlaceSuggestion] = []
        for completion in results {
            let id = "\(completion.title)\u{1F}\(completion.subtitle)"
            guard lookup[id] == nil else { continue }
            lookup[id] = completion
            suggestions.append(PlaceSuggestion(id: id, title: completion.title, subtitle: completion.subtitle))
        }
        completions = lookup
        lastSuggestions = (fragment, suggestions)
        finish(with: .success(suggestions))
    }
}

// Der Completer meldet sich auf dem Main Thread, auf dem er erzeugt wurde; die isolierte
// Konformität prüft das zur Laufzeit.
extension MapKitPlaceSearch: @MainActor MKLocalSearchCompleterDelegate {
    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        deliver(completer.results, for: completer.queryFragment)
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) {
        // „Nichts gefunden“ ist kein Verbindungsfehler.
        if (error as? MKError)?.code == .placemarkNotFound {
            deliver([], for: completer.queryFragment)
        } else {
            lastSuggestions = nil
            finish(with: .failure(error))
        }
    }
}
