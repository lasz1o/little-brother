import SwiftUI

/// Drei Seiten: was die App zeigt (und nicht kann), lokale Hinweise, Datenschutz.
/// Fragt bewusst keine Berechtigung an; das passiert erst beim jeweiligen Feature.
struct OnboardingView: View {
    let onFinish: () -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pages: [OnboardingPage] = [
        OnboardingPage(
            symbol: "video",
            showsLogo: true,
            title: "Bekannte Kameras auf einen Blick",
            text: "LittleBrother zeigt stationäre Überwachungskameras in Deutschland, die in OpenStreetMap eingetragen sind – auf der Karte und als Liste.",
            limits: "Die App erkennt keine Kameras selbst. Die Daten sind unvollständig, und ob eine Kamera aufzeichnet, ist nicht bekannt."
        ),
        OnboardingPage(
            symbol: "bell",
            title: "Hinweise unterwegs – auf dem iPhone",
            text: "Auf Wunsch gibt die App Hinweise, wenn du dich einer bekannten Kamera näherst. Die Entscheidung fällt lokal auf diesem iPhone.",
            limits: "Hinweise sind nicht garantiert und können zu spät kommen. Berechtigungen fragt die App erst, wenn du Hinweise einschaltest."
        ),
        OnboardingPage(
            symbol: "lock.shield",
            title: "Kein Konto, kein Tracking",
            text: "Kein Konto, keine Werbung, keine Analyse-Dienste. Dein Standort wird nicht an uns gesendet.",
            limits: "Kartenbild und Ortssuche stammen von Apple. Details findest du jederzeit unter „Mehr › Datenschutz“."
        ),
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    OnboardingPageView(page: pages[index])
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Group {
                if page < pages.count - 1 {
                    Button {
                        withAnimation(reduceMotion ? nil : .default) { page += 1 }
                    } label: {
                        Text("Weiter").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("onboarding.next")
                } else {
                    Button {
                        onFinish()
                    } label: {
                        Text("Los geht’s").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("onboarding.finish")
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }
}

private struct OnboardingPage {
    let symbol: String
    /// Erste Seite: das Auge aus dem App-Icon statt eines Systemsymbols.
    var showsLogo = false
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    let limits: LocalizedStringKey
}

private struct OnboardingPageView: View {
    let page: OnboardingPage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Group {
                    if page.showsLogo {
                        BrandLogo(color: .accentColor)
                            .frame(width: 84, height: 84)
                    } else {
                        Image(systemName: page.symbol)
                            .font(.system(size: 56, weight: .semibold))
                            .foregroundStyle(.tint)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
                .accessibilityHidden(true)
                Text(page.title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(page.text)
                    .font(.body)
                Label {
                    Text(page.limits)
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.callout)
                .foregroundStyle(LBColor.secondaryText)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
        }
    }
}

#Preview {
    OnboardingView {}
}
