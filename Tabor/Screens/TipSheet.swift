import SwiftUI

/// The ask itself: a short sheet after a catch worth celebrating (`SupportAsk`), or from ME's
/// card. A note from the developer, the three tips, what they pay for and give, and two ways out.
struct TipSheet: View {
    let reason: SupportAsk.Reason
    @Environment(\.dismiss) private var dismiss
    @State private var checkout = TipCheckout()
    @State private var height: CGFloat = 480

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Palette.bg)
                    .frame(width: 40, height: 40)
                    .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Mono(kicker, size: 10, weight: 700, spacing: 0.12, color: Palette.yellow)
                    Text("Hi! 👋")
                        .font(TaborFont.grotesk(22, 700))
                        .em(-0.02, size: 22)
                        .foregroundStyle(Palette.ink)
                }
            }
            // A note from the developer, in their own words, signed like one.
            VStack(alignment: .leading, spacing: 8) {
                Text("TABOR is a free app that doesn't sell your data, spy on you or use your photos to train military drones :) I make it after hours, as a hobby. If you're having fun, I'd really appreciate a tip! If not, that's ok: a review on the App Store helps the app grow too.")
                    .font(TaborFont.grotesk(15))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Mono("— FILIP", size: 10, weight: 600, spacing: 0.12, color: Palette.sub)
            }
            .padding(.top, 14)
            VStack(spacing: 8) {
                TipRows(checkout: checkout, cards: true)
            }
            .padding(.top, 16)
            VStack(alignment: .leading, spacing: 10) {
                fact("server.rack", "About 55 zł a month keeps it running: the server behind HUNT's live map and Apple's developer fee.")
                fact("sparkles", "Any tip puts a heart next to ME, unlocks three extra app icons and a gold rim on the cards you share.")
            }
            .padding(.top, 14)
            HStack(spacing: 8) {
                Button {
                    dismiss()
                } label: {
                    Mono("NOT NOW", size: 11.5, weight: 600, spacing: 0.12, color: Palette.sub)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                }
                Button {
                    // Apple's own write-review page: a tap the user chose, so no custom rating prompt.
                    openURL(URL(string: "https://apps.apple.com/app/id6816408610?action=write-review")!)
                    dismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "star.fill").font(.system(size: 10, weight: .bold))
                        Mono("WRITE A REVIEW", size: 11.5, weight: 600, spacing: 0.12, color: Palette.ink)
                    }
                    .foregroundStyle(Palette.yellow)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Palette.card, in: Capsule())
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 4)
        // As tall as it needs: half a screen in English, a little more in Polish.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .environment(\.colorScheme, .dark)
        .task { await TipJar.shared.load() }
        .tipAlert(checkout) { dismiss() }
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
