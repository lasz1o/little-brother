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

    private var configuration: some View {
        Form {
            Section {
                Picker("Fortbewegung", selection: $travelMode) {
                    ForEach(TravelMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Fortbewegung")
            } footer: {
                Text("Bestimmt, wie iOS die Position bestimmt (Fußweg, Radweg oder Straße).")
                    .foregroundStyle(LBColor.secondaryText)
            }

            if travelMode == .driving {
                Section {
                    Label {
                        Text("Wer ein Fahrzeug führt, darf keine Funktionen zur Anzeige von Verkehrsüberwachung nutzen (§ 23 Abs. 1c StVO). LittleBrother schließt Verkehrs- und Kennzeichenkameras sowie im Datenstand gesperrte Kameras von Hinweisen aus. Starte die Sitzung vor der Abfahrt; Bedienung während der Fahrt ist nicht vorgesehen.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(LBColor.warning)
                    }
                } header: {
                    Text("Wichtig beim Autofahren")
                }
            }

            Section {
                WarningRadiusPicker(selection: $radius)
            } header: {
                Text("Hinweis-Radius")
            }

            Section {
                WarningDurationPicker(selection: $duration)
            } header: {
                Text("Dauer")
            } footer: {
                Text("Die Sitzung endet automatisch nach der gewählten Zeit (höchstens 8 Stunden wegen iOS-Live-Aktivitäten). Für Hinweise ohne Zeitlimit kannst du unter Einstellungen → Hinweise die passiven Hinweise einschalten.")
                    .foregroundStyle(LBColor.secondaryText)
            }

            Section {
                Text("Hinweise beziehen sich nur auf bekannte Kameras aus OpenStreetMap und sind ohne Gewähr: Kameras können fehlen, verlegt oder außer Betrieb sein, Hinweise können verspätet kommen oder ausbleiben. Dein Standort wird nur auf diesem iPhone verarbeitet. Die Sitzung endet automatisch nach der gewählten Dauer.")
                    .font(.callout)
            } header: {
                Text("Grenzen")
            }

            Section {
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
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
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

/// Radius-Kurzwahl; bei großen Schriftgrößen als Menü statt Segmenten.
struct WarningRadiusPicker: View {
    @Binding var selection: WarningRadius

    var body: some View {
        Picker("Radius", selection: $selection) {
            ForEach(WarningRadius.allCases, id: \.self) { radius in
                Text(radius.title).tag(radius)
            }
        }
        .adaptivePickerStyle()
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
