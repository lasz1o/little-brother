import LBAppCore
import SwiftUI

/// Datenschutz: was lokal bleibt, was an Apple und was an den Pack-Host geht.
struct PrivacyView: View {
    let session: AppSession
    @State private var isConfirmingReset = false
    @State private var isResetting = false

    var body: some View {
        List {
            Section {
                PrivacyRow(symbol: "location", title: "Laufende Position", text: "Nur flüchtig im Arbeitsspeicher für Karte, Umgebung und Hinweise. Sie wird nicht gespeichert, nicht protokolliert und nicht an uns gesendet.")
                PrivacyRow(symbol: "mappin", title: "Gewählter Ort (Umgebung)", text: "Wird lokal gespeichert, und zwar nur, wenn du ihn selbst suchst – nie aus GPS.")
                PrivacyRow(symbol: "line.3.horizontal.decrease.circle", title: "Filter und Hinweis-Einstellungen", text: "Lokal auf diesem iPhone.")
                PrivacyRow(symbol: "clock", title: "Hinweis-Sperrzeiten", text: "Nur Kamera-ID und Ablaufzeit, bis zum Ablauf. Es gibt keinen Verlauf.")
                PrivacyRow(symbol: "iphone", title: "Überwachte Regionen (passiv)", text: "Werden von iOS lokal verwaltet und beim Abschalten entfernt. iOS speichert registrierte Regionszentren lokal auch über das Beenden der App hinaus; eines davon ist der Ort der letzten Planung, also dein damaliger Standort.")
                PrivacyRow(symbol: "rectangle.badge.checkmark", title: "Live-Aktivität (Sperrbildschirm)", text: "Zeigt während einer Unterwegs-Sitzung nur Status, Fortbewegung, Zahl der Hinweise, Uhrzeit des letzten Hinweises und Sitzungsende – nie Kameras, Orte, Abstände oder Richtungen. Sie wird lokal aktualisiert und endet mit der Sitzung. Abschaltbar in den iOS-Einstellungen.")
                PrivacyRow(symbol: "eyeglasses", title: "Kamerabrillen-Suche (Bluetooth)", text: "Nur auf deinen Wunsch im Vordergrund. Bluetooth-Werbesignale werden ausschließlich flüchtig im Arbeitsspeicher geprüft – ohne Verlauf, ohne Geräteadressen und ohne Hintergrundsuche.")
            } header: {
                Text("Bleibt auf diesem iPhone")
            }

            Section {
                PrivacyRow(symbol: "map", title: "Kartenansicht", text: "Das Kartenbild lädt Apple Maps. Dabei erfährt Apple den angezeigten Kartenausschnitt; es gelten Apples Datenschutzbestimmungen.")
                PrivacyRow(symbol: "magnifyingglass", title: "Ortssuche", text: "Suchbegriffe gehen an Apple. LittleBrother speichert keine Suchhistorie.")
                PrivacyRow(symbol: "location.north.line", title: "Ortungsdienste", text: "Die Standortbestimmung übernimmt iOS nach Apples Regeln.")
            } header: {
                Text("Geht an Apple")
            }

            Section {
                PrivacyRow(symbol: "externaldrive", title: "Kameradaten-Updates", text: "Die App enthält einen Offline-Datenstand und ruft höchstens einmal täglich signierte Updates für Deutschland von packs.little-brother.de ab. Dabei werden nur Land und Version übermittelt – kein Konto, keine Kennung und niemals dein Standort.")
                if let privacy = URL(string: String(localized: "https://little-brother.de/datenschutz")) {
                    Link(destination: privacy) {
                        Label("Datenschutzerklärung auf little-brother.de", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityHint(Text("Öffnet little-brother.de im Browser."))
                }
            } header: {
                Text("Kameradaten")
            }

            Section {
                PrivacyRow(symbol: "exclamationmark.bubble", title: "Meldungen an OpenStreetMap", text: "Nur wenn du eine Meldung („Kamera fehlt?“ oder ein Problem mit einer Kamera) ausdrücklich bestätigst: Text und Position werden öffentlich und anonym als Hinweis bei OpenStreetMap veröffentlicht (ODbL). Bei „Kamera fehlt?“ ist die Position dein GPS-Standort, sonst die Position der Kamera. OpenStreetMap verarbeitet dabei deine IP-Adresse. LittleBrother speichert die Meldung nicht.")
                Link(destination: ReportText.osmfPrivacyPolicy) {
                    Label("Datenschutzerklärung der OSMF", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint(Text("Öffnet osmfoundation.org im Browser."))
                PrivacyRow(symbol: "number", title: "Meldezähler", text: "Gegen Spam zählt die App auf diesem iPhone, wie viele Meldungen du heute gesendet hast (nur Datum und Anzahl, höchstens 10 pro Tag). Der Zähler bleibt beim Zurücksetzen erhalten.")
                PrivacyRow(symbol: "location.north.line", title: "Kompass", text: "Die Blickrichtung wird nur gemessen, wenn du sie für eine Meldung bestimmst, und nur auf deinen Wunsch übernommen.")
            } header: {
                Text("Geht an OpenStreetMap (nur beim Melden)")
            } footer: {
                #if DEBUG
                Text("Debug-Builds senden an den Testserver von OpenStreetMap, veröffentlichte Builds an openstreetmap.org.")
                    .foregroundStyle(LBColor.secondaryText)
                #endif
            }

            Section {
                PrivacyRow(symbol: "doc.text", title: "Technische Brillen-Berichte", text: "Nur wenn du nach einer Suche selbst auf „Bericht erstellen …“ tippst und den Vorschautext teilst (per GitHub-Issue, Mail, Kopie oder Teilen-Dialog). Der Bericht enthält technische Angaben zur Suche und zu erkannten Signaturen, aber keinen Ort, keine Uhrzeit, keine Geräteadresse und keine Klartext-Namen. Nutzdaten werden auf die ersten 8 Bytes gekürzt. Die Vorschau zeigt den vollständigen Inhalt.")
            } header: {
                Text("Nur auf deinen Wunsch geteilt")
            }

            Section {
                Label("Kein Konto, keine Werbung, keine Analyse-Dienste, kein Tracking.", systemImage: "checkmark.shield")
            } header: {
                Text("Nicht erhoben")
            }

            Section {
                Button(role: .destructive) {
                    isConfirmingReset = true
                } label: {
                    Label("Alle lokalen Einstellungen zurücksetzen", systemImage: "trash")
                }
                .foregroundStyle(LBColor.failure)
                .disabled(isResetting)
                .accessibilityIdentifier("privacy.reset")
                // Am Button verankert, damit die Rückfrage auf ihn zeigt.
                .confirmationDialog("Alle lokalen Einstellungen zurücksetzen?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
                    Button("Zurücksetzen", role: .destructive) {
                        isResetting = true
                        Task {
                            await session.resetLocalSettings()
                            isResetting = false
                        }
                    }
                } message: {
                    Text("Danach erscheint die Einführung erneut.")
                }
            } footer: {
                Text("Löscht Filter, gewählten Ort, Hinweis- und Brillen-Einstellungen, Sperrzeiten und beendet laufende Hinweise. Die Kameradaten bleiben erhalten.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .navigationTitle("Datenschutz")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PrivacyRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(LBColor.secondaryText)
            }
        } icon: {
            AttributeIcon(systemName: symbol)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        PrivacyView(session: AppSession(dependencies: AppDependencies(mode: .fixtures)))
    }
}
