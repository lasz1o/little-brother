import LBAppCore
import LBDomain
import SwiftUI

/// Start einer Unterwegs-Sitzung: Fortbewegung, Radius, Grenzen; danach bei Bedarf die Primer
/// für Standort und Mitteilungen, dann der Start im Vordergrund.
struct WarningSessionStartSheet: View {
    let controller: WarningController

    private enum Step {
        case configure
        case locationPrimer
        case notificationPrimer
        case locationDenied
        case notificationsDenied
    }

    @Environment(\.dismiss) private var dismiss
    @State private var travelMode: TravelMode
    @State private var radius: WarningRadius
    @State private var duration: WarningSessionDuration
    @State private var step = Step.configure
    @State private var isStarting = false

    init(controller: WarningController) {
        self.controller = controller
        _travelMode = State(initialValue: controller.settings.travelMode)
        _radius = State(initialValue: controller.settings.radius)
        _duration = State(initialValue: controller.settings.sessionDuration)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Unterwegs-Hinweise")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen", role: .cancel) { dismiss() }
                    }
                }
        }
        .task { await controller.refreshNotificationAuthorization() }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .configure:
            configuration
        case .locationPrimer, .locationDenied:
            WarningPermissionPrimer(kind: .locationWhenInUse, isDenied: step == .locationDenied) {
                await controller.requestLocationAuthorization()
                await proceed()
            } onBack: {
                step = .configure
            }
        case .notificationPrimer, .notificationsDenied:
            WarningPermissionPrimer(kind: .notifications, isDenied: step == .notificationsDenied) {
                await controller.requestNotificationAuthorization()
                await proceed()
            } onBack: {
                step = .configure
            }
        }
    }

    @State private var isShowingLimits = false

    private var configuration: some View {
        Form {
            Section {
                Picker("Fortbewegung", selection: $travelMode) {
                    ForEach(TravelMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .adaptivePickerStyle()
                .accessibilityIdentifier("warningSession.travelMode")
            } header: {
                Text("Fortbewegung")
            }

            if travelMode == .driving {
                Section {
                    Label {
                        Text("§ 23 Abs. 1c StVO verbietet Funktionen zur Anzeige von Verkehrsüberwachung am Steuer. Verkehrs-, Kennzeichen- und gesperrte Kameras sind ausgeschlossen. Vor Abfahrt starten.")
                            .font(.callout)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(LBColor.warning)
                            .accessibilityHidden(true)
                    }
                } header: {
                    Text("Wichtig beim Autofahren")
                }
            }

            Section {
                WarningRadiusSlider(selection: $radius, identifier: "warningSession.radiusSlider")
                WarningDurationPicker(selection: $duration)
            } header: {
                Text("Radius & Dauer")
            } footer: {
                Text("Endet automatisch (max. 8 Std.). Dauerhafte Hinweise: Mehr → Hinweise.")
                    .foregroundStyle(LBColor.secondaryText)
            }

            Section {
                DisclosureGroup(isExpanded: $isShowingLimits) {
                    Text("Hinweise beziehen sich nur auf bekannte Kameras aus OpenStreetMap und sind ohne Gewähr: Kameras können fehlen, verlegt oder außer Betrieb sein, Hinweise können verspätet kommen oder ausbleiben. Dein Standort wird nur auf diesem iPhone verarbeitet.")
                        .font(.callout)
                        .foregroundStyle(LBColor.secondaryText)
                } label: {
                    Label {
                        Text("Nur bekannte OSM-Kameras, ohne Gewähr – lokal")
                            .font(.subheadline)
                            .foregroundStyle(LBColor.secondaryText)
                    } icon: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(LBColor.secondaryText)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("warningSession.limits")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                Button {
                    Task { await proceed() }
                } label: {
                    Label("Hinweise starten", systemImage: "bell.and.waves.left.and.right")
                        .foregroundStyle(LBColor.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isStarting)
                .accessibilityIdentifier("warningSession.start")
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(.bar)
        }
    }

    private func proceed() async {
        if controller.settings.radius != radius {
            controller.updateSettings { $0.radius = radius }
        }
        switch controller.locationAccess.authorization {
        case .notDetermined:
            step = .locationPrimer
            return
        case .denied, .restricted:
            step = .locationDenied
            return
        case .whenInUse, .always:
            break
        }
        switch controller.notificationAuthorization {
        case .notDetermined:
            step = .notificationPrimer
            return
        case .denied:
            step = .notificationsDenied
            return
        case .authorized:
            break
        }
        isStarting = true
        defer { isStarting = false }
        switch await controller.startSession(travelMode: travelMode, duration: duration) {
        case .started, .disabled: dismiss()
        case .locationDenied: step = .locationDenied
        case .notificationsDenied: step = .notificationsDenied
        }
    }
}

/// Radius-Schieberegler in 50-m-Stufen (50–500 m), analog zur Umgebungsliste.
struct WarningRadiusSlider: View {
    @Binding var selection: WarningRadius
    var identifier: String = "warningSession.radiusSlider"
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stops = WarningRadius.allCases
        let indexBinding = Binding<Double>(
            get: { Double(stops.firstIndex(of: selection) ?? 0) },
            set: { newValue in
                let index = min(max(Int(newValue.rounded()), 0), stops.count - 1)
                selection = stops[index]
            }
        )
        let headerLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout())
        VStack(alignment: .leading, spacing: 6) {
            headerLayout {
                Text("Hinweis-Radius")
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Text(selection.title)
                    .monospacedDigit()
                    .foregroundStyle(LBColor.secondaryText)
                    .accessibilityIdentifier("\(identifier).value")
            }
            Slider(value: indexBinding, in: 0...Double(stops.count - 1), step: 1) {
                Text("Hinweis-Radius")
            }
            .accessibilityLabel(Text("Hinweis-Radius"))
            .accessibilityValue(Text(selection.title))
            .accessibilityIdentifier(identifier)
            HStack {
                Text(stops[0].title)
                Spacer()
                Text(stops[stops.count - 1].title)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(LBColor.secondaryText)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
    }
}

/// Dauer-Kurzwahl; bei großen Schriftgrößen als Menü statt Segmenten.
struct WarningDurationPicker: View {
    @Binding var selection: WarningSessionDuration

    var body: some View {
        Picker("Dauer", selection: $selection) {
            ForEach(WarningSessionDuration.allCases, id: \.self) { duration in
                Text(duration.title).tag(duration)
            }
        }
        .adaptivePickerStyle()
        .accessibilityIdentifier("warningSession.duration")
    }
}

/// Laufende Sitzung: Zustand, Grenzen, letzte Auswertung, Live Activity, Beenden.
struct WarningSessionDetailSheet: View {
    let controller: WarningController
    var liveActivity: WarningLiveActivityController?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let status = WarningStatusPresentation(controller: controller)
                    Label(status.title, systemImage: status.symbol)
                        .font(.headline)
                    if let mode = controller.sessionState.travelMode {
                        LabeledContent("Fortbewegung", value: mode.title)
                    }
                    LabeledContent("Radius", value: controller.settings.radius.title)
                        .accessibilityIdentifier("warningSession.radius")
                    if let since = controller.sessionState.since {
                        LabeledContent("Seit") { Text(since, style: .time) }
                        LabeledContent("Endet spätestens") {
                            Text(
                                controller.sessionEndsAt
                                    ?? since.addingTimeInterval(WarningController.maximumSessionDuration),
                                style: .time
                            )
                        }
                    }
                    LabeledContent("Hinweise in dieser Sitzung", value: controller.sessionHintCount.formatted())
                        .accessibilityIdentifier("warningSession.hintCount")
                    if let liveActivity {
                        LabeledContent("Live-Aktivität", value: liveActivityStatus(liveActivity))
                            .accessibilityIdentifier("warningSession.liveActivity")
                    }
                }

                let limitations = controller.sessionState.limitations.sorted { $0.rawValue < $1.rawValue }
                if !limitations.isEmpty {
                    Section("Eingeschränkt") {
                        ForEach(limitations, id: \.self) { limitation in
                            Label(limitation.text, systemImage: limitation.symbol)
                        }
                        if limitations.contains(where: \.isFixableInSettings) {
                            Button("Einstellungen öffnen") {
                                if let url = SystemSettingsLink.app { openURL(url) }
                            }
                        }
                    }
                }

                if let evaluation = controller.lastEvaluation {
                    Section("Letzte Auswertung") {
                        LabeledContent(evaluation.outcome.text) { Text(evaluation.date, style: .time) }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        controller.stopSession()
                        dismiss()
                    } label: {
                        Label("Hinweise beenden", systemImage: "stop.circle")
                            .frame(minHeight: 44)
                    }
                    .foregroundStyle(LBColor.failure)
                    .accessibilityIdentifier("warningSession.stop")
                } footer: {
                    Text("Hinweise sind ohne Gewähr. Bitte achte weiter selbst auf deine Umgebung.")
                        .foregroundStyle(LBColor.secondaryText)
                }
            }
            .navigationTitle("Unterwegs-Hinweise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }

    /// Die Sitzung läuft auch ohne Live Activity; hier steht nur, ob sie angezeigt wird.
    private func liveActivityStatus(_ liveActivity: WarningLiveActivityController) -> String {
        if !liveActivity.areActivitiesEnabled {
            String(localized: "In den iOS-Einstellungen aus")
        } else if liveActivity.isShowingActivity {
            String(localized: "Auf dem Sperrbildschirm")
        } else {
            String(localized: "Nicht angezeigt")
        }
    }
}

#Preview("Start") {
    let dependencies = AppDependencies(mode: .fixtures)
    WarningSessionStartSheet(controller: dependencies.warnings)
}

#Preview("Laufend") {
    let dependencies = AppDependencies(mode: .fixtures)
    WarningSessionDetailSheet(controller: dependencies.warnings, liveActivity: dependencies.liveActivity)
        .task { await dependencies.warnings.startSession(travelMode: .cycling) }
}
