import SwiftUI

/// Das Auge aus dem App-Icon: Ring mit Pupille oben rechts. Maße aus dem 1024-px-Icon, auf ein Feld
/// von 100 Einheiten umgerechnet (Ring Mitte 50/50, Radius 30,35, Strichstärke 7,3; Pupille 58,4/40,8,
/// Radius 9,2). Das Startbild (`LaunchLogo`) hat dieselbe Geometrie, damit der Übergang nicht springt.
struct BrandLogo: View {
    var color: Color
    /// Verschiebung der Pupille in Einheiten des 100er-Felds (Blick der Startanimation).
    var pupilOffset: CGSize = .zero

    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 100
            let ring = CGRect(x: (50 - 30.35) * unit, y: (50 - 30.35) * unit, width: 60.7 * unit, height: 60.7 * unit)
            context.stroke(Path(ellipseIn: ring), with: .color(color), lineWidth: 7.3 * unit)
            let pupil = CGRect(
                x: (58.4 - 9.2 + pupilOffset.width) * unit,
                y: (40.8 - 9.2 + pupilOffset.height) * unit,
                width: 18.4 * unit,
                height: 18.4 * unit
            )
            context.fill(Path(ellipseIn: pupil), with: .color(color))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

#Preview {
    HStack(spacing: 24) {
        BrandLogo(color: .white)
            .frame(width: 120)
            .padding()
            .background(LBColor.launchBackground, in: .rect(cornerRadius: 28))
        BrandLogo(color: .accentColor)
            .frame(width: 80)
    }
}
