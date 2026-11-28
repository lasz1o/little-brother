import SwiftUI

/// Startanimation „Blick“ (Vorschlag S2): Das erste Bild gleicht dem Startbild des Systems (Hintergrund
/// und Logo aus dem Asset-Katalog), dann schaut die Pupille nach links und unten, das Auge blinzelt,
/// der Schriftzug erscheint. Die Kameradaten werden parallel geprüft; die Animation endet erst, wenn
/// sie bereit sind, verlängert den Start aber nicht darüber hinaus. Antippen überspringt sie.
/// Mit „Bewegung reduzieren“ steht das Logo still und der Schriftzug wird eingeblendet.
struct SplashView: View {
    /// Kameradaten geprüft (Phase nicht mehr `.launching`).
    let isReady: Bool
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasStarted = false
    @State private var showsWordmark = false
    @State private var animationDone = false
    /// Spiegel von `isReady` als Zustand: Der laufende Task sieht sonst nur den Wert beim Start.
    @State private var ready = false

    /// Gleiche Kantenlänge wie das Bild `LaunchLogo` (160 pt).
    static let logoSize: CGFloat = 160

    var body: some View {
        ZStack {
            LBColor.launchBackground
                .ignoresSafeArea()
            Color.clear
                .frame(width: Self.logoSize, height: Self.logoSize)
                .keyframeAnimator(initialValue: Gaze(), trigger: hasStarted) { _, gaze in
                    BrandLogo(color: LBColor.launchLogo, pupilOffset: gaze.pupil)
                        .frame(width: Self.logoSize, height: Self.logoSize)
                        .scaleEffect(x: 1, y: gaze.lid, anchor: .center)
                } keyframes: { _ in
                    KeyframeTrack(\.pupil) {
                        LinearKeyframe(.zero, duration: 0.15)
                        SpringKeyframe(CGSize(width: -17, height: 4), duration: 0.28, spring: .snappy)
                        LinearKeyframe(CGSize(width: -17, height: 4), duration: 0.25)
                        SpringKeyframe(CGSize(width: -2, height: 12), duration: 0.28, spring: .snappy)
                        LinearKeyframe(CGSize(width: -2, height: 12), duration: 0.2)
                        SpringKeyframe(.zero, duration: 0.3, spring: .bouncy)
                    }
                    KeyframeTrack(\.lid) {
                        LinearKeyframe(1, duration: 1.5)
                        CubicKeyframe(0.08, duration: 0.1)
                        CubicKeyframe(1, duration: 0.12)
                    }
                }
            VStack(spacing: 6) {
                Text(verbatim: "LittleBrother")
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                Text("Wer schaut hier zu?")
                    .font(.headline)
                    .opacity(0.85)
            }
            .foregroundStyle(LBColor.launchText)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .opacity(showsWordmark ? 1 : 0)
            .offset(y: Self.logoSize / 2 + 64 + (showsWordmark ? 0 : 10))
        }
        .contentShape(.rect)
        .onTapGesture { onFinish() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "LittleBrother"))
        .accessibilityIdentifier("splash")
        .onAppear { ready = isReady }
        .onChange(of: isReady) { _, newValue in
            ready = newValue
            finishIfPossible()
        }
        .task { await run() }
    }

    private func run() async {
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.3)) { showsWordmark = true }
            try? await Task.sleep(for: .seconds(0.9))
        } else {
            hasStarted = true
            try? await Task.sleep(for: .seconds(1.7))
            withAnimation(.easeOut(duration: 0.4)) { showsWordmark = true }
            try? await Task.sleep(for: .seconds(0.9))
        }
        animationDone = true
        finishIfPossible()
    }

    private func finishIfPossible() {
        if animationDone, ready { onFinish() }
    }
}

/// Verlauf der Animation: Pupillenversatz (Einheiten des Logo-Felds) und Lid (vertikale Skalierung).
private struct Gaze {
    var pupil = CGSize.zero
    var lid: CGFloat = 1
}

#Preview {
    SplashView(isReady: true) {}
}
