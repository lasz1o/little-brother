import LBAppCore
import LBData
import LBDomain
import SwiftUI

/// Kurzinfo zur gewählten Kamera (Sheet mit Detents über der Karte).
struct CameraQuickInfoSheet: View {
    let selection: MapModel.Selection
    let session: AppSession
    let onShowDetails: (CameraID) -> Void

    var body: some View {
        switch selection {
        case .resolving:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .missing:
            ContentUnavailableView {
                Label("Kamera nicht mehr vorhanden", systemImage: "questionmark.video")
            } description: {
                Text("Diese Kamera ist im aktuellen Datenstand nicht mehr enthalten.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        case .camera(let camera):
            QuickInfoContent(model: session.detailModel(for: camera), onShowDetails: onShowDetails)
                .id(camera)
        }
    }
}

private struct QuickInfoContent: View {
    @State private var model: CameraDetailModel
    let onShowDetails: (CameraID) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(model: CameraDetailModel, onShowDetails: @escaping (CameraID) -> Void) {
        _model = State(initialValue: model)
        self.onShowDetails = onShowDetails
    }

    var body: some View {
        ScrollView {
            if let camera = model.camera {
                // Bei großer Schrift steht das Symbol über dem Titel, damit dieser nicht zerbricht (wie NearbyRow).
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                VStack(alignment: .leading, spacing: 16) {
                    layout {
                        CameraBadge(camera: camera)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CameraPresentation.title(for: camera))
                                .font(.title3.bold())
                                .fixedSize(horizontal: false, vertical: true)
                            if let distance = model.distanceMeters {
                                Text("\(DistanceText.short(distance)) entfernt")
                                    .font(.subheadline)
                                    .foregroundStyle(LBColor.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)

                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Text("Überwacht: \(camera.zone.displayName)")
                        } icon: {
                            AttributeIcon(systemName: camera.zone.symbolName)
                        }
                        Label {
                            Text("Quelle: \(CameraPresentation.sourceLine(for: camera.source))")
                        } icon: {
                            AttributeIcon(systemName: camera.source.kind.symbolName)
                        }
                        if let exclusion = WarningPolicy.disclosedExclusion(for: camera) {
                            Label {
                                Text("Keine Hinweise: \(exclusion.reason)")
                            } icon: {
                                AttributeIcon(systemName: "bell.slash")
                            }
                            .accessibilityIdentifier("quickInfo.hintExclusion")
                        }
                    }
                    .font(.subheadline)

                    Button {
                        onShowDetails(camera.id)
                    } label: {
                        Text("Details anzeigen")
                            .foregroundStyle(LBColor.onAccent)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("quickInfo.details")

                    Text("Kameradaten © OpenStreetMap-Mitwirkende · ODbL")
                        .font(.caption)
                        .foregroundStyle(LBColor.secondaryText)
                }
                .padding(20)
            } else if model.state == .notFound {
                ContentUnavailableView(
                    "Kamera nicht mehr vorhanden",
                    systemImage: "questionmark.video",
                    description: Text("Diese Kamera ist im aktuellen Datenstand nicht mehr enthalten.").foregroundStyle(LBColor.secondaryText)
                )
            }
        }
        .task { await model.load() }
    }
}

/// Marker der Karte im Kleinen, für die Legende im Filter.
private struct LegendRow: View {
    let fill: UIColor
    var foreground: Color = LBColor.onAccent
    var symbol: String?
    var count: Int?
    let title: LocalizedStringKey

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle().fill(Color(uiColor: fill))
                if let symbol {
                    Image(systemName: symbol).font(.caption2.weight(.bold))
                } else if let count {
                    Text(count.formatted()).font(.caption2.weight(.bold))
                }
            }
            .foregroundStyle(foreground)
            .frame(width: 26, height: 26)
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
            .accessibilityHidden(true)

            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Anzeigefilter der Karte; gilt auch für die Umgebungsliste und wird lokal gespeichert.
struct MapFilterSheet: View {
    @Bindable var model: MapModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LegendRow(fill: LBColor.cameraMarker, symbol: "video.fill", title: "Kamera")
                    LegendRow(fill: LBColor.alprMarker, symbol: "video.fill", title: "Kamera mit Kennzeichenerfassung")
                    LegendRow(fill: LBColor.clusterMarker, foreground: .white, count: 12, title: "Gruppe, die Zahl nennt die Kameras darin")
                } header: {
                    Text("Legende")
                }

                Section {
                    ForEach(CameraType.allCases.filter { $0 != .unknown } + [.unknown], id: \.self) { type in
                        Toggle(isOn: inclusion(of: type, in: \.excludedTypes)) {
                            Label(type == .unknown ? String(localized: "Bauform unbekannt") : type.displayName, systemImage: type.symbolName)
                        }
                        .accessibilityIdentifier("filter.type.\(type)")
                    }
                } header: {
                    Text("Bauform")
                }

                Section {
                    ForEach(SurveillanceZone.allCases.filter { $0 != .unknown } + [.unknown], id: \.self) { zone in
                        Toggle(isOn: inclusion(of: zone, in: \.excludedZones)) {
                            Label(zone == .unknown ? String(localized: "Ohne Angabe") : zone.displayName, systemImage: zone.symbolName)
                        }
                        .accessibilityIdentifier("filter.zone.\(zone)")
                    }
                } header: {
                    Text("Überwachter Bereich")
                }

                Section {
                    Picker("Kennzeichenerfassung", selection: $model.filter.alprMode) {
                        ForEach(CameraFilter.ALPRMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Kennzeichenerfassung")
                } footer: {
                    Text("Der Filter gilt für Karte und Umgebungsliste und wird nur auf diesem iPhone gespeichert.")
                        .foregroundStyle(LBColor.secondaryText)
                }

                Section {
                    Button("Filter zurücksetzen", role: .destructive) { model.resetFilter() }
                        .foregroundStyle(model.filter.isDefault ? LBColor.secondaryText : LBColor.failure)
                        .disabled(model.filter.isDefault)
                        .accessibilityIdentifier("filter.reset")
                }
            }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }

    private func inclusion<Value: Hashable>(
        of value: Value,
        in keyPath: WritableKeyPath<CameraFilter, Set<Value>>
    ) -> Binding<Bool> {
        Binding(
            get: { !model.filter[keyPath: keyPath].contains(value) },
            set: { isIncluded in
                var filter = model.filter
                if isIncluded {
                    filter[keyPath: keyPath].remove(value)
                } else {
                    filter[keyPath: keyPath].insert(value)
                }
                model.filter = filter
            }
        )
    }
}

/// Quellen der Kartenansicht: OSM-Kameradaten (ODbL) getrennt von Apples Basiskarte.
struct AttributionSheet: View {
    let packInfo: PackInfo?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                OpenStreetMapLicenseSection(packInfo: packInfo)
                AppleMapsSection()
            }
            .navigationTitle("Quellen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}

/// Erklärung vor der ersten Standortabfrage („Beim Verwenden“).
struct LocationPrimerView: View {
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "location")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Standort verwenden?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Damit zeigt die Karte deine Umgebung und die Umgebungsliste Kameras in deiner Nähe. LittleBrother nutzt deinen Standort nur auf diesem iPhone, speichert ihn nicht und sendet ihn nicht an uns.")
                Text("Das Kartenbild für den angezeigten Ausschnitt lädt Apple Maps.")
                    .foregroundStyle(LBColor.secondaryText)
                Text("iOS fragt dich gleich nach der Erlaubnis. Du kannst sie jederzeit in den Einstellungen ändern.")
                    .foregroundStyle(LBColor.secondaryText)
                VStack(spacing: 10) {
                    Button {
                        onContinue()
                    } label: {
                        Text("Weiter").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("locationPrimer.continue")
                }
                .controlSize(.large)
                .padding(.top, 8)
            }
            .padding(24)
        }
    }
}

#Preview("Filter") {
    let defaults = UserDefaults(suiteName: "lb.preview.filter") ?? .standard
    MapFilterSheet(
        model: MapModel(
            cameras: InMemoryCameraStore.preview,
            preferences: PreferencesStore(defaults: defaults),
            location: FixedLocationProvider(fix: nil)
        )
    )
}

#Preview("Primer") {
    LocationPrimerView(onContinue: {})
}
