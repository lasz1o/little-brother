import LBAppCore
import LBData
import LBDomain
import MapKit
import SwiftUI

/// Meldung als anonyme OSM-Note: „Kamera fehlt?“ am GPS-Standort oder
/// „Problem mit dieser Kamera“. Gesendet wird nur nach Vorschau und ausdrücklicher Bestätigung.
struct CameraReportSheet: View {
    @State private var model: CameraReportModel
    @Environment(\.dismiss) private var dismiss

    init(model: CameraReportModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if isFinished {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Fertig") { dismiss() }
                                .accessibilityIdentifier("report.done")
                        }
                    } else {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Abbrechen") { dismiss() }
                                .disabled(model.isSending)
                        }
                    }
                }
        }
        // Eingaben nicht versehentlich durch Wischen verwerfen; „Abbrechen“ bleibt.
        .interactiveDismissDisabled(!isFinished)
        .task { model.start() }
        .onDisappear { model.stop() }
    }

    private var title: LocalizedStringKey {
        switch model.mode {
        case .missing: "Kamera fehlt?"
        case .problem: "Problem melden"
        }
    }

    private var isFinished: Bool {
        switch model.step {
        case .sent, .alreadyKnown: true
        default: false
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .position:
            ReportPositionView(model: model)
        case .duplicateCheck(let candidates):
            ReportDuplicateView(model: model, candidates: candidates)
        case .alreadyKnown:
            ContentUnavailableView {
                Label("Diese Kamera ist schon bekannt", systemImage: "checkmark.circle")
            } description: {
                Text("Danke fürs Prüfen. Eine zweite Meldung ist nicht nötig. Stimmen ihre Angaben nicht, kannst du in den Kameradetails ein Problem melden.")
                    .foregroundStyle(LBColor.secondaryText)
            }
            .accessibilityIdentifier("report.alreadyKnown")
        case .form:
            switch model.mode {
            case .missing: MissingCameraForm(model: model)
            case .problem(let camera): CameraProblemForm(model: model, camera: camera)
            }
        case .preview:
            ReportPreviewView(model: model)
        case .sent(let receipt):
            ReportSentView(receipt: receipt) { dismiss() }
        }
    }
}

// MARK: - Position

private struct ReportPositionView: View {
    let model: CameraReportModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "location.viewfinder")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Position bestimmen")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Die Meldung nutzt ausschließlich deinen aktuellen GPS-Standort, nie das Kartenbild. Stell dich möglichst direkt unter oder vor die Kamera.")
                state
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var state: some View {
        switch model.position {
        case .needsPermission:
            Text("LittleBrother nutzt deinen Standort dafür nur auf diesem iPhone. Er wird erst gesendet, wenn du die Meldung im letzten Schritt bestätigst.")
                .foregroundStyle(LBColor.secondaryText)
            Button {
                Task { await model.requestLocationAccess() }
            } label: {
                Text("Standort verwenden").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        case .denied:
            issue(
                symbol: "location.slash",
                title: "Standortzugriff ist ausgeschaltet",
                text: "Ohne Standort ist keine Meldung möglich. Du kannst den Zugriff in den Einstellungen erlauben."
            )
            settingsButton
        case .approximateOnly:
            issue(
                symbol: "location.circle",
                title: "Nur ungefährer Standort erlaubt",
                text: "Für eine Meldung braucht LittleBrother deinen genauen Standort. Schalte in den Einstellungen „Genauer Standort“ ein."
            )
            settingsButton
        case .idle, .acquired:
            ProgressView()
                .frame(maxWidth: .infinity)
        case .waiting(let accuracy, let isTakingLong):
            HStack(spacing: 12) {
                ProgressView()
                Text("Standort wird bestimmt …")
            }
            .accessibilityElement(children: .combine)
            if let accuracy {
                Text("Aktuelle Genauigkeit: ca. \(ReportText.meters(accuracy)). Benötigt werden \(ReportText.meters(CameraReportPolicy.maxAccuracyMeters)) oder besser.")
                    .font(.subheadline)
                    .foregroundStyle(LBColor.secondaryText)
            }
            if isTakingLong {
                Label {
                    Text("Das dauert länger als üblich. Geh möglichst ins Freie, weg von hohen Gebäuden. In Innenräumen ist GPS oft zu ungenau.")
                } icon: {
                    Image(systemName: "sun.max")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(LBColor.warning)
                .accessibilityIdentifier("report.takingLong")
            }
        }
    }

    private func issue(symbol: String, title: LocalizedStringKey, text: LocalizedStringKey) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(LBColor.secondaryText)
            }
        } icon: {
            Image(systemName: symbol)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private var settingsButton: some View {
        Button {
            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
        } label: {
            Text("Einstellungen öffnen").frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }
}

// MARK: - Duplikate

private struct ReportDuplicateView: View {
    let model: CameraReportModel
    let candidates: [CameraDistance]

    var body: some View {
        let isSingle = candidates.count == 1
        List {
            Section {
                Text(isSingle ? "Ist es diese Kamera?" : "Ist es eine dieser Kameras?")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Ganz in deiner Nähe ist bereits eine Kamera bekannt. Bitte prüfe, ob du sie meinst, damit keine doppelte Meldung entsteht.")
            }

            Section {
                ForEach(candidates) { item in
                    NearbyRow(item: item, opensDetail: false)
                }
            } header: {
                Text("Bekannte Kameras in der Nähe")
            } footer: {
                Text("Kameradaten © OpenStreetMap-Mitwirkende · ODbL. Entfernungen sind gerundet.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        // Die Entscheidung bleibt sichtbar, auch wenn die Liste länger ist als der Bildschirm.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                VStack(spacing: 10) {
                    Button {
                        model.confirmDuplicate()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .accessibilityHidden(true)
                            Text(isSingle ? "Ja, diese Kamera ist es" : "Ja, eine dieser Kameras ist es")
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .adaptiveButtonBorderShape()
                    .accessibilityIdentifier("report.duplicate.yes")
                    Button {
                        model.rejectDuplicate()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus.circle")
                                .accessibilityHidden(true)
                            Text("Nein, es ist eine andere Kamera")
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(LBColor.onAccent)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .adaptiveButtonBorderShape()
                    .accessibilityIdentifier("report.duplicate.no")
                }
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(.bar)
        }
    }
}

// MARK: - Formulare

private struct MissingCameraForm: View {
    @Bindable var model: CameraReportModel
    @FocusState private var isDescriptionFocused: Bool

    var body: some View {
        Form {
            if let fix = model.acquiredFix {
                Section {
                    ReportPositionMap(coordinate: fix.coordinate, accuracyMeters: fix.horizontalAccuracy)
                        .frame(height: 160)
                        .listRowInsets(EdgeInsets())
                    HStack(alignment: .top, spacing: 8) {
                        AttributeIcon(systemName: "location.fill")
                        Text("Per GPS, Genauigkeit ca. \(ReportText.meters(fix.horizontalAccuracy))")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    Button("Position neu bestimmen") { model.relocate() }
                } header: {
                    Text("Position")
                } footer: {
                    Text("Die Position stammt ausschließlich aus GPS, nicht aus dem Kartenbild. Karte: Apple")
                        .foregroundStyle(LBColor.secondaryText)
                }
            }

            Section {
                Picker("Überwachter Bereich", selection: $model.monitoredArea) {
                    ForEach(CameraReportModel.areaOptions, id: \.self) { area in
                        Text(ReportText.option(area)).tag(area)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Was überwacht die Kamera?")
            } footer: {
                Text("Nur Kameras, die öffentlichen Raum überwachen, erscheinen später in LittleBrother.")
                    .foregroundStyle(LBColor.secondaryText)
            }

            Section {
                Picker("Bauform", selection: $model.cameraType) {
                    ForEach(CameraReportModel.cameraTypeOptions, id: \.self) { type in
                        Text(ReportText.option(type)).tag(type)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Bauform")
            }

            Section {
                Picker("Montage", selection: $model.mount) {
                    ForEach(CameraReportModel.mountOptions, id: \.self) { mount in
                        Text(ReportText.option(mount)).tag(mount)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Montage")
            }

            DirectionSection(model: model)
            DescriptionSection(model: model, isRequired: false, isFocused: $isDescriptionFocused)

            Section {
                ReportHint(symbol: "building.2", text: "Melde nur Kameras, die öffentlichen Raum zeigen, zum Beispiel Straßen, Plätze oder Bahnhöfe.")
                ReportHint(symbol: "house", text: "Keine Kameras an Privathäusern.")
                ReportHint(symbol: "person.crop.circle.badge.xmark", text: "Keine Namen, Kennzeichen oder anderen personenbezogenen Angaben in der Beschreibung.")
            } header: {
                Text("Bitte beachten")
            }

            PreviewButtonSection(model: model)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Fertig") { isDescriptionFocused = false }
                    .accessibilityIdentifier("report.keyboard.done")
            }
        }
    }
}

private struct CameraProblemForm: View {
    @Bindable var model: CameraReportModel
    let camera: Camera
    @FocusState private var isDescriptionFocused: Bool

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    CameraBadge(camera: camera)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CameraPresentation.title(for: camera))
                        Text("OpenStreetMap: \(camera.source.reference)")
                            .font(.subheadline)
                            .foregroundStyle(LBColor.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Kamera")
            }

            Section {
                Picker("Was stimmt nicht?", selection: $model.problemKind) {
                    ForEach(CameraProblemReport.Kind.allCases, id: \.self) { kind in
                        Text(ReportText.option(kind)).tag(kind)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Was stimmt nicht?")
            }

            DescriptionSection(model: model, isRequired: model.problemKind == .wrongDetails, isFocused: $isDescriptionFocused)

            Section {
                ReportHint(symbol: "eye", text: "Melde nur, was du vor Ort selbst gesehen hast.")
                ReportHint(symbol: "person.crop.circle.badge.xmark", text: "Keine Namen, Kennzeichen oder anderen personenbezogenen Angaben in der Beschreibung.")
            } header: {
                Text("Bitte beachten")
            }

            PreviewButtonSection(model: model)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Fertig") { isDescriptionFocused = false }
                    .accessibilityIdentifier("report.keyboard.done")
            }
        }
    }
}

/// Blickrichtung per Kompass; optional und nur auf ausdrücklichen Wunsch übernommen.
private struct DirectionSection: View {
    let model: CameraReportModel

    var body: some View {
        Section {
            if let direction = model.directionDegrees {
                LabeledContent {
                    Text(CameraPresentation.directionText(Double(direction)))
                } label: {
                    Label {
                        Text("Blickrichtung")
                    } icon: {
                        AttributeIcon(systemName: "location.north.line")
                    }
                }
                Button("Blickrichtung entfernen", role: .destructive) { model.clearDirection() }
                    .foregroundStyle(LBColor.failure)
            } else if model.isCompassActive {
                LabeledContent {
                    Text(model.liveHeading.map { CameraPresentation.directionText($0.degrees) } ?? String(localized: "wird gemessen …"))
                        .monospacedDigit()
                } label: {
                    Label {
                        Text("Kompass")
                    } icon: {
                        AttributeIcon(systemName: "location.north.line")
                    }
                }
                .accessibilityIdentifier("report.compass.value")
                Button("Diese Richtung übernehmen") { model.captureDirection() }
                    .disabled(model.liveHeading == nil)
                    .accessibilityIdentifier("report.compass.capture")
                Button("Abbrechen") { model.stopCompass() }
            } else if model.isCompassAvailable {
                Button {
                    model.startCompass()
                } label: {
                    Label("Mit dem Kompass bestimmen", systemImage: "location.north.line")
                }
                .accessibilityIdentifier("report.compass.start")
            } else {
                Text("Auf diesem Gerät ist kein Kompass verfügbar.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        } header: {
            Text("Blickrichtung (optional)")
        } footer: {
            Text("Stell dich unter die Kamera und richte die Oberkante des iPhones in die Richtung, in die sie blickt.")
                .foregroundStyle(LBColor.secondaryText)
        }
    }
}

private struct DescriptionSection: View {
    @Bindable var model: CameraReportModel
    let isRequired: Bool
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        let length = model.descriptionLength
        let isTooLong = length > CameraReportPolicy.maxDescriptionLength
        Section {
            TextField("Beschreibung", text: $model.descriptionText, axis: .vertical)
                .lineLimit(3...8)
                .focused(isFocused)
                .accessibilityIdentifier("report.description")
            Text("\(length) von \(CameraReportPolicy.maxDescriptionLength) Zeichen")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(isTooLong ? LBColor.failure : LBColor.secondaryText)
        } header: {
            Text(isRequired ? "Beschreibung (Pflicht)" : "Beschreibung (optional)")
        } footer: {
            if isTooLong {
                Text("Die Beschreibung ist zu lang. Bitte kürze sie.")
                    .foregroundStyle(LBColor.failure)
            } else if isRequired {
                Text("Was ist falsch? Zum Beispiel Bauform, Montage oder Blickrichtung.")
                    .foregroundStyle(LBColor.secondaryText)
            } else {
                Text("Zum Beispiel, wo genau die Kamera hängt und wohin sie zeigt.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
    }
}

private struct PreviewButtonSection: View {
    let model: CameraReportModel

    var body: some View {
        Section {
            Button {
                model.showPreview()
            } label: {
                Text("Weiter zur Vorschau").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!model.canShowPreview)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .accessibilityIdentifier("report.toPreview")
        }
    }
}

private struct ReportHint: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            AttributeIcon(systemName: symbol)
        }
    }
}

// MARK: - Vorschau und Einwilligung

private struct ReportPreviewView: View {
    @Bindable var model: CameraReportModel

    var body: some View {
        List {
            if let draft = model.noteDraft {
                Section {
                    NoteTextView(text: draft.text)
                        .accessibilityIdentifier("report.preview.text")
                } header: {
                    Text("Text der Meldung")
                } footer: {
                    Text("Der Text ist bewusst auf Deutsch, damit die Freiwilligen in Deutschland ihn direkt lesen können.")
                        .foregroundStyle(LBColor.secondaryText)
                }

                Section {
                    ReportPositionMap(coordinate: draft.coordinate, accuracyMeters: model.acquiredFix?.horizontalAccuracy)
                        .frame(height: 160)
                        .listRowInsets(EdgeInsets())
                    Text(ReportText.coordinates(draft.coordinate))
                        .font(.subheadline.monospacedDigit())
                    Text(positionSource)
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                } header: {
                    Text("Position der Meldung")
                }
            }

            Section {
                ReportHint(symbol: "globe", text: "Die Meldung wird öffentlich und anonym als Hinweis (Note) bei OpenStreetMap veröffentlicht, mit genau diesem Text und dieser Position. Jeder kann sie lesen.")
                ReportHint(symbol: "doc.text", text: "Der Inhalt steht wie alle OpenStreetMap-Daten unter der Open Database License (ODbL).")
                ReportHint(symbol: "network", text: "OpenStreetMap verarbeitet beim Senden deine IP-Adresse. Dafür gilt die Datenschutzerklärung der OpenStreetMap Foundation.")
                Link(destination: ReportText.osmfPrivacyPolicy) {
                    Label("Datenschutzerklärung der OSMF", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint(Text("Öffnet osmfoundation.org im Browser."))
                ReportHint(symbol: "iphone", text: "LittleBrother hat dafür keinen eigenen Server und speichert die Meldung nicht.")
                Toggle(isOn: $model.hasConsented) {
                    Text("Ich habe das gelesen und möchte die Meldung so veröffentlichen.")
                }
                .disabled(model.isSending)
                .accessibilityIdentifier("report.consent")
            } header: {
                Text("Bevor du sendest")
            } footer: {
                Text("Ziel: \(model.apiHost)")
                    .foregroundStyle(LBColor.secondaryText)
            }

            if let failure = model.failure {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(ReportText.message(for: failure))
                            if case .submission(let error) = failure, error.mayHaveBeenCreated {
                                Text("Möglicherweise ist die Meldung trotzdem angekommen. Prüfe vor einem neuen Versuch auf openstreetmap.org, ob an dieser Stelle schon ein neuer Hinweis steht.")
                                    .font(.subheadline)
                                    .foregroundStyle(LBColor.secondaryText)
                            }
                        }
                    } icon: {
                        Image(systemName: failure == .dailyLimitReached ? "hand.raised" : "exclamationmark.triangle")
                            .foregroundStyle(LBColor.warning)
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("report.failure")
                }
            }

            Section {
                Button {
                    Task { await model.send() }
                } label: {
                    HStack(spacing: 8) {
                        if model.isSending { ProgressView() }
                        Text(sendTitle)
                    }
                    .foregroundStyle(LBColor.onAccent)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(!model.canSend)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("report.send")

                Button("Angaben ändern") { model.editForm() }
                    .disabled(model.isSending)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("report.edit")
            } footer: {
                Text(ReportText.remaining(model.remainingReportsToday))
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
    }

    private var sendTitle: LocalizedStringKey {
        if model.isSending { return "Wird gesendet …" }
        if case .submission = model.failure { return "Erneut versuchen" }
        return "An OpenStreetMap senden"
    }

    private var positionSource: LocalizedStringKey {
        switch model.mode {
        case .missing: "Aus deinem GPS-Standort. Karte: Apple"
        case .problem: "Position der Kamera in OpenStreetMap. Karte: Apple"
        }
    }
}

// MARK: - Erfolg

private struct ReportSentView: View {
    let receipt: OSMNoteReceipt
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Danke! Deine Meldung ist bei OpenStreetMap.")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("report.sent")
                Text("Hinweis Nr. \(String(receipt.id))")
                    .font(.headline)
                Text("Freiwillige der OpenStreetMap-Community prüfen die Meldung und tragen die Kamera gegebenenfalls ein oder korrigieren sie. In LittleBrother erscheint die Änderung erst nach einem späteren Datenupdate.")
                Link(destination: receipt.webURL) {
                    Label("Meldung bei OpenStreetMap ansehen", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .accessibilityHint(Text("Öffnet openstreetmap.org im Browser."))
                .accessibilityIdentifier("report.sent.link")
                Button {
                    onDone()
                } label: {
                    Text("Fertig").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Bausteine

/// Note-Text in Festbreitenschrift ohne automatische Silbentrennung: Die Vorschau zeigt nur Zeichen,
/// die auch gesendet werden (SwiftUI-`Text` trennt z. B. „Überwachungs-kamera“ oder URLs).
private struct NoteTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let style = NSMutableParagraphStyle()
        style.hyphenationFactor = 0
        style.lineBreakMode = .byWordWrapping
        let font = UIFontMetrics(forTextStyle: .callout)
            .scaledFont(for: .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular))
        view.attributedText = NSAttributedString(
            string: text,
            attributes: [.font: font, .paragraphStyle: style, .foregroundColor: UIColor.label]
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }
}


/// Kartenausschnitt (Apple) mit der Meldeposition; nur Anzeige, die Position lässt sich nicht verschieben.
private struct ReportPositionMap: View {
    let coordinate: Coordinate
    let accuracyMeters: Double?

    var body: some View {
        let center = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
        Map(
            initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: 150, longitudinalMeters: 150)),
            interactionModes: []
        ) {
            if let accuracyMeters {
                MapCircle(center: center, radius: accuracyMeters)
                    .foregroundStyle(.tint.opacity(0.15))
                    .stroke(.tint, lineWidth: 1)
            }
            Marker(String(localized: "Meldung"), systemImage: "exclamationmark.bubble", coordinate: center)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Kartenausschnitt mit der Position der Meldung"))
    }
}

/// Texte des Meldeablaufs, die nicht direkt als Literal in einer View stehen.
enum ReportText {
    static let osmfPrivacyPolicy = URL(string: "https://osmfoundation.org/wiki/Privacy_Policy")!

    static func option(_ type: CameraType) -> String {
        switch type {
        case .fixed: String(localized: "Fest")
        case .dome: String(localized: "Kuppel")
        case .panning: String(localized: "Schwenkbar")
        case .unknown: String(localized: "Weiß nicht")
        }
    }

    static func option(_ area: MonitoredArea) -> String {
        switch area {
        case .publicSpace: String(localized: "Öffentlichen Raum (Straße, Platz, Bahnhof)")
        case .unknown: String(localized: "Weiß nicht")
        }
    }

    static func option(_ mount: MountType) -> String {
        switch mount {
        case .wall: String(localized: "Wand")
        case .pole: String(localized: "Mast")
        case .ceiling: String(localized: "Decke")
        case .unknown, .streetLamp, .other: String(localized: "Weiß nicht")
        }
    }

    static func option(_ kind: CameraProblemReport.Kind) -> String {
        switch kind {
        case .removed: String(localized: "Die Kamera existiert nicht mehr")
        case .wrongDetails: String(localized: "Die Angaben sind falsch")
        }
    }

    /// Koordinaten wie im Note-Aufruf, mit Punkt als Dezimaltrennzeichen.
    static func coordinates(_ coordinate: Coordinate) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(6)).grouping(.never)
            .locale(Locale(identifier: "en_US_POSIX"))
        return String(localized: "Breite \(coordinate.latitude.formatted(style)), Länge \(coordinate.longitude.formatted(style))")
    }

    /// GPS-Genauigkeit in ganzen Metern (wie im Note-Text), z. B. „8 m“.
    static func meters(_ value: Double) -> String {
        Measurement(value: max(1, value.rounded()), unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func remaining(_ count: Int) -> String {
        String(localized: "Heute sind noch \(count) Meldungen möglich.")
    }

    static func message(for failure: CameraReportModel.Failure) -> String {
        switch failure {
        case .dailyLimitReached:
            return String(localized: "Du hast heute schon \(CameraReportPolicy.maxReportsPerDay) Meldungen gesendet. Damit OpenStreetMap nicht mit Meldungen überflutet wird, sind weitere erst morgen möglich.")
        case .submission(let error):
            switch error {
            case .offline:
                return String(localized: "Keine Internetverbindung. Deine Angaben bleiben erhalten. Versuche es erneut, sobald du online bist.")
            case .connectionLost:
                return String(localized: "Die Verbindung ist während des Sendens abgebrochen.")
            case .timedOut:
                return String(localized: "Zeitüberschreitung: OpenStreetMap hat nicht rechtzeitig geantwortet.")
            case .rateLimited:
                return String(localized: "OpenStreetMap nimmt gerade zu viele Anfragen an. Bitte versuche es später erneut.")
            case .forbidden:
                return String(localized: "OpenStreetMap nimmt an diesem Ort derzeit keine anonymen Hinweise an. Mit einem eigenen OpenStreetMap-Konto kannst du die Kamera auf openstreetmap.org melden.")
            case .rejected(let status):
                return String(localized: "OpenStreetMap hat die Meldung abgelehnt (HTTP \(status)).")
            case .serverError(let status):
                return String(localized: "OpenStreetMap ist gerade nicht erreichbar (HTTP \(status)). Bitte versuche es später erneut.")
            case .invalidResponse:
                return String(localized: "Die Antwort von OpenStreetMap war unvollständig.")
            case .insecureConnection:
                return String(localized: "Es konnte keine sichere Verbindung zu OpenStreetMap hergestellt werden.")
            case .other:
                return String(localized: "Die Meldung konnte nicht gesendet werden. Bitte versuche es erneut.")
            }
        }
    }
}

#Preview("Kamera fehlt?") {
    let location = PreviewReportLocation(fix: .previewBerlin)
    CameraReportSheet(
        model: CameraReportModel(
            mode: .missing,
            platform: CameraReportPlatform(
                location: location,
                compass: location,
                cameras: InMemoryCameraStore.preview,
                submitter: PreviewNoteSubmitter(),
                quota: ReportQuotaStore(defaults: UserDefaults(suiteName: "lb.preview.report") ?? .standard),
                apiHost: "api.openstreetmap.org"
            )
        )
    )
}

#Preview("Problem melden") {
    let location = PreviewReportLocation(fix: .previewBerlin)
    CameraReportSheet(
        model: CameraReportModel(
            mode: .problem(InMemoryCameraStore.preview.cameras[3]),
            platform: CameraReportPlatform(
                location: location,
                compass: location,
                cameras: InMemoryCameraStore.preview,
                submitter: PreviewNoteSubmitter(),
                quota: ReportQuotaStore(defaults: UserDefaults(suiteName: "lb.preview.report") ?? .standard),
                apiHost: "api.openstreetmap.org"
            )
        )
    )
}
