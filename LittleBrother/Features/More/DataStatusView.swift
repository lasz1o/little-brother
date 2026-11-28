import LBAppCore
import LBData
import LBDomain
import SwiftUI

/// Datenstand & Speicher: Generation, Stand, Größe, Herkunft und manuelle Updateprüfung.
struct DataStatusView: View {
    let app: AppModel

    var body: some View {
        List {
            if let info = app.packInfo {
                if app.isDataStale {
                    Section {
                        Label {
                            if app.updatesConfigured {
                                Text("Die Kameradaten sind älter als sieben Tage. Neue Kameras können fehlen, entfernte noch angezeigt werden.")
                            } else {
                                Text("Die Kameradaten sind älter als 60 Tage. Neue Kameras können fehlen, entfernte noch angezeigt werden. Neue Daten kommen mit App-Updates.")
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(LBColor.warning)
                        }
                    }
                }

                Section("Kameradaten") {
                    LabeledContent("Datenstand", value: PackDateText.long(info.sourceSnapshotAt))
                    LabeledContent("Erstellt", value: PackDateText.long(info.createdAt))
                    LabeledContent("Generation", value: String(info.generation))
                    LabeledContent("Kameras", value: info.recordCount.formatted())
                    LabeledContent("Herkunft", value: info.origin.displayName)
                    LabeledContent("Speicher", value: storageText(fallback: info.sizeBytes))
                    LabeledContent("Lizenz", value: "\(info.license) · \(attributionText(info.attribution))")
                }
            }

            Section {
                if app.isFixture {
                    Text("Beispieldaten für Tests und Vorschau. Es findet keine Netzwerkprüfung statt.")
                        .foregroundStyle(LBColor.secondaryText)
                } else if app.updatesConfigured {
                    Button {
                        Task { await app.checkForUpdatesNow() }
                    } label: {
                        HStack {
                            Text("Jetzt prüfen")
                            Spacer()
                            if app.manualCheck == .checking { ProgressView() }
                        }
                    }
                    .disabled(app.manualCheck == .checking)
                    .accessibilityIdentifier("dataStatus.check")
                    if let result = resultText {
                        Text(result)
                            .font(.footnote)
                            .foregroundStyle(LBColor.secondaryText)
                    }
                    if let last = app.lastSuccessfulCheck {
                        LabeledContent("Zuletzt geprüft", value: PackDateText.long(last))
                    }
                } else {
                    Label("Die Kameradaten sind in der App enthalten. Neue Datenstände kommen mit App-Updates – es findet keine automatische Netzabfrage statt.", systemImage: "internaldrive")
                        .foregroundStyle(LBColor.secondaryText)
                }
                if app.appUpdateRequired {
                    Label("Ein neuerer Datenstand erfordert ein App-Update.", systemImage: "arrow.down.circle")
                        .foregroundStyle(LBColor.warning)
                }
            } header: {
                Text("Aktualisierung")
            } footer: {
                if app.updatesConfigured {
                    Text("Die App prüft höchstens einmal pro Tag auf neue Daten. Dabei werden nur Land und Version abgefragt, nie dein Standort.")
                        .foregroundStyle(LBColor.secondaryText)
                }
            }
        }
        .navigationTitle("Datenstand & Speicher")
        .navigationBarTitleDisplayMode(.inline)
        .task { await app.refreshStorageInfo() }
    }

    /// Die Attribution im Pack ist deutsch; die bekannte OSM-Zeile in der Sprache der App zeigen.
    private func attributionText(_ attribution: String) -> String {
        attribution == "© OpenStreetMap-Mitwirkende" ? String(localized: "© OpenStreetMap-Mitwirkende") : attribution
    }

    private func storageText(fallback: Int64) -> String {
        let bytes = app.storageBytes ?? fallback
        return bytes > 0 ? bytes.formatted(.byteCount(style: .file)) : String(localized: "nicht ermittelt")
    }

    private var resultText: String? {
        switch app.manualCheck {
        case .idle, .checking: nil
        case .finished(.upToDate), .finished(.skipped): String(localized: "Die Kameradaten sind aktuell.")
        case .finished(.updated): String(localized: "Neue Kameradaten wurden geprüft und aktiviert.")
        case .finished(.disabled): String(localized: "Updates sind in diesem Build deaktiviert.")
        case .finished(.appUpdateRequired): String(localized: "Für neue Kameradaten ist ein App-Update nötig.")
        case .failed(let error): PackErrorText.updateFailure(error)
        }
    }
}

#Preview {
    let defaults = UserDefaults(suiteName: "lb.preview.data") ?? .standard
    let app = AppModel(source: .fixture(.fixture(recordCount: 60)), preferences: PreferencesStore(defaults: defaults))
    return NavigationStack {
        DataStatusView(app: app)
    }
    .task { await app.start() }
}
