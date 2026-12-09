import LBAppCore
import SwiftUI

/// Erklärschritt beim ersten Besuch des Tabs „Brillen“.
/// Löst keine Bluetooth-Systemabfrage aus; bietet zwei gleichwertige Wahlmöglichkeiten.
struct GlassesIntroView: View {
    let model: GlassesScanModel

    var body: some View {
        List {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Experimentell. Ohne Gewähr.")
                            .font(.headline)
                        Text("Sucht auf deinen Wunsch im Vordergrund nach bekannten Bluetooth-Signalen von Kamerabrillen.")
                            .font(.subheadline)
                            .foregroundStyle(LBColor.secondaryText)
                    }
                } icon: {
                    AttributeIcon(systemName: "eyeglasses")
                }
                .accessibilityElement(children: .combine)
            }

            Section {
                IntroStatementRow(
                    symbol: "wave.3.right",
                    title: "Nur Bluetooth im Vordergrund",
                    text: "Die Suche läuft nur, solange diese App offen ist – höchstens 30 Minuten. Im Hintergrund findet unter iOS keine Suche statt."
                )
                IntroStatementRow(
                    symbol: "exclamationmark.circle",
                    title: "Getragene Brillen funken selten",
                    text: "Viele Brillen senden vor allem beim Einschalten, Koppeln oder Herausnehmen aus dem Etui. „Nichts gefunden“ heißt nicht, dass keine Brille da ist."
                )
                IntroStatementRow(
                    symbol: "eye.trianglebadge.exclamationmark",
                    title: "Keine Gewähr, keine Aufnahme-Erkennung",
                    text: "Fehlalarme durch andere Geräte sind möglich. Ein Hinweis zeigt nur ein Funksignal – nicht, ob gerade aufgenommen wird. Die Erkennung lebt von Rückmeldungen."
                )
                IntroStatementRow(
                    symbol: "lock.shield",
                    title: "Es wird nichts gespeichert",
                    text: "Alle Funksignale bleiben nur flüchtig im Arbeitsspeicher. Du kannst nach der Suche freiwillig einen stark gekürzten Bericht teilen – ohne Ort, Uhrzeit oder Namen."
                )
            } header: {
                Text("Was die Suche kann – und was nicht")
            }

            Section {
                NavigationLink(value: AppRoute.glassesInfo) {
                    HStack(spacing: 12) {
                        Image(systemName: "info.circle")
                            .font(.title3)
                            .foregroundStyle(LBColor.secondaryText)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        Text("So erkennst du Kamerabrillen")
                    }
                }
                .accessibilityIdentifier("glasses.infoLink")
            }

            Section {
                Button {
                    model.completeIntro(offerReports: true)
                } label: {
                    Text("Berichte anbieten")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .accessibilityIdentifier("glasses.intro.enableReports")

                Button {
                    model.completeIntro(offerReports: false)
                } label: {
                    Text("Ohne Berichte")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .accessibilityIdentifier("glasses.intro.withoutReports")
            } footer: {
                Text("Beide Wege öffnen die Suche und lassen sich jederzeit im Tab „Brillen“ ändern. Erst beim Start der Suche fragt iOS nach der Bluetooth-Erlaubnis.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .navigationTitle("Brillen")
    }
}

private struct IntroStatementRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(LBColor.secondaryText)
            }
        } icon: {
            AttributeIcon(systemName: symbol)
        }
        .accessibilityElement(children: .combine)
    }
}
