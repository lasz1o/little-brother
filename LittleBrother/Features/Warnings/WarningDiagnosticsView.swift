import LBAppCore
import LBData
import LBDomain
import SwiftUI
import UIKit

/// Hinweis-Diagnose: Berechtigungen, Systemzustand, Sitzung, Regionen, letzte
/// Auswertung und Packstand. Enthält und exportiert bewusst keine Koordinaten und keine Kamera-IDs.
struct WarningDiagnosticsView: View {
    let dependencies: AppDependencies

    @State private var pack: PackInfo?
    @State private var copied = false

    private var controller: WarningController { dependencies.warnings }

    var body: some View {
        List {
            Section("Berechtigungen") {
                LabeledContent("Standort", value: controller.locationAccess.authorization.text)
                LabeledContent("Genauigkeit", value: accuracyText)
                LabeledContent("Mitteilungen", value: controller.notificationAuthorization.text)
            }
            Section("System") {
                LabeledContent("Stromsparmodus", value: onOff(controller.systemConditions.isLowPowerModeEnabled))
                LabeledContent("Hintergrundaktualisierung", value: controller.systemConditions.backgroundRefresh.text)
                LabeledContent(
                    "Geschützte Daten",
                    value: controller.systemConditions.isProtectedDataAvailable
                        ? String(localized: "Verfügbar") : String(localized: "Gesperrt")
                )
            }
            Section("Hinweise") {
                LabeledContent("Unterwegs-Sitzung", value: controller.sessionState.text)
                LabeledContent("Passive Überwachung", value: controller.passiveState.text)
                LabeledContent("Überwachte Regionen", value: "\(controller.monitoredRegionCount)")
                LabeledContent("Genaue Verfolgung", value: onOff(controller.isPassiveTracking))
                LabeledContent("Letzte Genauigkeit", value: lastAccuracyText)
                let limitations = controller.sessionState.limitations
                    .union(controller.passiveState.limitations)
                    .sorted { $0.rawValue < $1.rawValue }
                ForEach(limitations, id: \.self) { limitation in
                    Label(limitation.text, systemImage: limitation.symbol)
                }
            }
            Section("Letzte Auswertung") {
                if let evaluation = controller.lastEvaluation {
                    LabeledContent("Zeit") { Text(evaluation.date, style: .time) }
                    LabeledContent("Ergebnis", value: evaluation.outcome.text)
                    LabeledContent("Neue Treffer", value: "\(evaluation.hitCount)")
                } else {
                    Text("Noch keine Auswertung in diesem App-Start.")
                        .foregroundStyle(LBColor.secondaryText)
                }
            }
            Section("Kameradaten") {
                if let pack {
                    LabeledContent("Generation", value: "\(pack.generation)")
                    LabeledContent("Datenstand") { Text(pack.sourceSnapshotAt, format: .dateTime.day().month().year()) }
                    LabeledContent("Kameras", value: pack.recordCount.formatted())
                } else {
                    Text("Kein aktiver Kamerapack.")
                        .foregroundStyle(LBColor.secondaryText)
                }
            }
            Section {
                Button {
                    UIPasteboard.general.string = report()
                    copied = true
                } label: {
                    Label(
                        copied ? LocalizedStringKey("Diagnose kopiert") : LocalizedStringKey("Diagnose kopieren"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                }
            } footer: {
                Text("Die Diagnose enthält keine Koordinaten, keine Orte und keine Kamera-IDs.")
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .navigationTitle("Hinweis-Diagnose")
        .task {
            pack = await dependencies.packManager.activeInfo()
            await controller.refreshNotificationAuthorization()
        }
    }

    private var accuracyText: String {
        WarningDiagnosticsReport.accuracyText(isFullAccuracy: controller.locationAccess.isFullAccuracy)
    }

    private var lastAccuracyText: String {
        WarningDiagnosticsReport.lastAccuracyText(controller.lastFixAccuracy)
    }

    private func onOff(_ value: Bool) -> String {
        WarningDiagnosticsReport.onOff(value)
    }

    /// Klartext für „Diagnose kopieren“, ohne Koordinaten und IDs.
    private func report() -> String {
        WarningDiagnosticsReport.format(
            WarningDiagnosticsReport.Snapshot(
                createdAt: Date(),
                locationAuthorization: controller.locationAccess.authorization.text,
                isFullAccuracy: controller.locationAccess.isFullAccuracy,
                notificationAuthorization: controller.notificationAuthorization.text,
                isLowPowerModeEnabled: controller.systemConditions.isLowPowerModeEnabled,
                backgroundRefresh: controller.systemConditions.backgroundRefresh.text,
                sessionState: controller.sessionState.text,
                passiveState: controller.passiveState.text,
                monitoredRegionCount: controller.monitoredRegionCount,
                isPassiveTracking: controller.isPassiveTracking,
                lastFixAccuracy: controller.lastFixAccuracy,
                limitations: controller.sessionState.limitations.union(controller.passiveState.limitations),
                lastEvaluation: controller.lastEvaluation,
                lastEvaluationOutcome: controller.lastEvaluation?.outcome.text,
                pack: pack
            )
        )
    }
}

#Preview {
    let dependencies = AppDependencies(mode: .fixtures)
    NavigationStack {
        WarningDiagnosticsView(dependencies: dependencies)
    }
}
