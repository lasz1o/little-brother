import Foundation
import LBDomain

public struct PlaceSuggestion: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String

    public init(id: String, title: String, subtitle: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
    }
}

/// Ortssuche (Apple MapKit). Es gibt keine eigene serverseitige Suchhistorie; Anfragen gehen an Apple.
@MainActor
public protocol PlaceSearching: AnyObject {
    func suggestions(for query: String) async throws -> [PlaceSuggestion]
    func resolve(_ suggestion: PlaceSuggestion) async throws -> ManualPlace?
}
