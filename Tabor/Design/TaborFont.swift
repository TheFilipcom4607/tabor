import os
import SwiftUI
import UIKit

enum TaborFont {
    private struct GroteskKey: Hashable {
        let size: CGFloat
        let weight: CGFloat
    }

    private static let groteskCache = OSAllocatedUnfairLock<[GroteskKey: Font]>(uncheckedState: [:])

    /// Space Grotesk ships as a variable font (wght 300–700); pin the axis explicitly.
    static func grotesk(_ size: CGFloat, _ weight: CGFloat = 400) -> Font {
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

    static func mono(_ size: CGFloat, _ weight: CGFloat = 400) -> Font {
        let name = switch weight {
        case ..<450: "IBMPlexMono-Regular"
        case ..<550: "IBMPlexMono-Medium"
        case ..<650: "IBMPlexMono-SemiBold"
        default: "IBMPlexMono-Bold"
        }
        return Font.custom(name, fixedSize: size)
    }
}
