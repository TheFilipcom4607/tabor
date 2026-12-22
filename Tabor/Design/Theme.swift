import os
import SwiftUI
import UIKit

/// Colour tokens lifted from the design prototype (Tabor.dc.html).
enum Palette {
    static let bg = Color(hex: 0x0B0C0E)
    static let card = Color(hex: 0x14161A)
    static let chip = Color(hex: 0x16181C)
    static let slot = Color(hex: 0x111317)
    static let track = Color(hex: 0x23262B)
    static let thumb = Color(hex: 0x1B1E23)
    static let mapBg = Color(hex: 0x101317)

    static let ink = Color(hex: 0xF7F5F0)
    static let sub = Color(hex: 0x8A8F98, highContrast: 0xB6BBC3)
    static let dim = Color(hex: 0x71767E, highContrast: 0xACB1B9)
    /// Text on `dim`.
    static let onDim = Color(hex: 0xF7F5F0, highContrast: 0x0B0C0E)
    static let faint = Color(hex: 0x585D65, highContrast: 0x9DA3AB)
    static let ghost = Color(hex: 0x3E444B, highContrast: 0x8C929B)
    static let routeInk = Color(hex: 0xC9CDD3)

    static let yellow = Color(hex: 0xFFCE00)
    static let yellowHover = Color(hex: 0xFFD933)
    static let red = Color(hex: 0xE4002B, highContrast: 0xFF6B7F)
    /// Text on `red`.
    static let onRedWhite = Color(hex: 0xFFFFFF, highContrast: 0x0B0C0E)
    static let onRed = Color(hex: 0xF7F5F0, highContrast: 0x0B0C0E)
    static let green = Color(hex: 0x23E5A0)
    static let greenInk = Color(hex: 0xB9F5DE)
    /// The HUNT tab: a radar sweep.
    static let radar = Color(hex: 0x5CC8FF)
    /// Vintage tier: old brass fittings.
    static let brass = Color(hex: 0xD2A064)
    /// ON TEST: a visitor, not part of the fleet's rarity scale.
    static let violet = Color(hex: 0xB79BFF)
    /// WORKS: hi-vis orange, like the track crews.
    static let hiVis = Color(hex: 0xFF8A3D)

    // Sticker (white die-cut) internals
    static let paper = Color.white
    static let photoWell = Color(hex: 0xE8E4DA)
    static let stickerInk = Color(hex: 0x0B0C0E)
    static let stickerSub = Color(hex: 0x6B7075)
    static let stickerCount = Color(hex: 0x9A9384, highContrast: 0x57523F)
    static let goldInk = Color(hex: 0x8A6A00)
    static let goldWash = Color(hex: 0xFFE896)

    static let hairline = Color(UIColor { UIColor(white: 1, alpha: $0.accessibilityContrast == .high ? 0.4 : 0.07) })
}

extension Locale {
    /// The language the app is showing (English or Polish), for dates and numbers, so a
    /// Polish-region phone running the app in English doesn't get "26 wrz" in an English line.
    static var app: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    }
}

extension String {
    /// Uppercases only the first character and lowercases the rest using `Locale.app`,
    /// avoiding `.capitalized` Title Case bugs on multi-word Polish strings (e.g. `"Nie Masz"`).
    var sentenceCased: String {
        guard let first else { return "" }
        return String(first).uppercased(with: .app) + dropFirst().lowercased(with: .app)
    }
}

/// Thread-safe cached number formatting so views don't allocate a `NumberFormatter` per render.
enum TaborFormat {
    private static let formatterLock = OSAllocatedUnfairLock<NumberFormatter>(uncheckedState: {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        // No-break, so "2 673" never splits across a line end.
        f.groupingSeparator = "\u{00A0}"
        return f
    }())

    /// "2 836" — thin non-breaking grouping matching the design.
    static func grouped(_ value: Int) -> String {
        formatterLock.withLock { f in
            f.string(from: NSNumber(value: value)) ?? String(value)
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// With the phone's Increase Contrast on, the other colour: one that reads at 4.5 : 1 or
    /// better on the app's darkest and lightest cards.
    init(hex: UInt32, highContrast: UInt32) {
        let normal = UIColor(Color(hex: hex)), high = UIColor(Color(hex: highContrast))
        self.init(UIColor { $0.accessibilityContrast == .high ? high : normal })
    }
}

extension Tier {
    /// Its shape, beside or instead of its name wherever the colour alone would tell tiers apart.
    /// Each has its own outline, so they differ small and in grey too.
    var symbol: String {
        switch self {
        case .legendary: "crown.fill"
        case .gold: "medal.fill"
        case .rare: "diamond.fill"
        case .common: "circle.fill"
        case .vintage: "building.columns.fill"
        case .onTest: "flask.fill"
        case .works: "wrench.fill"
        }
    }

    var color: Color {
        switch self {
        case .legendary: Palette.red
        case .gold: Palette.yellow
        case .rare: Palette.green
        case .common: Palette.dim
        case .vintage: Palette.brass
        case .onTest: Palette.violet
        case .works: Palette.hiVis
        }
    }

    /// Progress fill. Common gets a light grey: its label grey barely shows against the track.
    var bar: Color {
        switch self {
        case .legendary: Palette.red
        case .gold: Palette.yellow
        case .rare: Palette.green
        case .common: Palette.sub
        case .vintage: Palette.brass
        case .onTest: Palette.violet
        case .works: Palette.hiVis
        }
    }

    /// On the live map. Common can't borrow the app's yellow there: that's GOLD's colour,
    /// and a dim grey tag would read as "nothing here".
    var mapColor: Color { self == .common ? Palette.routeInk : color }

    /// Text on a `mapColor` fill: dark everywhere except on LEGENDARY's red.
    var onMapColor: Color { self == .legendary ? Palette.onRed : Palette.bg }
}

// MARK: - Type

extension View {
    /// CSS-style `letter-spacing: Nem`.
    func em(_ value: CGFloat, size: CGFloat) -> some View { tracking(value * size) }
}

/// Monospaced caps label — the design's most common text style. Like `Text`, a literal
/// is looked up in the string catalog and a `String` value is shown as it is.
struct Mono: View {
    let text: Text
    var size: CGFloat = 12
    var weight: CGFloat = 400
    var spacing: CGFloat = 0.1
    var color: Color = Palette.dim

    init(_ key: LocalizedStringKey, size: CGFloat = 12, weight: CGFloat = 400, spacing: CGFloat = 0.1, color: Color = Palette.dim) {
        self.init(text: Text(key), size: size, weight: weight, spacing: spacing, color: color)
    }

    // Disfavoured, as on `Text`, so a bare literal picks the localized init above.
    @_disfavoredOverload
    init<S: StringProtocol>(_ string: S, size: CGFloat = 12, weight: CGFloat = 400, spacing: CGFloat = 0.1, color: Color = Palette.dim) {
        self.init(text: Text(string), size: size, weight: weight, spacing: spacing, color: color)
    }

    init(text: Text, size: CGFloat, weight: CGFloat, spacing: CGFloat, color: Color) {
        self.text = text
        self.size = size
        self.weight = weight
        self.spacing = spacing
        self.color = color
    }

    var body: some View {
        text
            .font(TaborFont.mono(size, weight))
            .em(spacing, size: size)
            .foregroundStyle(color)
    }
}
