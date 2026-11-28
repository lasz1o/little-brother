import LBAppCore
import LBDomain
import SwiftUI

/// Tabs Karte | Umgebung | Mehr, jeweils mit eigenem NavigationStack.
struct MainTabView: View {
    let session: AppSession
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = session.router
        @Bindable var app = session.app
        TabView(selection: $router.selectedTab) {
            Tab("Karte", systemImage: "map", value: AppTab.map) {
                NavigationStack(path: $router.mapPath) {
                    MapScreen(session: session)
                        .navigationDestination(for: AppRoute.self) { RouteDestination(route: $0, session: session) }
                }
                .contentForegroundStyle()
            }
            Tab("Umgebung", systemImage: "location.viewfinder", value: AppTab.nearby) {
                NavigationStack(path: $router.nearbyPath) {
                    NearbyScreen(session: session)
                        .navigationDestination(for: AppRoute.self) { RouteDestination(route: $0, session: session) }
                }
                .contentForegroundStyle()
            }
            Tab("Mehr", systemImage: "ellipsis", value: AppTab.more) {
                NavigationStack(path: $router.morePath) {
                    MoreScreen(session: session)
                        .navigationDestination(for: AppRoute.self) { RouteDestination(route: $0, session: session) }
                }
                .contentForegroundStyle()
            }
        }
        .fullScreenCover(isPresented: $app.isReplayingOnboarding) {
            OnboardingView { session.app.completeOnboarding() }
                .contentForegroundStyle()
        }
        .onChange(of: session.dependencies.deepLinks.pendingURL, initial: true) {
            guard let url = session.dependencies.deepLinks.consume() else { return }
            session.map.clearSelection()
            session.router.open(AppLink(url: url) ?? .invalid)
        }
        // Updateprüfung erst nach Anzeige der Oberfläche; das Modell begrenzt auf einmal pro Tag.
        .task { await session.app.automaticUpdateCheckIfDue() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await session.app.automaticUpdateCheckIfDue() }
        }
    }
}

struct RouteDestination: View {
    let route: AppRoute
    let session: AppSession

    var body: some View {
        switch route {
        case .camera(let id):
            CameraDetailView(model: session.detailModel(for: id), session: session)
        case .invalidLink:
            InvalidLinkView()
        case .warnings:
            WarningSettingsView(dependencies: session.dependencies)
        case .dataStatus:
            DataStatusView(app: session.app)
        case .licenses:
            LicensesView()
        case .privacy:
            PrivacyView(session: session)
        case .legal:
            LegalView()
        }
    }
}

/// Fehleransicht für unbekannte Deep Links; „Zurück“ führt zur Karte.
struct InvalidLinkView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ContentUnavailableView {
            Label("Link nicht erkannt", systemImage: "link")
        } description: {
            Text("Dieser Link verweist auf keine bekannte Kamera.")
                .foregroundStyle(LBColor.secondaryText)
        } actions: {
            Button("Zur Karte") { dismiss() }
                .buttonStyle(.glass)
        }
        .navigationTitle("Link")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("link.invalid")
    }
}
