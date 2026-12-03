import LBAppCore
import LBDomain
import SwiftUI

/// Barrierefreie Alternative zur Karte: Kameras nach Entfernung, ohne Basiskarte und offline nutzbar.
struct NearbyScreen: View {
    let session: AppSession
    @State private var isReportingMissing = false

    var body: some View {
        NearbyList(model: session.nearby, placeSearch: session.placeSearch) { isReportingMissing = true }
            .navigationTitle("Umgebung")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isReportingMissing = true
                    } label: {
                        Label("Kamera fehlt?", systemImage: "video.badge.plus")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityHint(Text("Meldet eine nicht verzeichnete Kamera an deinem Standort bei OpenStreetMap."))
                    .accessibilityIdentifier("nearby.report")
                }
            }
            .sheet(isPresented: $isReportingMissing) {
                CameraReportSheet(model: session.reportModel(.missing))
            }
            .onChange(of: session.app.packGeneration) {
                Task { await session.nearby.refresh() }
            }
    }
}

struct NearbyList: View {
    @Bindable var model: NearbyModel
    let placeSearch: any PlaceSearching
    /// „Kamera fehlt?“; `nil` blendet das Angebot aus (Previews).
    var onReportMissing: (() -> Void)?
    @State private var isSearchPresented = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        List {
            Section {
                Picker("Bezugspunkt", selection: $model.referenceKind) {
                    Text("Standort").tag(NearbyModel.ReferenceKind.currentLocation)
                    Text("Kartenmitte").tag(NearbyModel.ReferenceKind.mapCenter)
                    Text("Ort").tag(NearbyModel.ReferenceKind.manualPlace)
                }
                .adaptivePickerStyle()
                .accessibilityIdentifier("nearby.reference")

                referenceDescription

                radiusSlider

                if model.isFilterActive {
                    Label("Filter der Karte ist aktiv", systemImage: "line.3.horizontal.decrease.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(LBColor.secondaryText)
                }
            }

            content
        }
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
        .sheet(isPresented: $isSearchPresented) {
            PlaceSearchSheet(searcher: placeSearch, title: "Bezugsort wählen") { place in
                model.setManualPlace(place)
            }
        }
    }

    private var radiusSlider: some View {
        let stops = NearbyModel.Radius.allCases
        let indexBinding = Binding<Double>(
            get: { Double(stops.firstIndex(of: model.radius) ?? 0) },
            set: { newValue in
                let index = min(max(Int(newValue.rounded()), 0), stops.count - 1)
                model.radius = stops[index]
            }
        )
        let headerLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 6) {
            headerLayout {
                Text("Umkreis")
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Text(RadiusText.label(for: model.radius))
                    .monospacedDigit()
                    .foregroundStyle(LBColor.secondaryText)
                    .accessibilityIdentifier("nearby.radiusValue")
            }
            Slider(value: indexBinding, in: 0...Double(stops.count - 1), step: 1) {
                Text("Umkreis")
            }
            .accessibilityLabel(Text("Umkreis"))
            .accessibilityValue(Text(RadiusText.label(for: model.radius)))
            .accessibilityIdentifier("nearby.radius")
            HStack {
                Text(RadiusText.label(for: stops[0]))
                Spacer()
                Text(RadiusText.label(for: stops[stops.count - 1]))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(LBColor.secondaryText)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var referenceDescription: some View {
        switch model.referenceKind {
        case .currentLocation:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "location")
                    .accessibilityHidden(true)
                Text("Aktueller Standort (wird nicht gespeichert)")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
            .foregroundStyle(LBColor.secondaryText)
            .accessibilityElement(children: .combine)
        case .mapCenter:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "map")
                    .accessibilityHidden(true)
                Text("Mitte des Kartenausschnitts")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
            .foregroundStyle(LBColor.secondaryText)
            .accessibilityElement(children: .combine)
        case .manualPlace:
            // Bei großer Schrift untereinander, damit der Ortsname nicht mitten im Wort umbricht.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout())
            layout {
                Label(model.manualPlace?.name ?? String(localized: "Kein Ort gewählt"), systemImage: "mappin")
                    .font(.subheadline)
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Button(model.manualPlace == nil ? "Ort suchen" : "Ändern") { isSearchPresented = true }
                    .buttonStyle(.borderless)
                    .minimumTapTarget()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let issue = model.referenceIssue {
            ReferenceIssueView(issue: issue, model: model) { isSearchPresented = true }
        } else {
            switch model.state {
            case .idle, .loading(previous: nil):
                // Nur beim allerersten Laden und erst nach kurzer Verzögerung, damit nichts aufblitzt.
                DelayedProgressView()
                    .listRowBackground(Color.clear)
            case .empty:
                ContentUnavailableView {
                    Label("Keine bekannten Kameras", systemImage: "video.slash")
                } description: {
                    Text("Im Umkreis von \(RadiusText.label(for: model.radius)) ist keine Kamera bekannt. Das heißt nicht, dass es dort keine gibt.")
                        .foregroundStyle(LBColor.secondaryText)
                } actions: {
                    if let larger = NearbyModel.Radius.allCases.first(where: { $0.rawValue > model.radius.rawValue }) {
                        Button("Umkreis auf \(RadiusText.label(for: larger)) erweitern") { model.radius = larger }
                            .buttonStyle(.glass)
                    }
                    if let onReportMissing {
                        Button("Kamera fehlt? Melden") { onReportMissing() }
                            .buttonStyle(.glass)
                    }
                }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("nearby.empty")
            case .failed(let message, nil):
                failure(message)
            case .failed(let message, .some(let result)):
                failure(message)
                results(result)
            case .loading(previous: .some(let result)), .loaded(let result):
                results(result)
            }
        }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Fehler", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
                .foregroundStyle(LBColor.secondaryText)
        } actions: {
            Button("Erneut versuchen") { Task { await model.refresh() } }
                .buttonStyle(.glass)
        }
        .listRowBackground(Color.clear)
    }

    private func results(_ result: NearbyModel.Result) -> some View {
        Section {
            if let accuracy = result.approximateAccuracyMeters {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "location.slash")
                        .foregroundStyle(LBColor.warning)
                        .accessibilityHidden(true)
                    Text("Standort ungenau (± \(DistanceText.rounded(accuracy))): Entfernungen und Reihenfolge können abweichen.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("nearby.approximate")
            }
            ForEach(result.items) { item in
                NavigationLink(value: AppRoute.camera(item.camera.id)) {
                    NearbyRow(item: item)
                }
                .accessibilityIdentifier("nearby.row")
            }
        } header: {
            if result.items.count == 1 {
                Text("1 Kamera im Umkreis von \(RadiusText.label(for: model.radius))")
            } else {
                Text("\(result.items.count) Kameras im Umkreis von \(RadiusText.label(for: model.radius))")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if result.isTruncated {
                    Text("Es werden die nächsten \(NearbyModel.limit) Kameras angezeigt.")
                }
                Text("Kameradaten © OpenStreetMap-Mitwirkende · ODbL. Entfernungen sind gerundet.")
            }
            .foregroundStyle(LBColor.secondaryText)
        }
    }
}

struct NearbyRow: View {
    let item: CameraDistance
    /// `false` in Listen ohne Navigation (z. B. „Ist es diese?“ beim Melden).
    var opensDetail = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Bei großer Schrift steht die Entfernung unter dem Titel, damit dieser nicht zerbricht.
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            CameraBadge(camera: item.camera)
            VStack(alignment: .leading, spacing: 2) {
                Text(CameraPresentation.title(for: item.camera))
                    .font(.body)
                Text("\(item.camera.zone.displayName) · \(item.camera.source.kind.displayName)")
                    .font(.subheadline)
                    .foregroundStyle(LBColor.secondaryText)
                if isLarge { distance }
            }
            if !isLarge {
                Spacer(minLength: 8)
                distance
            }
        }
        .frame(minHeight: LBMetrics.minimumTapTarget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(CameraPresentation.accessibilityLabel(for: item.camera, distanceMeters: item.distanceMeters)))
        .accessibilityHint(opensDetail ? Text("Zeigt Details.") : Text(verbatim: ""))
    }

    private var distance: some View {
        Text(DistanceText.short(item.distanceMeters))
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(LBColor.secondaryText)
    }
}

/// Aufforderung, wenn kein Bezugspunkt verfügbar ist.
private struct ReferenceIssueView: View {
    let issue: NearbyModel.ReferenceIssue
    let model: NearbyModel
    let onSearch: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
                .foregroundStyle(LBColor.secondaryText)
        } actions: {
            VStack(spacing: 10) {
                switch issue {
                case .locationNotDetermined:
                    Button { Task { await model.requestLocationAccess() } } label: {
                        Text("Standort verwenden").foregroundStyle(LBColor.onAccent)
                    }
                    .buttonStyle(.glassProminent)
                case .locationDenied:
                    if let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link("Einstellungen öffnen", destination: settings)
                            .buttonStyle(.glass)
                    }
                case .locationUnavailable:
                    Button("Erneut versuchen") { Task { await model.refresh() } }
                        .buttonStyle(.glass)
                case .mapCenterUnavailable, .noManualPlace:
                    EmptyView()
                }
                Button("Ort suchen") { onSearch() }
                    .buttonStyle(.glass)
            }
            .controlSize(.large)
        }
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("nearby.referenceIssue")
    }

    private var title: LocalizedStringKey {
        switch issue {
        case .locationNotDetermined: "Standort für die Umgebung"
        case .locationDenied: "Standortzugriff ausgeschaltet"
        case .locationUnavailable: "Standort nicht verfügbar"
        case .mapCenterUnavailable: "Kartenmitte nicht verfügbar"
        case .noManualPlace: "Kein Ort gewählt"
        }
    }

    private var message: LocalizedStringKey {
        switch issue {
        case .locationNotDetermined:
            "Mit deinem Standort zeigt die Liste Kameras in deiner Nähe. LittleBrother nutzt ihn nur auf diesem iPhone und speichert ihn nicht. Alternativ kannst du einen Ort suchen."
        case .locationDenied:
            "Erlaube den Standortzugriff in den Einstellungen oder suche einen Ort als Bezugspunkt."
        case .locationUnavailable:
            "Dein Standort konnte gerade nicht bestimmt werden. Versuche es erneut oder suche einen Ort."
        case .mapCenterUnavailable:
            "Öffne zuerst die Karte, damit ein Kartenausschnitt bekannt ist, oder suche einen Ort."
        case .noManualPlace:
            "Suche einen Ort. Er wird nur auf diesem iPhone gespeichert und funktioniert danach auch offline."
        }
    }

    private var symbol: String {
        switch issue {
        case .locationNotDetermined, .locationUnavailable: "location"
        case .locationDenied: "location.slash"
        case .mapCenterUnavailable: "map"
        case .noManualPlace: "mappin"
        }
    }
}

#Preview("Inhalt") {
    NavigationStack {
        NearbyList(model: .preview(location: FixedLocationProvider(fix: .previewBerlin)), placeSearch: StaticPlaceSearch.preview)
            .navigationTitle("Umgebung")
    }
}

#Preview("Leer") {
    let model = NearbyModel.preview(location: FixedLocationProvider(fix: nil))
    model.setManualPlace(ManualPlace(name: "Hamburg", coordinate: Coordinate(latitude: 53.55, longitude: 10.0)))
    return NavigationStack {
        NearbyList(model: model, placeSearch: StaticPlaceSearch.preview)
            .navigationTitle("Umgebung")
    }
}

#Preview("Fehler") {
    NavigationStack {
        NearbyList(
            model: .preview(cameras: UnavailablePreviewStore(), location: FixedLocationProvider(fix: .previewBerlin)),
            placeSearch: StaticPlaceSearch.preview
        )
        .navigationTitle("Umgebung")
    }
}

#Preview("Kein Bezugspunkt") {
    NavigationStack {
        NearbyList(
            model: .preview(location: FixedLocationProvider(access: LocationAccess(authorization: .denied, isFullAccuracy: true), fix: nil)),
            placeSearch: StaticPlaceSearch.preview
        )
        .navigationTitle("Umgebung")
    }
}

/// Spinner, der erst nach einer kurzen Verzögerung erscheint; kurze Ladevorgänge bleiben unsichtbar.
private struct DelayedProgressView: View {
    @State private var isVisible = false

    var body: some View {
        HStack {
            Spacer()
            ProgressView()
                .opacity(isVisible ? 1 : 0)
                .accessibilityLabel(Text("Kameras werden gesucht"))
            Spacer()
        }
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            isVisible = true
        }
    }
}
