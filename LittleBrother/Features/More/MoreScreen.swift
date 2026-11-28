import LBAppCore
import SwiftUI

struct MoreScreen: View {
    let session: AppSession

    var body: some View {
        List {
            Section {
                NavigationLink(value: AppRoute.warnings) {
                    Label("Hinweise", systemImage: "bell")
                }
                .accessibilityIdentifier("more.warnings")
            }

            Section("Daten") {
                NavigationLink(value: AppRoute.dataStatus) {
                    Label("Datenstand & Speicher", systemImage: "externaldrive")
                }
                .accessibilityIdentifier("more.dataStatus")
                NavigationLink(value: AppRoute.licenses) {
                    Label("Quellen & Lizenzen", systemImage: "book.closed")
                }
                .accessibilityIdentifier("more.licenses")
            }

            Section("Datenschutz & Rechtliches") {
                NavigationLink(value: AppRoute.privacy) {
                    Label("Datenschutz", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("more.privacy")
                NavigationLink(value: AppRoute.legal) {
                    Label("Über & Rechtliches", systemImage: "info.circle")
                }
                .accessibilityIdentifier("more.legal")
            }

            Section {
                Button {
                    session.app.replayOnboarding()
                } label: {
                    Label("Einführung erneut anzeigen", systemImage: "sparkles")
                }
                .accessibilityIdentifier("more.onboarding")
            }
        }
        .navigationTitle("Mehr")
    }
}

#Preview {
    NavigationStack {
        MoreScreen(session: AppSession(dependencies: AppDependencies(mode: .fixtures)))
    }
}
