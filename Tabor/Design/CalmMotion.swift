import SwiftUI

extension EnvironmentValues {
    /// The endless decorations (foil, medal sheen, gloss, breathing dots) hold still: to save
    /// power, or because the phone's set to Reduce Motion.
    var stillDecorations: Bool { lowPower || accessibilityReduceMotion }
}

extension View {
    /// With Reduce Motion on, whatever still animates underneath does it as a short, plain
    /// fade-speed change: no bounce, no long glide, no icons hopping. What travels far across
    /// the screen (the reveal, HUNT's map) is dealt with where it's drawn.
    /// Sheets and covers start afresh, so they need it too.
    func calmMotion() -> some View { modifier(CalmMotion()) }
}

private struct CalmMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .transaction { t in
                if reduceMotion, t.animation != nil { t.animation = .easeOut(duration: 0.2) }
            }
            .symbolEffectsRemoved(reduceMotion)
    }
}
