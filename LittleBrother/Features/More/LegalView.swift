import SwiftUI

/// Über & Rechtliches: Angaben zur App sowie Links auf Support, Impressum und Datenschutzerklärung.
struct LegalView: View {
    var body: some View {
        List {
            Section("Über") {
                LabeledContent("App", value: "LittleBrother")
                LabeledContent("Version", value: AppInfo.version)
                Text("Eine Karte bekannter, stationärer Überwachungskameras in Deutschland – lokal, ohne Konto und ohne Tracking.")
                    .foregroundStyle(LBColor.secondaryText)
                if let support = URL(string: String(localized: "https://little-brother.de/support")) {
                    Link(destination: support) {
                        Label("Website & Support", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityHint(Text("Öffnet little-brother.de im Browser."))
                    .accessibilityIdentifier("legal.support")
                }
            }

            Section("Impressum") {
                Text("Angaben gemäß § 5 DDG findest du im Impressum auf der Projekt-Website.")
                if let imprint = URL(string: String(localized: "https://little-brother.de/impressum")) {
                    Link(destination: imprint) {
                        Label("Impressum öffnen", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityHint(Text("Öffnet little-brother.de im Browser."))
                    .accessibilityIdentifier("legal.imprint")
                }
            }

            Section("Datenschutzerklärung") {
                Text("Was die App mit Daten macht, beschreibt „Mehr › Datenschutz“ sowie die Datenschutzerklärung auf der Projekt-Website.")
                if let privacy = URL(string: String(localized: "https://little-brother.de/datenschutz")) {
                    Link(destination: privacy) {
                        Label("Datenschutzerklärung öffnen", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityHint(Text("Öffnet little-brother.de im Browser."))
                    .accessibilityIdentifier("legal.privacyPolicy")
                }
            }
        }
        .navigationTitle("Über & Rechtliches")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { LegalView() }
}
