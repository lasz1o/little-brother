import LBAppCore
import LBDomain
import SwiftUI
import UIKit

private struct PresentedGlassesReport: Identifiable {
    let id = UUID()
    let summary: GlassesScanSummary
}

/// Hauptansicht des Tabs „Brillen“.
struct GlassesScreen: View {
    @Bindable var model: GlassesScanModel
    let onInspect: () -> Void

    @State private var presentedReport: PresentedGlassesReport?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if !model.hasCompletedIntro {
                GlassesIntroView(model: model)
            } else {
                scannerContent
            }
        }
        .toolbar {
            #if DEBUG
            if model.hasCompletedIntro, !FixtureOptions.current.hidesDebugTools {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: AppRoute.glassesDebug) {
                        Label("BLE-Rohpakete", systemImage: "wrench.and.screwdriver")
                    }
                    .accessibilityIdentifier("glasses.debug")
                }
            }
            #endif
        }
        .onAppear {
            model.onFirstFamilyDetected = { detection in
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.warning)
                let message = GlassesPresentation.detectionHeadline(for: detection)
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .sheet(item: $presentedReport) { item in
            GlassesReportView(summary: item.summary, catalogVersion: model.catalogVersion)
        }
    }

    private var scannerContent: some View {
        List {
            statusSection

            if !model.detections.isEmpty {
                Section(detectionsSectionTitle) {
                    ForEach(model.detections) { detection in
                        GlassesDetectionSummaryRow(
                            detection: detection,
                            lastSeenText: lastSeenText(for: detection)
                        )
                    }
                }
            }

            Section {
                NavigationLink(value: AppRoute.glassesInfo) {
                    HStack(spacing: 12) {
                        Image(systemName: "info.circle")
                            .font(.title3)
                            .foregroundStyle(LBColor.secondaryText)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("So erkennst du Kamerabrillen")
                            Text("LED, Linse, Bügel und rechtliche Einordnung")
                                .font(.footnote)
                                .foregroundStyle(LBColor.secondaryText)
                        }
                    }
                }
                .accessibilityIdentifier("glasses.infoLink")
            }

            Section {
                Toggle(
                    "Auch unsichere Treffer zeigen",
                    isOn: Binding(
                        get: { model.showUncertainMatches },
                        set: { model.setShowUncertainMatches($0) }
                    )
                )
                .accessibilityIdentifier("glasses.uncertainToggle")

                Toggle(
                    "Berichte nach der Suche anbieten",
                    isOn: Binding(
                        get: { model.offerReports },
                        set: { model.setOfferReports($0) }
                    )
                )
                .accessibilityIdentifier("glasses.reportsToggle")
            } header: {
                Text("Einstellungen")
            } footer: {
                Text("Unsichere Regeln treffen häufiger auch andere Geräte wie Meta Quest. Berichte teilst du immer selbst. Keine Verbindung zu den genannten Herstellern; Markennamen gehören ihren jeweiligen Inhabern.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .navigationTitle("Brillen")
    }

    /// Nach dem Ende der Suche sind die Hinweise nicht mehr „aktuell“.
    private var detectionsSectionTitle: LocalizedStringKey {
        if case .scanning = model.phase { return "Aktuelle Hinweise" }
        return "Hinweise aus dieser Suche"
    }

    /// Während der Suche relativ zur laufenden Uhr, danach als feste Uhrzeit: Die Uhr des Modells
    /// steht nach dem Ende, „gerade eben“ wäre dann dauerhaft falsch.
    private func lastSeenText(for detection: GlassesFamilyDetection) -> String {
        if case .scanning = model.phase {
            return GlassesPresentation.relativeTime(from: detection.lastSeenAt, to: model.now)
        }
        return detection.lastSeenAt.formatted(date: .omitted, time: .shortened)
    }

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                statusHeader
                statusActions
                    .adaptiveButtonBorderShape()
            }
            .padding(.vertical, 4)
        } header: {
            Label("Experimentell · Ohne Gewähr", systemImage: "flask")
                .font(.footnote)
                .foregroundStyle(LBColor.secondaryText)
                .textCase(nil)
        } footer: {
            Text(statusFooterText)
                .foregroundStyle(LBColor.secondaryText)
        }
    }

    @ViewBuilder
    private var statusHeader: some View {
        switch model.phase {
        case .idle:
            HStack(alignment: .center, spacing: 14) {
                StatusBadgeIcon(systemName: "eyeglasses", tint: LBColor.camera)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bereit zur Suche")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Vordergrundsuche · höchstens 30 Min.")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("glasses.statusCard")

        case .scanning(_, let deadline):
            HStack(alignment: .center, spacing: 14) {
                CalmScanIndicator(reduceMotion: reduceMotion)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Suche läuft")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Restzeit \(GlassesPresentation.countdownString(until: deadline, from: model.now)) · Bildschirm bleibt an")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(LBColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("glasses.countdown")
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("glasses.statusCard")

        case .finished(let summary):
            HStack(alignment: .top, spacing: 14) {
                StatusBadgeIcon(
                    systemName: summary.detections.isEmpty ? "checkmark.circle" : "exclamationmark.triangle",
                    tint: summary.detections.isEmpty ? LBColor.secondaryText : LBColor.warning
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(GlassesPresentation.summaryHeadline(for: summary))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(GlassesPresentation.endReasonText(for: summary.endReason)) · Dauer \(GlassesPresentation.formattedDuration(summary.durationSeconds))")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if summary.detections.isEmpty {
                        Text("Schließt nicht aus, dass eine Brille in der Nähe ist.")
                            .font(.footnote)
                            .foregroundStyle(LBColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("glasses.summary")

        case .unavailable(let reason):
            HStack(alignment: .top, spacing: 14) {
                StatusBadgeIcon(systemName: "exclamationmark.triangle", tint: LBColor.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text(unavailableTitle(reason))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(unavailableMessage(reason))
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("glasses.unavailable")
        }
    }

    @ViewBuilder
    private var statusActions: some View {
        switch model.phase {
        case .idle:
            Button {
                model.startScan()
            } label: {
                Label("Suche starten", systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(LBColor.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("glasses.start")

        case .scanning:
            VStack(spacing: 8) {
                Button {
                    model.stopScan()
                } label: {
                    Label("Suche beenden", systemImage: "stop.fill")
                        .foregroundStyle(LBColor.onAccent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(LBColor.failure)
                .controlSize(.large)
                .accessibilityIdentifier("glasses.stop")

                if !model.detections.isEmpty {
                    Button {
                        onInspect()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "eye")
                                .foregroundStyle(LBColor.camera)
                                .accessibilityHidden(true)
                            Text("Selbst nachsehen")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityIdentifier("glasses.inspect")
                }
            }

        case .finished(let summary):
            VStack(spacing: 8) {
                Button {
                    model.startScan()
                } label: {
                    Label("Erneut suchen", systemImage: "arrow.clockwise")
                        .foregroundStyle(LBColor.onAccent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("glasses.start")

                if !summary.detections.isEmpty {
                    Button {
                        onInspect()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "eye")
                                .foregroundStyle(LBColor.camera)
                                .accessibilityHidden(true)
                            Text("Selbst nachsehen")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityIdentifier("glasses.inspect")
                }

                if model.offerReports {
                    Button {
                        presentedReport = PresentedGlassesReport(summary: summary)
                    } label: {
                        Label("Bericht erstellen …", systemImage: "doc.text")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityIdentifier("glasses.report")
                }
            }

        case .unavailable(let reason):
            VStack(spacing: 8) {
                if reason == .unauthorized {
                    Button {
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settingsURL)
                        }
                    } label: {
                        Text("Einstellungen öffnen")
                            .foregroundStyle(LBColor.onAccent)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("glasses.openSettings")

                    Button {
                        model.retryAvailabilityCheck()
                        if case .idle = model.phase {
                            model.startScan()
                        }
                    } label: {
                        Text("Erneut prüfen")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityIdentifier("glasses.retry")
                } else {
                    Button {
                        model.retryAvailabilityCheck()
                        if case .idle = model.phase {
                            model.startScan()
                        }
                    } label: {
                        Text("Erneut prüfen")
                            .foregroundStyle(LBColor.onAccent)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("glasses.retry")
                }
            }
        }
    }

    private var statusFooterText: LocalizedStringKey {
        switch model.phase {
        case .idle:
            "Am besten beim Ankommen starten – getragene Brillen funken oft nur beim Einschalten oder aus dem Etui."
        case .scanning:
            if model.detections.isEmpty {
                "Getragene Brillen funken oft nur selten. „Nichts gefunden“ schließt keine Brille aus."
            } else {
                "Kein Beweis für eine Aufnahme – bitte niemanden allein wegen dieses Hinweises ansprechen."
            }
        case .finished(let summary):
            if summary.detections.isEmpty {
                "Wird mit euren Berichten besser – alle Signale bleiben flüchtig im Arbeitsspeicher."
            } else {
                "Kein Beweis für eine Aufnahme – bitte niemanden allein wegen dieses Hinweises ansprechen."
            }
        case .unavailable:
            "Karte, Umgebung und Hinweise funktionieren weiterhin ohne Bluetooth."
        }
    }

    private func unavailableTitle(_ reason: BluetoothUnavailableReason) -> LocalizedStringKey {
        switch reason {
        case .poweredOff: "Bluetooth ist ausgeschaltet"
        case .unauthorized: "Bluetooth-Zugriff fehlt"
        case .unsupported: "Bluetooth Low Energy nicht verfügbar"
        case .resetting: "Bluetooth startet neu"
        }
    }

    private func unavailableMessage(_ reason: BluetoothUnavailableReason) -> LocalizedStringKey {
        switch reason {
        case .poweredOff:
            "Schalte Bluetooth ein, um nach Kamerabrillen zu suchen."
        case .unauthorized:
            "LittleBrother hat keine Erlaubnis für Bluetooth. Ohne sie bleibt diese Suche deaktiviert."
        case .unsupported:
            "Dieses Gerät unterstützt die erforderliche Bluetooth-Suche nicht."
        case .resetting:
            "Die Bluetooth-Verbindung wird kurz neu aufgebaut. Versuche es gleich erneut."
        }
    }
}

private struct StatusBadgeIcon: View {
    let systemName: String
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.14))
                .frame(width: 40, height: 40)
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

private struct GlassesDetectionSummaryRow: View {
    let detection: GlassesFamilyDetection
    let lastSeenText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: detection.confidence == .definite ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(detection.confidence == .definite ? LBColor.camera : LBColor.warning)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(GlassesPresentation.detectionHeadline(for: detection))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(GlassesPresentation.confidenceBadge(for: detection.confidence)) · \(GlassesPresentation.proximityLabel(for: detection.proximityBand)) · \(lastSeenText)")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let note = GlassesPresentation.falsePositiveNote(for: detection.falsePositiveNoteKey) {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(LBColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("glasses.hit.\(detection.vendorFamily.rawValue)")
    }
}

/// Ruhige, nicht-radarartige Statusanzeige während der aktiven Suche.
private struct CalmScanIndicator: View {
    let reduceMotion: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(LBColor.camera.opacity(pulse ? 0.25 : 0.6), lineWidth: 2)
                .frame(width: 40, height: 40)
                .scaleEffect(pulse ? 1.15 : 0.92)
            Image(systemName: "eyeglasses")
                .font(.body.weight(.semibold))
                .foregroundStyle(LBColor.camera)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
