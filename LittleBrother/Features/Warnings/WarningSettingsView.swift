import LBAppCore
import LBDomain
import SwiftUI

/// Einstellungen und Steuerung der Hinweise (Mehr-Tab). Erwartet einen umgebenden `NavigationStack`.
struct WarningSettingsView: View {
    let dependencies: AppDependencies

    private enum Sheet: Identifiable {
        case startSession
        case sessionDetails
        case passivePrimer

        var id: Self { self }
    }

    @State private var sheet: Sheet?
    @State private var testHintMessage: String?
    @Environment(\.openURL) private var openURL

    private var controller: WarningController { dependencies.warnings }

    var body: some View {
        Form {
            sessionSection
            hintSection
            exclusionSection
            passiveSection
            testSection
            Section {
                NavigationLink {
                    WarningDiagnosticsView(dependencies: dependencies)
                } label: {
                    Label("Hinweis-Diagnose", systemImage: "stethoscope")
                }
            }
        }
        .navigationTitle("Hinweise")
        .task { await controller.refreshNotificationAuthorization() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .startSession: WarningSessionStartSheet(controller: controller)
            case .sessionDetails: WarningSessionDetailSheet(controller: controller, liveActivity: dependencies.liveActivity)
            case .passivePrimer: WarningPassiveEnableSheet(controller: controller)
            }
        }
    }

    // MARK: Abschnitte

    private var sessionSection: some View {
        Section {
            let status = WarningStatusPresentation(controller: controller)
            // Kein `Label` als Wert: In Listenzeilen bricht dessen Layout unter iOS 26 um.
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    Image(systemName: status.symbol)
                        .accessibilityHidden(true)
                    Text(controller.sessionState.text)
                }
            }
            .accessibilityElement(children: .combine)
            if controller.sessionState.isRunning {
                Button("Sitzung anzeigen oder beenden") { sheet = .sessionDetails }
            } else {
                Button("Unterwegs-Hinweise starten") { sheet = .startSession }
            }
        } header: {
            Text("Unterwegs-Sitzung")
        } footer: {
            if !controller.sessionState.isRunning, let end = controller.lastSessionEnd, end != .manual {
                Text(end.text)
                    .foregroundStyle(LBColor.secondaryText)
            } else {
                Text("Du startest die Sitzung bewusst; sie endet manuell, nach der gewählten Dauer (1–8 Stunden) oder wenn der Standortzugriff fehlt.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
    }

    private var hintSection: some View {
        Section {
            Picker("Radius", selection: binding(\.radius)) {
                ForEach(WarningRadius.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Erneuter Hinweis frühestens nach", selection: binding(\.cooldown)) {
                ForEach(WarningCooldown.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Ton", isOn: binding(\.playsSound))
                .accessibilityIdentifier("warnings.sound")
            Toggle("Details auf dem Sperrbildschirm", isOn: binding(\.showsDetailsOnLockScreen))
                .accessibilityIdentifier("warnings.lockScreenDetails")
        } header: {
            Text("Hinweise")
        } footer: {
            Text("Ohne Details zeigt der Sperrbildschirm nur „Bekannte Kamera in ca. 80 m“, ohne Ort oder Adresse. Mit Details zusätzlich die Bauform.")
                .foregroundStyle(LBColor.secondaryText)
        }
    }

    private var exclusionSection: some View {
        Section {
            Label {
                Text("Kameras zur Verkehrsüberwachung und Kameras mit Kennzeichenerfassung lösen in dieser Version keine Hinweise aus, weil die Rechtslage nach § 23 Abs. 1c StVO für sie ungeklärt ist. Ebenso Kameras, die der Datenstand von Hinweisen ausschließt, und Kameras mit unsicherem Status (veraltet, umstritten, entfernt). Auf Karte und Liste bleiben sie sichtbar.")
            } icon: {
                Image(systemName: "nosign")
            }
            .font(.callout)
        } header: {
            Text("Ausgeschlossen")
        }
    }

    private var passiveSection: some View {
        Section {
            Toggle(isOn: passiveBinding) {
                VStack(alignment: .leading) {
                    Text("Passive Hinweise")
                    Text("Experimentell")
                        .font(.caption)
                        .foregroundStyle(LBColor.secondaryText)
                }
            }
            .accessibilityIdentifier("warnings.passive")
            if controller.passiveState.isEnabled {
                LabeledContent("Status", value: controller.passiveState.text)
                    .accessibilityIdentifier("warnings.passiveStatus")
                let limitations = controller.passiveState.limitations.sorted { $0.rawValue < $1.rawValue }
                ForEach(limitations, id: \.self) { limitation in
                    Label(limitation.text, systemImage: limitation.symbol)
                        .foregroundStyle(LBColor.warning)
                }
                if limitations.contains(where: \.isFixableInSettings) {
                    Button("Einstellungen öffnen") {
                        if let url = SystemSettingsLink.app { openURL(url) }
                    }
                }

                Picker("Batteriemodus", selection: binding(\.batteryMode)) {
                    ForEach(BatteryMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(controller.settings.batteryMode.explanation)
                    .font(.footnote)
                    .foregroundStyle(LBColor.secondaryText)

                Toggle("Ruhezeiten", isOn: quietHoursEnabled)
                    .accessibilityIdentifier("warnings.quietHours")
                if controller.settings.quietHours != nil {
                    DatePicker("Von", selection: quietHoursBoundary(\.startMinute), displayedComponents: .hourAndMinute)
                    DatePicker("Bis", selection: quietHoursBoundary(\.endMinute), displayedComponents: .hourAndMinute)
                }
            }
        } header: {
            Text("Passive Überwachung")
        } footer: {
            Text("Meldet sich auch ohne Sitzung, wenn du einen Bereich mit bekannten Kameras betrittst. Benötigt Standort „Immer“. Hinweise können deutlich später kommen oder ausbleiben, besonders im Stromsparmodus. iOS speichert die Mittelpunkte der registrierten Bereiche lokal, auch über das Beenden der App hinaus; beim Ausschalten werden sie entfernt. Ruhezeiten gelten nur hier, nicht für eine gestartete Sitzung.")
                .foregroundStyle(LBColor.secondaryText)
        }
    }

    private var testSection: some View {
        Section {
            Button("Testhinweis senden") {
                Task {
                    let delivered = await controller.sendTestHint()
                    testHintMessage = delivered
                        ? String(localized: "Testhinweis gesendet.")
                        : String(localized: "Testhinweis nicht möglich: Mitteilungen sind nicht erlaubt.")
                }
            }
            .accessibilityIdentifier("warnings.testHint")
            if let testHintMessage {
                Text(testHintMessage)
                    .font(.footnote)
                    .foregroundStyle(LBColor.secondaryText)
                    .accessibilityIdentifier("warnings.testHintResult")
            }
        } footer: {
            Text("Zeigt, wie ein Hinweis auf diesem iPhone aussieht – mit deinen Einstellungen für Ton und Sperrbildschirm.")
                .foregroundStyle(LBColor.secondaryText)
        }
    }

    // MARK: Bindungen

    private func binding<Value>(_ keyPath: WritableKeyPath<WarningSettings, Value>) -> Binding<Value> {
        let controller = controller
        return Binding(
            get: { controller.settings[keyPath: keyPath] },
            set: { newValue in controller.updateSettings { $0[keyPath: keyPath] = newValue } }
        )
    }

    private var passiveBinding: Binding<Bool> {
        let controller = controller
        return Binding(
            get: { controller.settings.passiveMonitoringEnabled },
            set: { isOn in
                if isOn {
                    sheet = .passivePrimer
                } else {
                    Task { await controller.disablePassive() }
                }
            }
        )
    }

    private var quietHoursEnabled: Binding<Bool> {
        let controller = controller
        return Binding(
            get: { controller.settings.quietHours != nil },
            set: { isOn in
                controller.updateSettings {
                    $0.quietHours = isOn ? QuietHours(startMinute: 22 * 60, endMinute: 7 * 60) : nil
                }
            }
        )
    }

    private func quietHoursBoundary(_ keyPath: WritableKeyPath<QuietHours, Int>) -> Binding<Date> {
        let controller = controller
        return Binding(
            get: {
                let minutes = controller.settings.quietHours?[keyPath: keyPath] ?? 0
                return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date())
                    ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                controller.updateSettings { settings in
                    var quietHours = settings.quietHours ?? QuietHours(startMinute: 22 * 60, endMinute: 7 * 60)
                    quietHours[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                    settings.quietHours = quietHours
                }
            }
        )
    }
}

/// Einschalten der passiven Überwachung: vor jedem Systemdialog ein Primer –
/// erst „Beim Verwenden“, dann Mitteilungen, zuletzt „Immer“.
struct WarningPassiveEnableSheet: View {
    let controller: WarningController

    private enum Step {
        case locationWhenInUse
        case notifications
        case locationAlways
    }

    @Environment(\.dismiss) private var dismiss
    @State private var step: Step?
    @State private var showsAlwaysDenied = false

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case nil:
                    ProgressView()
                case .locationWhenInUse:
                    WarningPermissionPrimer(kind: .locationWhenInUse, isDenied: isLocationDenied) {
                        await controller.requestLocationAuthorization()
                        step = nextStep()
                    } onBack: {
                        dismiss()
                    }
                case .notifications:
                    WarningPermissionPrimer(kind: .notifications, isDenied: false) {
                        await controller.requestNotificationAuthorization()
                        step = nextStep()
                    } onBack: {
                        dismiss()
                    }
                case .locationAlways:
                    WarningPermissionPrimer(kind: .locationAlways, isDenied: showsAlwaysDenied) {
                        switch await controller.enablePassive() {
                        case .enabled, .disabled: dismiss()
                        case .enabledWithoutAlways: showsAlwaysDenied = true
                        case .locationDenied: step = .locationWhenInUse
                        }
                    } onBack: {
                        dismiss()
                    }
                }
            }
            .navigationTitle("Passive Hinweise")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            await controller.refreshNotificationAuthorization()
            step = nextStep()
        }
    }

    private var isLocationDenied: Bool {
        [.denied, .restricted].contains(controller.locationAccess.authorization)
    }

    /// Verweigerte Mitteilungen blockieren nicht: Der Status zeigt dann „eingeschränkt“.
    private func nextStep() -> Step {
        if !controller.locationAccess.authorization.allowsForegroundUse { return .locationWhenInUse }
        if controller.notificationAuthorization == .notDetermined { return .notifications }
        return .locationAlways
    }
}

#Preview {
    let dependencies = AppDependencies(mode: .fixtures)
    NavigationStack {
        WarningSettingsView(dependencies: dependencies)
    }
}
