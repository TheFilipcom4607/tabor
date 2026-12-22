import SwiftUI

/// What's new in this version, shown once to people coming from an older one. A new install
/// gets the intro instead, which marks this seen (`OnboardingView.finish`).
enum WhatsNew {
    /// Bump with a release worth a popup, and change the sheet's list to match.
    static let version = "1.10"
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
                Text("What's new in 1.10")
                    .font(TaborFont.grotesk(24, 700))
                    .em(-0.02, size: 24)
                    .foregroundStyle(Palette.ink)

                VStack(alignment: .leading, spacing: 16) {
                    item("bolt.fill", "Fast as heck boiiiii", "Take a photo and the sticker's there.")
                    item("book.fill", "Straight into the book", "Stick it in and the book opens right away.")
                    item("map.fill", "Fresher map", "Vehicles in HUNT are closer to where they really are.")
                    item("camera.fill", "Lighter camera", "It uses less battery, and zooming is smoother.")
                }
                .padding(.top, 20)

                Text("Want to add something to TABOR too? It's on [GitHub](https://github.com/TheFilipcom4607/tabor).")
                    .font(TaborFont.grotesk(13.5))
                    .foregroundStyle(Palette.sub)
                    .tint(Palette.yellow)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 22)
            }
            // Short lines alone would leave the list centred, out of line with the button.
            .frame(maxWidth: .infinity, alignment: .leading)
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
                    .frame(minHeight: 52)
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
