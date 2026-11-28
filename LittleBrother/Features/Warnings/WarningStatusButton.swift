import LBAppCore
import SwiftUI

/// Kompakter Hinweisstatus als schwebender Kartenbutton. Tippen öffnet den Start der
/// Unterwegs-Sitzung bzw. bei laufender Sitzung Details und Stopp. Das Sheet zeigt der Aufrufer,
/// damit es sich mit den übrigen Karten-Sheets (z. B. der Kurzinfo) nicht in die Quere kommt.
struct WarningStatusButton: View {
    let dependencies: AppDependencies
    /// `true`: Sitzung läuft, Details zeigen; `false`: Start zeigen.
    let onOpen: (_ isRunning: Bool) -> Void

    var body: some View {
        let controller = dependencies.warnings
        let status = WarningStatusPresentation(controller: controller)
        Button {
            onOpen(controller.sessionState.isRunning)
        } label: {
            Label(status.title, systemImage: status.symbol)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .buttonStyle(.glass)
        .tint(status.tint)
        .accessibilityLabel(Text("Hinweise"))
        .accessibilityValue(Text(status.accessibilityValue))
        .accessibilityHint(
            controller.sessionState.isRunning
                ? Text("Zeigt die laufende Sitzung und beendet sie auf Wunsch.")
                : Text("Startet Hinweise für unterwegs.")
        )
        .accessibilityIdentifier("warningStatusButton")
    }
}

#Preview {
    let dependencies = AppDependencies(mode: .fixtures)
    ZStack(alignment: .bottomTrailing) {
        Color.gray.opacity(0.2).ignoresSafeArea()
        WarningStatusButton(dependencies: dependencies) { _ in }
            .padding()
    }
}
