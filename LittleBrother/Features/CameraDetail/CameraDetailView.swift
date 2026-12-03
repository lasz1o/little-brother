import LBAppCore
import LBDomain
import MapKit
import SwiftUI

/// Kameradetail per ID. Unbekannte IDs (entfernt oder ungültiger Link) zeigen einen Fehler mit Rückweg.
struct CameraDetailView: View {
    @State private var model: CameraDetailModel
    let session: AppSession
    @State private var reportedCamera: Camera?
    @Environment(\.dismiss) private var dismiss

    init(model: CameraDetailModel, session: AppSession) {
        _model = State(initialValue: model)
        self.session = session
    }

    var body: some View {
        content
            .navigationTitle(model.camera.map(CameraPresentation.title(for:)) ?? String(localized: "Kamera"))
            .navigationBarTitleDisplayMode(.inline)
            .task { await model.load() }
            .onChange(of: session.app.packGeneration) {
                Task { await model.load() }
            }
            .sheet(item: $reportedCamera) { camera in
                CameraReportSheet(model: session.reportModel(.problem(camera)))
            }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notFound:
            ContentUnavailableView {
                Label("Kamera nicht gefunden", systemImage: "questionmark.video")
            } description: {
                Text("Diese Kamera ist im aktuellen Datenstand nicht enthalten. Möglicherweise wurde sie in OpenStreetMap entfernt oder der Link ist veraltet.")
                    .foregroundStyle(LBColor.secondaryText)
            } actions: {
                Button("Zurück") { dismiss() }
                    .buttonStyle(.glass)
            }
            .accessibilityIdentifier("detail.notFound")
        case .failed(let message):
            ContentUnavailableView {
                Label("Fehler", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .foregroundStyle(LBColor.secondaryText)
            } actions: {
                Button("Erneut versuchen") { Task { await model.load() } }
                    .buttonStyle(.glass)
            }
        case .loaded(let camera):
            CameraDetailContent(camera: camera, distanceMeters: model.distanceMeters) {
                reportedCamera = camera
            }
        }
    }
}

struct CameraDetailContent: View {
    let camera: Camera
    let distanceMeters: Double?
    /// „Problem mit dieser Kamera melden“; `nil` blendet die Aktion aus (Previews).
    var onReportProblem: (() -> Void)?

    var body: some View {
        let exclusion = WarningPolicy.disclosedExclusion(for: camera)
        List {
            Section {
                CameraLocationMap(camera: camera)
                    .frame(height: 220)
                    .listRowInsets(EdgeInsets())
            } footer: {
                Text("Kameradaten © OpenStreetMap-Mitwirkende · ODbL · Karte: Apple")
                    .foregroundStyle(LBColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                AttributeRow(title: "Bauform", value: camera.type.attributeValue, symbol: camera.type.symbolName)
                AttributeRow(title: "Montage", value: camera.mount.displayName, symbol: camera.mount.symbolName)
                AttributeRow(title: "Überwacht", value: camera.zone.displayName, symbol: camera.zone.symbolName)
                AttributeRow(title: "Bereich", value: camera.area.displayName, symbol: camera.area.symbolName)
                AttributeRow(
                    title: "Blickrichtung",
                    value: CameraPresentation.directionText(camera.directionDegrees),
                    symbol: "location.north.line"
                )
                AttributeRow(title: "Kennzeichenerfassung", value: camera.alpr.displayName, symbol: camera.alpr.symbolName)
                if let distanceMeters {
                    AttributeRow(title: "Entfernung", value: DistanceText.short(distanceMeters), symbol: "ruler")
                }
                AttributeRow(
                    title: "Löst Hinweise aus",
                    value: exclusion.map { String(localized: "nein (\($0.reason))") } ?? String(localized: "ja"),
                    symbol: exclusion == nil ? "bell" : "bell.slash"
                )
                .accessibilityIdentifier("detail.hintStatus")
            } header: {
                Text("Angaben")
            } footer: {
                if let exclusion {
                    Text(exclusion.explanation)
                        .foregroundStyle(LBColor.secondaryText)
                }
            }

            Section("Quelle") {
                Label {
                    Text(CameraPresentation.sourceLine(for: camera.source))
                } icon: {
                    AttributeIcon(systemName: camera.source.kind.symbolName)
                }
                if let url = camera.source.publicURL {
                    Link(destination: url) {
                        Label {
                            Text("Objekt bei OpenStreetMap ansehen")
                        } icon: {
                            AttributeIcon(systemName: "arrow.up.right.square")
                        }
                    }
                    .accessibilityHint(Text("Öffnet openstreetmap.org im Browser."))
                    if let onReportProblem {
                        Button {
                            onReportProblem()
                        } label: {
                            Label {
                                Text("Problem mit dieser Kamera melden")
                            } icon: {
                                AttributeIcon(systemName: "exclamationmark.bubble")
                            }
                        }
                        .accessibilityHint(Text("Zum Beispiel, wenn sie nicht mehr existiert oder Angaben falsch sind."))
                        .accessibilityIdentifier("detail.reportProblem")
                    }
                }
            }

            Section("Grenzen") {
                Text("Diese Angaben stammen aus OpenStreetMap und wurden nicht vor Ort bestätigt. Sie sind kein Nachweis, dass die Kamera in Betrieb ist oder aufzeichnet. Erfassungsbereich und Reichweite sind nicht bekannt.")
                    .font(.footnote)
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .accessibilityIdentifier("detail.content")
    }
}

private struct AttributeRow: View {
    let title: LocalizedStringKey
    let value: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    AttributeIcon(systemName: symbol)
                    Text(title)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(value)
                    .foregroundStyle(LBColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent {
                Text(value)
            } label: {
                Label {
                    Text(title)
                } icon: {
                    AttributeIcon(systemName: symbol)
                }
            }
        }
    }
}

/// Kleiner Kartenausschnitt (Apple) mit Kameraposition; Blickrichtung nur, wenn bekannt.
struct CameraLocationMap: View {
    let camera: Camera

    var body: some View {
        let coordinate = CLLocationCoordinate2D(latitude: camera.coordinate.latitude, longitude: camera.coordinate.longitude)
        Map(
            initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 250, longitudinalMeters: 250)),
            interactionModes: [.pan, .zoom]
        ) {
            Annotation(CameraPresentation.title(for: camera), coordinate: coordinate, anchor: .center) {
                CameraPin(camera: camera)
            }
            .annotationTitles(.hidden)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Kartenausschnitt mit der Kameraposition"))
    }
}

private struct CameraPin: View {
    let camera: Camera

    var body: some View {
        ZStack {
            if let direction = camera.directionDegrees {
                Image(systemName: "arrowtriangle.up.fill")
                    .font(.footnote)
                    .foregroundStyle(camera.alpr == .yes ? LBColor.alpr : LBColor.camera)
                    .offset(y: -28)
                    .rotationEffect(.degrees(direction))
            }
            CameraBadge(camera: camera)
                .overlay(Circle().stroke(.white, lineWidth: 2))
        }
        .frame(width: 76, height: 76)
    }
}

#Preview("Detail") {
    NavigationStack {
        CameraDetailContent(camera: InMemoryCameraStore.preview.cameras[2], distanceMeters: 118)
            .navigationTitle("Schwenkkamera")
    }
}

#Preview("Detail, im Datenstand ausgeschlossen") {
    NavigationStack {
        CameraDetailContent(camera: InMemoryCameraStore.preview.cameras[5], distanceMeters: 64)
            .navigationTitle("Kamera")
    }
}
