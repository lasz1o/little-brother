import LBAppCore
import LBData
import LBDomain
import SwiftUI

/// Bootstrap → Fehleransicht | Onboarding | Tabs.
struct RootView: View {
    let dependencies: AppDependencies
    @State private var session: AppSession
    /// Startanimation nur beim Kaltstart mit Oberfläche; UI-Tests überspringen sie (`-LBSkipSplash`).
    @State private var showsSplash = !ProcessInfo.processInfo.arguments.contains("-LBSkipSplash")

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        _session = State(initialValue: AppSession(dependencies: dependencies))
    }

    var body: some View {
        ZStack {
            themedContent
            if showsSplash {
                SplashView(isReady: !isLaunching) {
                    withAnimation(.easeInOut(duration: 0.4)) { showsSplash = false }
                }
                .transition(.opacity.combined(with: .scale(scale: 1.04)))
                .zIndex(1)
            }
        }
    }

    private var isLaunching: Bool {
        if case .launching = session.app.phase { true } else { false }
    }

    private var themedContent: some View {
        content
            .labeledContentStyle(.adaptive)
            .adaptiveButtonBorderShape()
            .onOpenURL { dependencies.deepLinks.handle($0) }
            .task { await session.app.start() }
    }

    @ViewBuilder private var content: some View {
        let app = session.app
        switch app.phase {
        case .launching:
            BootstrapView()
                .contentForegroundStyle()
        case .failed(let error):
            LaunchFailureView(error: error, app: app)
                .contentForegroundStyle()
        case .ready:
            if app.hasCompletedOnboarding {
                MainTabView(session: session)
            } else {
                OnboardingView { app.completeOnboarding() }
                    .contentForegroundStyle()
            }
        }
    }
}

extension View {
    /// Das Systemgrau für Abschnittsköpfe, Fußzeilen und Beschreibungen erreicht auf dem
    /// Listenhintergrund nur 3,3:1. Mit ausdrücklichem Vordergrundstil zeichnet SwiftUI sie in der
    /// Primärfarbe; Fußzeilen und Beschreibungen setzen LBColor.secondaryText selbst.
    /// Nur auf Inhalte anwenden, nie über der `TabView`: Dort würde der Stil die Symbole der
    /// Tab-Leiste überfärben (schwarz in beiden Modi statt Systemfarbe bzw. Akzentfarbe).
    func contentForegroundStyle() -> some View {
        foregroundStyle(Color.primary, LBColor.secondaryText)
    }
}

/// Seed-Installation bzw. Packprüfung; wartet nie auf das Netz.
struct BootstrapView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("Kameradaten werden vorbereitet …")
                .font(.headline)
            Text("Das passiert lokal auf diesem iPhone.")
                .font(.subheadline)
                .foregroundStyle(LBColor.secondaryText)
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bootstrap.progress")
    }
}

struct LaunchFailureView: View {
    let error: PackError
    let app: AppModel
    @State private var isConfirmingRebuild = false
    @State private var didCopyDiagnostics = false

    var body: some View {
        ContentUnavailableView {
            Label(PackErrorText.title(for: error), systemImage: "exclamationmark.triangle")
        } description: {
            Text(PackErrorText.message(for: error))
                .foregroundStyle(LBColor.secondaryText)
        } actions: {
            VStack(spacing: 12) {
                Button {
                    Task { await app.retry() }
                } label: {
                    Text("Erneut versuchen").foregroundStyle(LBColor.onAccent).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("launch.retry")

                Button {
                    isConfirmingRebuild = true
                } label: {
                    Text("Daten neu aufbauen").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("launch.rebuild")
                .confirmationDialog("Daten neu aufbauen?", isPresented: $isConfirmingRebuild, titleVisibility: .visible) {
                    Button("Neu aufbauen", role: .destructive) {
                        Task { await app.reinstallSeed() }
                    }
                } message: {
                    Text("Heruntergeladene Kameradaten werden verworfen und der mitgelieferte Datenstand neu eingerichtet. Deine Einstellungen bleiben erhalten.")
                }

                Button {
                    UIPasteboard.general.string = app.diagnosticsReport(
                        appVersion: AppInfo.version,
                        systemVersion: AppInfo.systemVersion
                    )
                    didCopyDiagnostics = true
                } label: {
                    Label(didCopyDiagnostics ? "Diagnose kopiert" : "Diagnose kopieren", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("launch.copyDiagnostics")
                Text("Die Diagnose enthält keine Standortdaten.")
                    .font(.footnote)
                    .foregroundStyle(LBColor.secondaryText)
            }
            .frame(maxWidth: 320)
            .controlSize(.large)
        }
        // `.contain`: Sonst erben alle Knöpfe der Ansicht diese Kennung und verlieren ihre eigene.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launch.failure")
    }
}

#Preview("Start") {
    BootstrapView()
}

#Preview("Startfehler") {
    let defaults = UserDefaults(suiteName: "lb.preview.failure") ?? .standard
    LaunchFailureView(
        error: .hashMismatch,
        app: AppModel(source: .fixture(.fixture(recordCount: 0)), preferences: PreferencesStore(defaults: defaults))
    )
}
