import SwiftUI

/// A tier's name in its colour, with its symbol in front when the phone's set to
/// Differentiate Without Color.
struct TierName: View {
    let tier: Tier
    var size: CGFloat = 10
    var spacing: CGFloat = 0.04
    var color: Color? = nil

    @Environment(\.accessibilityDifferentiateWithoutColor) private var marked

    var body: some View {
        let name = Mono(tier.name, size: size, weight: 700, spacing: spacing, color: color ?? tier.bar)
        if marked {
            HStack(spacing: size * 0.4) {
                TierSymbol(tier: tier, size: size * 0.85, color: color ?? tier.bar)
                    .accessibilityHidden(true)
                name.lineLimit(1)
            }
            .fixedSize()
        } else {
            name
        }
    }
}

/// The symbol alone, where there's no room for the name: says the name to VoiceOver.
/// Nothing at all without Differentiate Without Color.
struct TierSymbol: View {
    let tier: Tier
    let size: CGFloat
    let color: Color
    @Environment(\.accessibilityDifferentiateWithoutColor) private var marked

    var body: some View {
        if marked {
            Image(systemName: tier.symbol)
                .font(TaborFont.system(size, 700))
                .foregroundStyle(color)
                .accessibilityLabel(tier.name.sentenceCased)
        }
    }
}

/// A bar or dot in a tier's colour, or with Differentiate Without Color its symbol.
struct TierMark<Plain: View>: View {
    let tier: Tier
    let size: CGFloat
    let color: Color
    @ViewBuilder let plain: Plain
    @Environment(\.accessibilityDifferentiateWithoutColor) private var marked

    var body: some View {
        if marked {
            TierSymbol(tier: tier, size: size, color: color)
                .frame(minWidth: size + 4)
        } else {
            plain
        }
    }
}
