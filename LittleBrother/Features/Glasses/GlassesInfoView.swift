import SwiftUI

/// Augen-und-Ohren-Check und rechtliche Einordnung (Deutschland) für Kamerabrillen.
struct GlassesInfoView: View {
    var body: some View {
        List {
            Section {
                Text("Die Bluetooth-Suche zeigt nur ein Funksignal in der Nähe – sie beweist keine aktive Aufnahme. Ob es sich tatsächlich um eine Kamerabrille handelt, lässt sich nur vorsichtig vor Ort erkennen.")
                    .font(.subheadline)
                    .foregroundStyle(LBColor.secondaryText)
            }

            Section("Woran sich Kamerabrillen erkennen lassen") {
                InfoSketchRow(
                    kind: .recordingLED,
                    title: "Aufnahme-LED an der Ecke",
                    text: "Viele Kamerabrillen zeigen beim Foto oder Video eine kleine LED an der oberen Fassungsecke."
                )
                InfoSketchRow(
                    kind: .cameraLens,
                    title: "Kameralinse am Rahmen",
                    text: "An einer oder beiden Ecken vorn sitzt statt eines einfachen Ziernietes ein kleines rundes Linsenmodul in einer Verdickung des Rahmens."
                )
                InfoSketchRow(
                    kind: .thickTemple,
                    title: "Breiterer Bügel und Aufnahmetaste",
                    text: "Elektronik und Akku machen die Bügel oft breiter als bei normalen Brillen; oben am rechten Bügel sitzt bei vielen Modellen eine kleine Auslösetaste."
                )
                InfoSketchRow(
                    kind: .voiceCue,
                    title: "Sprachbefehle und Griff an den Bügel",
                    text: "Auslösen über Zuruf (z. B. „Hey Meta …“) oder durch kurzes Antippen bzw. Drücken an der Oberseite des Bügels."
                )
            }

            Section("Grenzen der Aufnahme-LED") {
                Label {
                    Text("Bei hellem Sonnenlicht, aus seitlichem Winkel oder auf mehrere Meter Entfernung ist die LED schwer zu sehen. Bei manchen Modellen leuchtet sie für reine Sprach-/KI-Abfragen nicht mit und wird eine Verdeckung teils nur beim Videostart geprüft (HmbBfDI, September 2026).")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                } icon: {
                    AttributeIcon(systemName: "sun.max")
                }
                .accessibilityElement(children: .combine)
            }

            Section {
                Label {
                    Text("Das Tragen einer Kamerabrille ist nicht verboten, und das Filmen im öffentlichen Raum ist nicht pauschal strafbar. Strafbar können unbefugte Aufnahmen in Wohnungen und in gegen Einblick besonders geschützten Räumen sein (§ 201a StGB), unbefugte Aufnahmen intimer Körperbereiche (§ 184k StGB) und das unbefugte Aufnehmen nichtöffentlich gesprochener Worte (§ 201 StGB). § 22 KUG regelt das Verbreiten von Bildnissen.")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                } icon: {
                    AttributeIcon(systemName: "scale.3d")
                }
                .accessibilityElement(children: .combine)

                Label {
                    Text("Nach Einschätzung des Hamburgischen Datenschutzbeauftragten (HmbBfDI, 2026) gelten bei erkennbaren Aufnahmen fremder Personen regelmäßig strenge DSGVO-Regeln außerhalb des engen privaten Kreises. Zudem gelten örtliche Hausrechtsverbote (etwa in Bädern, Saunen oder Vereinen).")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                } icon: {
                    AttributeIcon(systemName: "building.2")
                }
                .accessibilityElement(children: .combine)

                Label {
                    Text("Dies ist eine sachliche Übersicht und keine Rechtsberatung. Bitte sprich niemanden allein wegen eines Bluetooth-Hinweises an – Verwechslungen mit normalen Brillen oder anderen Geräten sind möglich.")
                        .font(.subheadline)
                        .foregroundStyle(LBColor.secondaryText)
                } icon: {
                    AttributeIcon(systemName: "hand.raised")
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Rechtliche Einordnung (Deutschland)")
            }

            Section {
                Text("Keine Verbindung zu den Herstellern (Meta, EssilorLuxottica, Snap, Brilliant Labs, Mentra, Rokid); Markennamen dienen ausschließlich zur sachlichen Einordnung und gehören ihren jeweiligen Inhabern.")
                    .font(.footnote)
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .navigationTitle("Kamerabrillen erkennen")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum InfoSketchKind {
    case recordingLED
    case cameraLens
    case thickTemple
    case voiceCue
}

private struct InfoSketchRow: View {
    let kind: InfoSketchKind
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            GlassesSketchGraphic(kind: kind)
                .frame(width: 58, height: 42)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(LBColor.secondaryText)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Eigene, schlichte Vektorskizzen ohne Produktfotos oder fremde Logos.
private struct GlassesSketchGraphic: View {
    let kind: InfoSketchKind

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)

            switch kind {
            case .recordingLED, .cameraLens:
                // Vorderansicht einer Ecke der Brillenfassung.
                let frame = Path(roundedRect: CGRect(x: 4, y: 8, width: w - 8, height: h - 16), cornerRadius: 8)
                context.stroke(frame, with: .color(.primary), style: stroke)
                let corner = CGRect(x: w - 16, y: 12, width: 7, height: 7)
                if kind == .recordingLED {
                    context.fill(Path(ellipseIn: corner), with: .color(LBColor.warning))
                } else {
                    context.fill(Path(ellipseIn: corner), with: .color(.primary))
                    context.stroke(Path(ellipseIn: corner.insetBy(dx: 1.5, dy: 1.5)), with: .color(LBColor.camera), lineWidth: 1.5)
                }

            case .thickTemple:
                // Seitenprofil eines breiteren Bügels mit Auslöseknopf oben.
                var arm = Path()
                arm.move(to: CGPoint(x: 6, y: h * 0.42))
                arm.addLine(to: CGPoint(x: w - 10, y: h * 0.42))
                arm.addLine(to: CGPoint(x: w - 6, y: h * 0.72))
                arm.addLine(to: CGPoint(x: 6, y: h * 0.65))
                arm.closeSubpath()
                context.stroke(arm, with: .color(.primary), style: stroke)
                let button = Path(roundedRect: CGRect(x: 16, y: h * 0.28, width: 10, height: 4), cornerRadius: 2)
                context.fill(button, with: .color(LBColor.camera))

            case .voiceCue:
                // Seitenbügel mit akustischen Wellenbögen.
                var arm = Path()
                arm.move(to: CGPoint(x: 6, y: h * 0.52))
                arm.addLine(to: CGPoint(x: w * 0.62, y: h * 0.52))
                context.stroke(arm, with: .color(.primary), style: stroke)
                for radius in [7.0, 13.0] {
                    var arc = Path()
                    arc.addArc(
                        center: CGPoint(x: w * 0.66, y: h * 0.52),
                        radius: radius,
                        startAngle: .degrees(-45),
                        endAngle: .degrees(45),
                        clockwise: false
                    )
                    context.stroke(arc, with: .color(LBColor.camera), style: stroke)
                }
            }
        }
    }
}
