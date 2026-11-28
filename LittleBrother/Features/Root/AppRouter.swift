import LBAppCore
import LBDomain
import Observation

enum AppTab: Hashable {
    case map
    case nearby
    case more
}

/// Typisierte Routen; sie tragen IDs, keine Modelle.
enum AppRoute: Hashable {
    case camera(CameraID)
    /// Deep Link mit unbekanntem Inhalt.
    case invalidLink
    case warnings
    case dataStatus
    case licenses
    case privacy
    case legal
}

/// Tab-Auswahl und je ein Navigationspfad pro Tab.
@MainActor
@Observable
final class AppRouter {
    var selectedTab: AppTab = .map
    var mapPath: [AppRoute] = []
    var nearbyPath: [AppRoute] = []
    var morePath: [AppRoute] = []

    /// Deep Links öffnen im Karten-Tab; „Zurück“ führt dann zur Karte.
    func open(_ link: AppLink) {
        selectedTab = .map
        switch link {
        case .camera(let id): mapPath = [.camera(id)]
        case .invalid: mapPath = [.invalidLink]
        }
    }

    func show(_ route: AppRoute, in tab: AppTab) {
        selectedTab = tab
        switch tab {
        case .map: mapPath = [route]
        case .nearby: nearbyPath = [route]
        case .more: morePath = [route]
        }
    }

    func reset() {
        selectedTab = .map
        mapPath = []
        nearbyPath = []
        morePath = []
    }
}
