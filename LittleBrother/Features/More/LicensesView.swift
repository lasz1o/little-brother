import LBData
import LBDomain
import SwiftUI

/// Quellen & Lizenzen: OSM/ODbL, Apple Maps, GRDB, App-Code.
struct LicensesView: View {
    var body: some View {
        List {
            OpenStreetMapLicenseSection(packInfo: nil)
            AppleMapsSection()

            Section {
                DisclosureGroup("GRDB.swift · MIT-Lizenz") {
                    Text(Self.grdbLicense)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            } header: {
                Text("Software von Dritten")
            } footer: {
                Text("SQLite-Zugriff für die lokale Kameradatenbank.")
                    .foregroundStyle(LBColor.secondaryText)
            }

            Section("App-Code") {
                Text("Der Quellcode von LittleBrother steht unter der Apache-Lizenz 2.0.")
                if let repo = URL(string: "https://github.com/lasz1o/little-brother") {
                    Link(destination: repo) {
                        Label("Quellcode auf GitHub", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityHint(Text("Öffnet github.com im Browser."))
                }
            }
        }
        .navigationTitle("Quellen & Lizenzen")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("licenses.list")
    }

    // Wortlaut aus GRDB.swift 7.11.1 (LICENSE).
    private static let grdbLicense = """
        Copyright (C) 2015-2025 Gwendal Roué

        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """
}

/// OSM-Attribution und ODbL-Hinweise; gemeinsam für Karten-Sheet und „Quellen & Lizenzen“.
struct OpenStreetMapLicenseSection: View {
    let packInfo: PackInfo?

    var body: some View {
        Section {
            Text("Die Kameradaten stammen aus OpenStreetMap und stehen unter der Open Database License (ODbL) 1.0.")
            Text("© OpenStreetMap-Mitwirkende")
                .font(.headline)
            if let packInfo {
                LabeledContent("Datenstand", value: PackDateText.short(packInfo.sourceSnapshotAt))
            }
            if let copyright = URL(string: "https://www.openstreetmap.org/copyright") {
                // Beschreibender Text statt der nackten URL: VoiceOver liest sie sonst Zeichen für Zeichen,
                // und bei großer Schrift lässt sie sich nicht umbrechen.
                Link(destination: copyright) {
                    Label("Copyright und Lizenz bei OpenStreetMap", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint(Text("Öffnet openstreetmap.org im Browser."))
                .accessibilityIdentifier("licenses.osmCopyright")
            }
            if let odbl = URL(string: "https://opendatacommons.org/licenses/odbl/1-0/") {
                Link(destination: odbl) {
                    Label("Lizenztext der ODbL 1.0", systemImage: "arrow.up.right.square")
                }
            }
            Text("Die abgeleitete Kameradatenbank dieser App steht unter der ODbL 1.0 zum Download bereit.")
            if let dataURL = URL(string: String(localized: "https://little-brother.de/daten")) {
                Link(destination: dataURL) {
                    Label("Kameradatenbank herunterladen (ODbL)", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint(Text("Öffnet little-brother.de im Browser."))
                .accessibilityIdentifier("licenses.dataDownload")
            }
        } header: {
            Text("Kameradaten")
        }
    }
}

/// Apple Maps als getrennte Quelle; Apple-Kartendaten werden nie gespeichert oder übernommen.
struct AppleMapsSection: View {
    var body: some View {
        Section {
            Text("Kartenbild und Ortssuche stammen von Apple Maps. Sie sind eine eigene Quelle und werden von LittleBrother weder gespeichert noch mit den Kameradaten vermischt.")
            Text("Apples rechtliche Hinweise öffnet der Link unten links in der Karte, neben dem Apple-Maps-Logo.")
                .foregroundStyle(LBColor.secondaryText)
        } header: {
            Text("Basiskarte")
        }
    }
}

#Preview {
    NavigationStack { LicensesView() }
}
