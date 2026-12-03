import LBAppCore
import LBData
import LBDomain
import SwiftUI

/// Kamerakarte mit schwebenden Bedienelementen, Datenstand und dauerhafter OSM-Attribution.
struct MapScreen: View {
    let session: AppSession
    /// Vom Nutzer geöffnetes Sheet (Suche, Filter, Quellen); Kurzinfo und Primer folgen dem Modell.
    @State private var requestedSheet: MapSheet?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private var map: MapModel { session.map }

    var body: some View {
        CameraMapView(
            model: map,
            content: map.state.value,
            focus: map.focus,
            selectionID: map.selection?.id,
            showsUserLocation: session.dependencies.location.access.authorization.allowsForegroundUse,
            reduceMotion: reduceMotion,
            bottomInset: 0
        )
        .ignoresSafeArea()
        .overlay(alignment: .top) { topControls }
        .safeAreaInset(edge: .bottom) {
            bottomBar
        }
        .toolbar(.hidden, for: .navigationBar)
        // Ein einziges Sheet: Wechsel (z. B. Kurzinfo → Filter) ersetzt das offene, statt still zu scheitern.
        .sheet(item: activeSheet) { sheet in
            sheetContent(sheet)
        }
        .alert("Standortzugriff ist ausgeschaltet", isPresented: promptBinding(.denied)) {
            Button("Einstellungen öffnen") {
                map.dismissLocationPrompt()
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            }
            Button("Abbrechen", role: .cancel) { map.dismissLocationPrompt() }
        } message: {
            Text("Du kannst den Zugriff in den Einstellungen erlauben. Karte und Umgebungsliste funktionieren auch ohne Standort.")
        }
        .alert("Standort nicht verfügbar", isPresented: promptBinding(.unavailable)) {
            Button("OK", role: .cancel) { map.dismissLocationPrompt() }
        } message: {
            Text("Dein Standort konnte gerade nicht bestimmt werden. Versuche es später erneut.")
        }
        .task {
            if !(session.app.isFixture && FixtureOptions.current.startsAtWideZoom) {
                await map.focusOnUserIfAuthorized()
            }
        }
        .onChange(of: session.app.packGeneration) {
            Task { await map.packDidChange() }
        }
    }

    // MARK: Bedienelemente

    private var topControls: some View {
        HStack(alignment: .top) {
            WarningStatusButton(dependencies: session.dependencies) { isRunning in
                present(isRunning ? .sessionDetails : .sessionStart)
            }
            Spacer(minLength: 16)
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 8) {
                    MapControlButton(symbol: "magnifyingglass", label: "Ort suchen", identifier: "map.search") {
                        present(.search)
                    }
                    MapControlButton(
                        symbol: map.filter.isDefault ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill",
                        label: map.filter.isDefault ? "Filter" : "Filter, aktiv",
                        identifier: "map.filter"
                    ) {
                        present(.filter)
                    }
                    locationButton
                    MapControlButton(symbol: "video.badge.plus", label: "Kamera fehlt? Melden", identifier: "map.report") {
                        present(.reportMissing)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder private var locationButton: some View {
        let authorization = session.dependencies.location.access.authorization
        let isDenied = authorization == .denied || authorization == .restricted
        if map.isLocating {
            ProgressView()
                .frame(width: LBMetrics.minimumTapTarget, height: LBMetrics.minimumTapTarget)
                .glassEffect(in: .circle)
                .accessibilityLabel(Text("Standort wird bestimmt"))
        } else {
            MapControlButton(
                symbol: isDenied ? "location.slash" : "location",
                label: isDenied ? "Meine Position, Standortzugriff ausgeschaltet" : "Meine Position",
                identifier: "map.location"
            ) {
                map.clearSelection()
                Task { await map.showUserLocation() }
            }
        }
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusBanner
            VStack(alignment: .trailing, spacing: -16) {
                dataChip
                    .zIndex(1)
                attributionButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: session.app.isDataStale)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: session.app.manualCheck == .checking)
    }

    @ViewBuilder private var dataChip: some View {
        let isUpdating = session.app.manualCheck == .checking
        if let info = session.app.packInfo, session.app.isDataStale || isUpdating {
            let canRefresh = session.app.updatesConfigured && !session.app.appUpdateRequired
            DataStatusChip(
                info: info,
                isStale: session.app.isDataStale,
                isUpdating: isUpdating,
                canRefresh: canRefresh
            ) {
                if canRefresh {
                    Task { await session.app.checkForUpdatesNow() }
                } else {
                    session.router.show(.dataStatus, in: .more)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
        }
    }

    private var attributionButton: some View {
        Button {
            present(.attribution)
        } label: {
            Text("© OSM")
                .font(.caption.weight(.medium))
                .underline()
                .foregroundStyle(LBColor.secondaryText)
                .fixedSize(horizontal: true, vertical: true)
                .frame(minWidth: LBMetrics.minimumTapTarget, minHeight: LBMetrics.minimumTapTarget, alignment: .bottomTrailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(minWidth: LBMetrics.minimumTapTarget, minHeight: LBMetrics.minimumTapTarget, alignment: .bottomTrailing)
        .contentShape(.rect)
        .accessibilityLabel(Text("Kameradaten © OpenStreetMap-Mitwirkende · ODbL"))
        .accessibilityHint(Text("Zeigt Quellen und Lizenz der Kameradaten."))
        .accessibilityIdentifier("map.attribution")
    }

    @ViewBuilder private var statusBanner: some View {
        if session.network.isOffline {
            MapStatusBanner(
                symbol: "wifi.slash",
                text: Text("Offline: Das Kartenbild kann fehlen. Kameras und Umgebungsliste funktionieren weiter mit den Daten auf diesem iPhone.")
            )
        }
        switch map.state {
        case .loading(previous: nil):
            MapStatusBanner(symbol: nil, text: Text("Kameras werden geladen …"))
        case .empty:
            MapStatusBanner(symbol: "video.slash", text: Text("Keine bekannten Kameras in diesem Ausschnitt.")) {
                if !map.filter.isDefault {
                    Button("Filter zurücksetzen") { map.resetFilter() }
                        .font(.footnote.weight(.semibold))
                }
            }
        case .failed(let message, _):
            MapStatusBanner(symbol: "exclamationmark.triangle", text: Text(message)) {
                Button("Erneut versuchen") { map.reload() }
                    .font(.footnote.weight(.semibold))
            }
        default:
            EmptyView()
        }
    }

    // MARK: Sheets

    private enum MapSheet: Hashable, Identifiable {
        case quickInfo
        case search
        case filter
        case attribution
        case locationPrimer
        case reportMissing
        case sessionStart
        case sessionDetails

        var id: Self { self }
    }

    /// Ein Sheet nach dem anderen; eine offene Kurzinfo wird dabei geschlossen.
    private func present(_ sheet: MapSheet) {
        map.clearSelection()
        requestedSheet = sheet
    }

    private var activeSheet: Binding<MapSheet?> {
        Binding(
            get: {
                if map.locationPrompt == .primer { return .locationPrimer }
                if let requestedSheet { return requestedSheet }
                return map.selection == nil ? nil : .quickInfo
            },
            set: { newValue in
                guard newValue == nil else { return }
                if map.locationPrompt == .primer {
                    map.dismissLocationPrompt()
                } else if requestedSheet != nil {
                    requestedSheet = nil
                } else {
                    map.clearSelection()
                }
            }
        )
    }

    @ViewBuilder private func sheetContent(_ sheet: MapSheet) -> some View {
        switch sheet {
        case .quickInfo:
            if let selection = map.selection {
                CameraQuickInfoSheet(selection: selection, session: session) { id in
                    map.clearSelection()
                    session.router.mapPath.append(.camera(id))
                }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        case .search:
            PlaceSearchSheet(searcher: session.placeSearch, title: "Ort suchen") { place in
                map.focus(on: place.coordinate, radiusMeters: 800)
            }
        case .filter:
            MapFilterSheet(model: map)
                .presentationDetents([.medium, .large])
        case .attribution:
            AttributionSheet(packInfo: session.app.packInfo)
        case .reportMissing:
            CameraReportSheet(model: session.reportModel(.missing))
        case .sessionStart:
            WarningSessionStartSheet(controller: session.dependencies.warnings)
        case .sessionDetails:
            WarningSessionDetailSheet(controller: session.dependencies.warnings, liveActivity: session.dependencies.liveActivity)
        case .locationPrimer:
            LocationPrimerView {
                Task { await map.confirmLocationPrimer() }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: Bindungen

    private func promptBinding(_ prompt: MapModel.LocationPrompt) -> Binding<Bool> {
        Binding(
            get: { map.locationPrompt == prompt },
            set: { isPresented in if !isPresented, map.locationPrompt == prompt { map.dismissLocationPrompt() } }
        )
    }
}

/// Runder Glas-Knopf mit Mindestgröße 44 pt.
struct MapControlButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: LBMetrics.minimumTapTarget, height: LBMetrics.minimumTapTarget)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }
}

/// Warn-Chip für veralteten Datenstand; tippt man darauf, startet die Aktualisierung direkt im Chip.
struct DataStatusChip: View {
    let info: PackInfo
    let isStale: Bool
    let isUpdating: Bool
    let canRefresh: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fullLabel: LocalizedStringKey {
        if isUpdating {
            "Aktualisierung läuft …"
        } else if isStale {
            "Daten veraltet · \(PackDateText.short(info.sourceSnapshotAt))"
        } else {
            "Stand \(PackDateText.short(info.sourceSnapshotAt))"
        }
    }

    private var hintLabel: LocalizedStringKey {
        if isUpdating {
            "Kameradaten werden aktualisiert."
        } else if canRefresh {
            "Prüft auf neuere Kameradaten."
        } else {
            "Zeigt Datenstand und Speicher."
        }
    }

    @ViewBuilder private var leadingGlyph: some View {
        if isUpdating {
            ProgressView()
                .controlSize(.small)
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        } else {
            Image(systemName: isStale ? "exclamationmark.triangle.fill" : "clock")
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    leadingGlyph
                        .font(.body.weight(.semibold))
                        .frame(width: LBMetrics.minimumTapTarget, height: LBMetrics.minimumTapTarget)
                } else {
                    HStack(spacing: 6) {
                        leadingGlyph
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                        Text(fullLabel)
                            .contentTransition(.interpolate)
                    }
                    .font(.caption.weight(isStale && !isUpdating ? .semibold : .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: LBMetrics.minimumTapTarget)
                }
            }
            .foregroundStyle(isStale && !isUpdating ? LBColor.warning : .primary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isUpdating)
        .frame(minHeight: LBMetrics.minimumTapTarget)
        .contentShape(.rect)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: LBMetrics.chipCornerRadius))
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: isUpdating)
        .accessibilityLabel(Text(fullLabel))
        .accessibilityHint(Text(hintLabel))
        .accessibilityIdentifier("map.dataStatus")
    }
}

/// Nicht blockierender Hinweis über der unteren Leiste.
struct MapStatusBanner<Actions: View>: View {
    let symbol: String?
    let text: Text
    @ViewBuilder var actions: Actions

    init(symbol: String?, text: Text, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.symbol = symbol
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
            }
            VStack(alignment: .leading, spacing: 4) {
                text
                    .font(.footnote)
                actions
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("map.status")
    }
}

#Preview("Karte") {
    MapScreen(session: AppSession(dependencies: AppDependencies(mode: .fixtures)))
}
