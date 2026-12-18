import SwiftUI

/// What's new in this version, shown once to people coming from an older one. A new install
/// gets the intro instead, which marks this seen (`OnboardingView.finish`).
enum WhatsNew {
    /// Bump with a release worth a popup, and change the sheet's list to match.
    static let version = "1.9"
    private static let key = "whatsNewSeen"

    static var due: Bool { UserDefaults.standard.string(forKey: key) != version }
    static func record() { UserDefaults.standard.set(version, forKey: key) }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 520
    @State private var footerHeight: CGFloat = 84

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("What's new in 1.9")
                    .font(TaborFont.grotesk(24, 700))
                    .em(-0.02, size: 24)
                    .foregroundStyle(Palette.ink)

                VStack(alignment: .leading, spacing: 16) {
                    item("sparkles", "Liquid Glass", "The whole app has a new look.")
                    item("bolt.fill", "Faster and cooler",
                         "I rewrote a big part of the app. It's faster, your phone stays cooler and the battery lasts longer.")
                    item("crop", "Crop", "Shot didn't come out? Tap Crop and move the frame.")
                    item("plus.magnifyingglass", "Zoom", "Slide along the zoom buttons, like in the Camera app.")
                    item("square.stack.3d.down.right.fill", "Rapid fire", "Hold the button to stick each card in.")
                }
                .padding(.top, 20)

                VStack(alignment: .leading, spacing: 6) {
                    Text("A lot of this was made by [Szpieg0](https://github.com/Szpieg0). Thanks!")
                    Text("Want to add something to TABOR too? It's on [GitHub](https://github.com/TheFilipcom4607/tabor).")
                }
                .font(TaborFont.grotesk(13.5))
                .foregroundStyle(Palette.sub)
                .tint(Palette.yellow)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 22)
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, 10)
            .fitScrollWidth()
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height = $0 }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                dismiss()
            } label: {
                Text("Nice")
                    .font(TaborFont.grotesk(16, 700))
                    .foregroundStyle(Palette.bg)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(StickerPressStyle())
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .background(Palette.bg)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { footerHeight = $0 }
        }
        // As tall as it needs, capped so Polish and large Dynamic Type scroll rather than clip.
        .presentationDetents([.height(min(height + footerHeight, Self.screenHeight * 0.88))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .environment(\.colorScheme, .dark)
    }

    @MainActor
    private static var screenHeight: CGFloat {
        UIApplication.shared.connectedScenes.lazy
            .compactMap { $0 as? UIWindowScene }
            .compactMap(\.keyWindow)
            .first?.bounds.height ?? 800
    }

    private func item(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.yellow)
                .frame(width: 34, height: 34)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            // The heading on a line of its own, so a one-line item still fills its icon's height
            // and the gaps between items stay even.
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(TaborFont.grotesk(15, 700))
                    .foregroundStyle(Palette.ink)
                Text(text)
                    .font(TaborFont.grotesk(15))
                    .foregroundStyle(Palette.sub)
                    .lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
