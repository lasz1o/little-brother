#if DEBUG
import LBAppCore
import SwiftUI

/// Entwickleransicht für empfangene Roh-Advertisements (nur in Debug-Builds).
struct GlassesDebugLogView: View {
    let model: GlassesScanModel

    var body: some View {
        List {
            Section {
                Label {
                    Text("Nur im Debug-Build sichtbar – im Release nicht enthalten. Zeigt empfangene Pakete der aktuellen Sitzung im Arbeitsspeicher.")
                        .font(.footnote)
                        .foregroundStyle(LBColor.secondaryText)
                } icon: {
                    AttributeIcon(systemName: "wrench.and.screwdriver")
                }
            }

            if model.recentRawLogs.isEmpty {
                ContentUnavailableView {
                    Label("Keine Rohpakete", systemImage: "dot.radiowaves.left.and.right")
                } description: {
                    Text("Starte die Suche im Brillen-Tab, um BLE-Pakete in der Umgebung mitzulesen.")
                        .foregroundStyle(LBColor.secondaryText)
                }
            } else {
                Section("Letzte Pakete (\(model.recentRawLogs.count))") {
                    ForEach(model.recentRawLogs) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(entry.outcomeSummary)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(entry.receivedAt.formatted(date: .omitted, time: .standard))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(LBColor.secondaryText)
                            }
                            if let payload = entry.payloadHex {
                                Text("Payload: \(payload)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(LBColor.secondaryText)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("BLE-Rohpakete (Debug)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Leeren") {
                    model.clearRawLogs()
                }
                .disabled(model.recentRawLogs.isEmpty)
            }
        }
    }
}
#endif
