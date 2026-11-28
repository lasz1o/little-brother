import ActivityKit
import AppIntents
import LBLiveActivity
import SwiftUI
import WidgetKit

/// Live Activity der Unterwegs-Sitzung auf dem Sperrbildschirm und in der Dynamic Island.
/// Zeigt Status, Fortbewegung, Zahl der Hinweise und Sitzungsende – nie Kameras, Orte, Abstände
/// oder Richtungen (§ 23 Abs. 1c StVO, Sichtbarkeit auf dem Sperrbildschirm).
///
/// Gestaltung wie die App (Variante D, 25.11.2026): Systemhintergrund wie die Listenkarten, Status
/// wie der Statusknopf der Karte (Symbol der Fortbewegung in Iris, „Eingeschränkt“ mit orangem
/// Dreieck), Werte im Nebentext, „Endet spätestens“ wie im Sitzungsblatt, „Beenden“ rot wie
/// „Hinweise beenden“.
struct WarningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WarningActivityAttributes.self) { context in
            WarningActivityLockScreenView(
                presentation: WarningActivityPresentation(
                    attributes: context.attributes,
                    state: context.state,
                    isStale: context.isStale
                )
            )
        } dynamicIsland: { context in
            let presentation = WarningActivityPresentation(
                attributes: context.attributes,
                state: context.state,
                isStale: context.isStale
            )
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    WarningActivityStatusSymbol(presentation: presentation, size: 34)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text("Unterwegs-Hinweise")
                            .font(.headline)
                        Text(presentation.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(presentation.tint)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(presentation.hintCountText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.trailing, 4)
                        .frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(presentation.detail ?? presentation.travelMode.title)
                            WarningActivityEndText(endsAt: presentation.endsAt)
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        WarningActivityEndButton(
                            sessionStartedAt: presentation.sessionStartedAt,
                            background: .white.opacity(0.14)
                        )
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: presentation.symbol)
                    .fontWeight(.semibold)
                    .foregroundStyle(presentation.tint)
                    .accessibilityLabel(Text(presentation.title))
            } compactTrailing: {
                Text(presentation.hintCount, format: .number)
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(ActivityColor.iris)
                    .accessibilityLabel(Text(presentation.hintCountText))
            } minimal: {
                Image(systemName: presentation.symbol)
                    .fontWeight(.semibold)
                    .foregroundStyle(presentation.tint)
                    .accessibilityLabel(Text("Unterwegs-Hinweise: \(presentation.title)"))
            }
            .keylineTint(ActivityColor.iris)
        }
    }
}

/// Sperrbildschirm und Mitteilungszentrale.
struct WarningActivityLockScreenView: View {
    let presentation: WarningActivityPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                WarningActivityStatusSymbol(presentation: presentation, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unterwegs-Hinweise")
                        .font(.headline)
                    Text(statusLine)
                        .font(.subheadline)
                        .foregroundStyle(ActivityColor.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(presentation.hintCountText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(ActivityColor.secondaryText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(presentation.accessibilitySummary))

            Divider()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    WarningActivityEndText(endsAt: presentation.endsAt)
                    if let lastHintAt = presentation.lastHintAt {
                        Text("Letzter Hinweis \(Text(lastHintAt, style: .time))")
                    }
                }
                .font(.footnote)
                .foregroundStyle(ActivityColor.secondaryText)
                .lineLimit(1)
                // Steht schon in der Zusammenfassung oben.
                .accessibilityHidden(true)
                Spacer(minLength: 8)
                WarningActivityEndButton(
                    sessionStartedAt: presentation.sessionStartedAt,
                    background: Color(uiColor: .tertiarySystemFill)
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .activityBackgroundTint(Color(uiColor: .systemBackground))
        .activitySystemActionForegroundColor(.primary)
    }

    /// „Hinweise an · Fahrrad“ bzw. „Eingeschränkt · Nur ungefährer Standort“; der Status in seiner Farbe.
    private var statusLine: AttributedString {
        var title = AttributedString(presentation.title)
        title.foregroundColor = presentation.tint
        title.font = .subheadline.weight(.semibold)
        return title + AttributedString(" · " + (presentation.detail ?? presentation.travelMode.title))
    }
}

/// Symbol des Status in seiner Farbe, ohne Fläche (Fortbewegung, Dreieck, Pause …).
struct WarningActivityStatusSymbol: View {
    let presentation: WarningActivityPresentation
    let size: CGFloat

    var body: some View {
        Image(systemName: presentation.symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(presentation.tint)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// „Endet spätestens 18:30“ – das späteste Sitzungsende (Start + Dauer), kein Countdown.
struct WarningActivityEndText: View {
    let endsAt: Date

    var body: some View {
        Text("Endet spätestens \(Text(endsAt, style: .time))")
    }
}

/// Beendet die Sitzung in der App über `EndWarningSessionIntent` (läuft im App-Prozess).
struct WarningActivityEndButton: View {
    let sessionStartedAt: Date
    let background: Color

    var body: some View {
        Button(intent: EndWarningSessionIntent(sessionStartedAt: sessionStartedAt)) {
            Label("Beenden", systemImage: "stop.circle")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(ActivityColor.failure)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(background, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Unterwegs-Hinweise beenden"))
    }
}

#Preview("Sperrbildschirm", as: .content, using: WarningActivityAttributes.preview) {
    WarningLiveActivity()
} contentStates: {
    WarningActivityAttributes.ContentState(status: .starting)
    WarningActivityAttributes.ContentState(status: .active, hintCount: 3, lastHintAt: .now)
    WarningActivityAttributes.ContentState(status: .paused, hintCount: 3)
    WarningActivityAttributes.ContentState(status: .limited, limitation: .approximateLocation, hintCount: 1)
}

#Preview("Dynamic Island", as: .dynamicIsland(.expanded), using: WarningActivityAttributes.preview) {
    WarningLiveActivity()
} contentStates: {
    WarningActivityAttributes.ContentState(status: .active, hintCount: 3, lastHintAt: .now)
    WarningActivityAttributes.ContentState(status: .limited, limitation: .locationUnavailable, hintCount: 0)
}

#Preview("Kompakt", as: .dynamicIsland(.compact), using: WarningActivityAttributes.preview) {
    WarningLiveActivity()
} contentStates: {
    WarningActivityAttributes.ContentState(status: .active, hintCount: 12)
    WarningActivityAttributes.ContentState(status: .limited, limitation: .approximateLocation, hintCount: 1)
}

extension WarningActivityAttributes {
    static var preview: WarningActivityAttributes {
        let start = Date.now.addingTimeInterval(-1_800)
        return WarningActivityAttributes(
            sessionStartedAt: start,
            sessionEndsAt: start.addingTimeInterval(8 * 60 * 60),
            travelMode: .cycling
        )
    }
}
