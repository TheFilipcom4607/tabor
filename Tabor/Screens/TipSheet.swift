import SwiftUI

/// The ask itself: a short sheet after a catch worth celebrating (`SupportAsk`), or from ME's
/// card. A note from the developer, the three tips, what they pay for and give, and two ways out.
struct TipSheet: View {
    let reason: SupportAsk.Reason
    @Environment(\.dismiss) private var dismiss
    @State private var checkout = TipCheckout()
    @State private var height: CGFloat = 480
    @State private var footerHeight: CGFloat = 68

    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Palette.bg)
                        .frame(width: 42, height: 42)
                        .background(
                            LinearGradient(colors: [Palette.yellowHover, Palette.yellow],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .shadow(color: Palette.yellow.opacity(0.28), radius: 10, y: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Mono(kicker, size: 10, weight: 700, spacing: 0.12, color: Palette.yellow)
                        Text("Hi! 👋")
                            .font(TaborFont.grotesk(22, 700))
                            .em(-0.02, size: 22)
                            .foregroundStyle(Palette.ink)
                    }
                }
                // A note from the developer, in their own words, signed like one.
                VStack(alignment: .leading, spacing: 10) {
                    Text("TABOR is a free app that doesn't sell your data, spy on you or use your photos to train military drones :) I make it after hours, as a hobby. If you're having fun, I'd really appreciate a tip! If not, that's ok: a review on the App Store helps the app grow too.")
                        .font(TaborFont.grotesk(15))
                        .foregroundStyle(Palette.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Mono("— FILIP", size: 10, weight: 600, spacing: 0.12, color: Palette.sub)
                }
                .padding(15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
                .padding(.top, 16)

                VStack(spacing: 8) {
                    TipRows(checkout: checkout, cards: true)
                }
                .padding(.top, 14)

                VStack(alignment: .leading, spacing: 10) {
                    fact("server.rack", "About 55 zł a month keeps it running: the server behind HUNT's live map and Apple's developer fee.")
                    fact("sparkles", "Any tip puts a heart next to ME, unlocks three extra app icons and a gold rim on the cards you share.")
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.slot, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
                .padding(.top, 14)
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, 10)
            .fitScrollWidth()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Text("Not now")
                        .font(.body)
                        .foregroundStyle(Palette.routeInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())

                Button {
                    // Apple's own write-review page: a tap the user chose, so no custom rating prompt.
                    openURL(URL(string: "https://apps.apple.com/app/id6816408610?action=write-review")!)
                    dismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.yellow)
                        Text("Write a review")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .controlGlass(Capsule(), interactive: true)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .background(Palette.bg)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        // As tall as it needs: half a screen in English, a little more in Polish, capped cleanly
        // so Polish copy and large Dynamic Type scroll rather than clip, with actions pinned.
        .presentationDetents([.height(min(height + footerHeight, Self.screenHeight * 0.88))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .environment(\.colorScheme, .dark)
        .task { await TipJar.shared.load() }
        .tipAlert(checkout) { dismiss() }
    }

    @MainActor
    private static var screenHeight: CGFloat {
        UIApplication.shared.connectedScenes.lazy
            .compactMap { $0 as? UIWindowScene }
            .compactMap(\.keyWindow)
            .first?.bounds.height ?? 800
    }

    private func fact(_ icon: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.yellow)
                .frame(width: 16)
            Text(text)
                .font(TaborFont.grotesk(12.5))
                .foregroundStyle(Palette.sub)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var kicker: String {
        switch reason {
        case .firstLegendary: String(localized: "YOUR FIRST LEGENDARY")
        case .newBadge: String(localized: "NEW BADGE")
        case .milestone(let n): String(localized: "\(n) CATCHES")
        case .meCard: String(localized: "ENJOYING TABOR?")
        }
    }
}

/// How many times TABOR has asked, and when it last did (`SupportAsk`'s limits).
enum SupportAsks {
    static let countKey = "supportAsks"
    static let dateKey = "supportAskedAt"

    static var count: Int { UserDefaults.standard.integer(forKey: countKey) }

    @MainActor static var due: Bool {
        let last = UserDefaults.standard.object(forKey: dateKey) as? Double
        return SupportAsk.due(asks: count, lastAsked: last.map(Date.init(timeIntervalSince1970:)), now: Date(),
                              tipped: TipJar.shared.tipped)
    }

    static func record() {
        UserDefaults.standard.set(count + 1, forKey: countKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: dateKey)
    }
}

extension SupportAsk.Reason: Identifiable {
    public var id: String {
        switch self {
        case .firstLegendary: "legendary"
        case .newBadge: "badge"
        case .milestone(let n): "milestone-\(n)"
        case .meCard: "me"
        }
    }
}
