import os
import SwiftUI
import UIKit

enum TaborFont {
    private struct GroteskKey: Hashable {
        let size: CGFloat
        let weight: CGFloat
    }

    private static let groteskCache = OSAllocatedUnfairLock<[GroteskKey: Font]>(uncheckedState: [:])

    /// One of the app's fonts, before it's sized: `.font(_:)` below grows it with the phone's
    /// Text Size. The design's own size is what Text Size gives by default, and never less:
    /// its small print is as small as it gets.
    struct Style: Hashable {
        fileprivate enum Face: Hashable { case grotesk, mono, system }
        fileprivate let face: Face
        let size: CGFloat
        let weight: CGFloat

        fileprivate func font(at size: CGFloat) -> Font {
            switch face {
            case .grotesk: TaborFont.groteskFont(size, weight)
            case .mono: TaborFont.monoFont(size, weight)
            case .system: Font.system(size: size, weight: TaborFont.systemWeight(weight))
            }
        }

        /// The size it was drawn at, whatever the Text Size: for one part of a
        /// joined `Text`, and for the widgets, whose size the Home Screen sets.
        var fixed: Font { font(at: size) }
    }

    static func grotesk(_ size: CGFloat, _ weight: CGFloat = 400) -> Style { Style(face: .grotesk, size: size, weight: weight) }
    static func mono(_ size: CGFloat, _ weight: CGFloat = 400) -> Style { Style(face: .mono, size: size, weight: weight) }
    /// The system font at a size of ours, growing like the rest (`.system(size:)` doesn't).
    static func system(_ size: CGFloat, _ weight: CGFloat = 400) -> Style { Style(face: .system, size: size, weight: weight) }

    /// How much bigger text is at this Text Size: twice at the third accessibility size, as
    /// the App Store's "Larger Text" label asks, and no more, as past that the book's rows no
    /// longer fit a phone. Big text needs less help than small, so headings grow half as much.
    static func scale(_ type: DynamicTypeSize, for size: CGFloat) -> CGFloat {
        let grown: CGFloat = switch type {
        case .xSmall, .small, .medium, .large: 1
        case .xLarge: 1.1
        case .xxLarge: 1.2
        case .xxxLarge: 1.32
        case .accessibility1: 1.5
        case .accessibility2: 1.75
        default: 2
        }
        return size >= 22 ? 1 + (grown - 1) / 2 : grown
    }

    private static func systemWeight(_ w: CGFloat) -> Font.Weight {
        switch w {
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        default: .heavy
        }
    }

    /// Space Grotesk ships as a variable font (wght 300–700); pin the axis explicitly.
    private static func groteskFont(_ size: CGFloat, _ weight: CGFloat) -> Font {
        let key = GroteskKey(size: size, weight: weight)
        if let cached = groteskCache.withLock({ $0[key] }) {
            return cached
        }
        let base = UIFontDescriptor(fontAttributes: [.name: "SpaceGrotesk-Light"])
        let wghtTag = 0x7767_6874 // 'wght'
        let desc = base.addingAttributes([
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtTag: weight],
        ])
        let font = Font(UIFont(descriptor: desc, size: size) as CTFont)
        return groteskCache.withLock { cache in
            if let existing = cache[key] { return existing }
            cache[key] = font
            return font
        }
    }

    private static func monoFont(_ size: CGFloat, _ weight: CGFloat) -> Font {
        let name = switch weight {
        case ..<450: "IBMPlexMono-Regular"
        case ..<550: "IBMPlexMono-Medium"
        case ..<650: "IBMPlexMono-SemiBold"
        default: "IBMPlexMono-Bold"
        }
        return Font.custom(name, fixedSize: size)
    }
}

extension DynamicTypeSize {
    /// Big enough that a row made for the usual size wants another shape.
    var isBig: Bool { self >= .xxLarge }
    /// So big that things side by side go one under the other.
    var isHuge: Bool { self >= .accessibility2 }
}

private struct BigTextLines: ViewModifier {
    let usual: Int
    let big: Int
    @Environment(\.dynamicTypeSize) private var type

    func body(content: Content) -> some View {
        content.lineLimit(type.isBig ? big : usual)
    }
}

extension View {
    /// `lineLimit`, with more lines once the text is big and would be cut short.
    func lines(_ usual: Int = 1, big: Int) -> some View { modifier(BigTextLines(usual: usual, big: big)) }
}

private struct GrowingFont: ViewModifier {
    let style: TaborFont.Style
    @Environment(\.dynamicTypeSize) private var type

    func body(content: Content) -> some View {
        content.font(style.font(at: style.size * TaborFont.scale(type, for: style.size)))
    }
}

extension View {
    func font(_ style: TaborFont.Style) -> some View { modifier(GrowingFont(style: style)) }
}
