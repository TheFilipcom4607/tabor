import SwiftData
import SwiftUI

/// One card of a burst, handed to its `RevealView`.
struct BurstStep {
    let index: Int
    let count: Int
    /// Every shot of this vehicle, in the order they were taken; the card can switch to any.
    var shots: [CatchDraft] = []
    /// The one it opens on.
    var shown = 0
    /// The catch as it went into the book, or nil when it was skipped.
    let done: (CatchDraft?) -> Void
}

/// A burst's shots, read, grouped and ordered (`BurstQueue.finish`), ready to deal out.
/// Kept as a reference so leaving CATCH mid-burst (widget, Live Activity) resumes on the next
/// card instead of replaying already-saved catches from card 1.
@MainActor @Observable final class BurstCards: Identifiable {
    let id = UUID()
    let cards: [BurstCard]
    var current: [CatchDraft]
    var index = 0
    var stuck: [CatchDraft] = []

    init(cards: [BurstCard]) {
        self.cards = cards
        self.current = cards.map(\.draft)
    }
}

/// Rapid fire's shots (or the Lock Screen camera's) dealt out one card at a time, rarest last,
/// then what the lot added up to.
struct BurstRevealView: View {
    let cards: BurstCards
    var reread: (CatchDraft, Data) async -> CatchDraft
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            if cards.index < cards.current.count {
                RevealView(draft: cards.current[cards.index], reread: reread,
                           step: BurstStep(index: cards.index, count: cards.current.count, shots: shots(cards.index),
                                           shown: cards.cards[cards.index].shown,
                                           done: { [card = cards.index] in next($0, from: card) }))
                    .id(cards.index)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            } else {
                BurstSummary(before: cards.cards.first?.draft.book.stats ?? CollectionStats(sightings: []), stuck: cards.stuck) {
                    router.cards = nil
                    dismiss()
                } openBook: { modelId in
                    router.cards = nil
                    router.openModel(modelId)
                    dismiss()
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            router.revealShown()
            BookQuiet.begin()
        }
        // The summary's up (or the burst was left): what the catches still owe the book goes in.
        .onChange(of: cards.index >= cards.current.count) { _, done in if done { BookQuiet.end() } }
        .onDisappear {
            BookQuiet.end()
            if cards.index >= cards.current.count { router.cards = nil }
            router.revealGone()
        }
    }

    /// The card's other shots count from where the book is now, like the card itself.
    private func shots(_ i: Int) -> [CatchDraft] {
        let card = cards.cards[i]
        guard card.shots.count > 1 else { return [] }
        return card.shots.map { var d = $0; d.book = cards.current[i].book; return d }
    }

    private func next(_ draft: CatchDraft?, from card: Int) {
        // A card moves the burst on once: a late save or a second tap mustn't skip the next one.
        guard card == cards.index, card < cards.current.count else { return }
        // In the book or passed over, and the summary holds the cards long after either.
        for shot in cards.cards[cards.index].shots { shot.file?.discard() }
        if let draft { cards.stuck.append(draft) }
        let n = cards.index + 1
        HangLog.mark("card \(n + 1)")
        guard n < cards.current.count || !cards.stuck.isEmpty else {
            router.cards = nil
            return dismiss()
        }
        // The book moved on with the last card: "NEW MODEL" and "your 3rd" count from where it is now.
        if n < cards.current.count, draft != nil {
            let all = (try? context.fetch(FetchDescriptor<Sighting>())) ?? []
            cards.current[n].book = BookBefore(stats: all.stats, streak: Streak.days(all.map(\.date) + [cards.current[n].date]))
        }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { cards.index = n }
    }
}

/// The end of a burst: how many went in, what was new, and the rarest.
private struct BurstSummary: View {
    let before: CollectionStats
    let stuck: [CatchDraft]
    let done: () -> Void
    let openBook: (String) -> Void
    /// Each catch's sticker, or its photo where none was cut.
    @State private var cards: [(image: UIImage, sticker: Bool, wrapped: Bool)] = []
    @State private var shown = false
    @State private var wide = false
    @State private var tall = false
    @State private var safeTop: CGFloat = 44

    private let catalog = Fleet.catalog

    /// Everything that went in: a tram's second car and other vehicles added from the shot too.
    private var caught: [(number: Int, model: VehicleModel)] {
        stuck.flatMap { d -> [(number: Int, model: VehicleModel)] in
            guard let n = d.number, let model = d.modelId.flatMap(catalog.model(id:)) else { return [] }
            let second = d.partner.flatMap { p in catalog.secondCarModel(p, of: n, model: model).map { (number: p, model: $0) } }
            return [(n, model)] + [second].compactMap { $0 }
                + d.alsoInShot.filter { d.alsoAdded.contains($0.number) }.map { ($0.number, $0.model) }
        }
    }

    var body: some View {
        let caught = caught
        let models = caught.map(\.model)
        let newVehicles = Set(caught.filter { before.vehicle(number: $0.number, modelId: $0.model.id) == nil }
            .map { "\($0.model.id)#\($0.number)" }).count
        let newModels = Set(models.map(\.id).filter { before.ownedCount(modelId: $0) == 0 }).count
        let rarest = models.min { Wanted.huntRank($0.tier) < Wanted.huntRank($1.tier) }
        let glow: Color = stuck.contains { $0.wrap != nil }
            ? Palette.foilInk
            : (rarest?.tier == .common ? Palette.yellow : rarest?.tier.color) ?? Palette.yellow

        VStack(alignment: .leading, spacing: 0) {
            Mono("\(caught.count) CAUGHT", size: 12, weight: 600, spacing: 0.08, color: Palette.yellow)
                .padding(.top, safeTop < 20 ? 24 : 20)
            Text("All in the book")
                .font(TaborFont.grotesk(27, 700))
                .em(-0.03, size: 27)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.top, 7)

            fan(glow: glow)
                .frame(maxWidth: .infinity)
                .frame(height: 250)
                .padding(.top, 12)

            HStack(alignment: .top, spacing: 0) {
                statColumn(
                    label: String(localized: "burst.new", defaultValue: "NEW", comment: "Burst summary tile: vehicles new to the book"),
                    value: "\(newVehicles)",
                    valueColor: newVehicles > 0 ? Palette.yellow : Palette.ink,
                    caption: PluralCaption.vehicles(newVehicles)
                )
                .frame(maxWidth: rarest == nil ? .infinity : (wide || tall ? 130 : 84), alignment: .topLeading)

                columnDivider

                statColumn(
                    label: String(localized: "MODEL"),
                    value: "\(newModels)",
                    valueColor: newModels > 0 ? Palette.green : Palette.ink,
                    caption: PluralCaption.newModels(newModels)
                )
                .frame(maxWidth: rarest == nil ? .infinity : (wide || tall ? 140 : 96), alignment: .topLeading)

                if let rarest {
                    columnDivider

                    statColumn(
                        label: String(localized: "RAREST", comment: "Burst summary tile: the rarest catch"),
                        value: rarest.tier.name,
                        valueColor: rarest.tier == .common ? Palette.ink : rarest.tier.color,
                        valueSize: 16,
                        caption: rarest.name
                    )
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 14)
            .padding(.horizontal, 4)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)

            Spacer(minLength: 16)

            VStack(spacing: 10) {
                Button(action: done) {
                    Text("Done")
                        .font(TaborFont.grotesk(16, 700))
                        .em(-0.01, size: 16)
                        .foregroundStyle(Palette.bg)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(StickerPressStyle())
                if let rarest {
                    Button { openBook(rarest.id) } label: {
                        Text(String(localized: "SEE IT IN THE BOOK").sentenceCased)
                            .font(.body)
                            .foregroundStyle(Palette.routeInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 20)
        }
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 26)
        .wideColumn(wide || tall)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            wide = WideLayout.isWide(size)
            tall = WideLayout.isTall(size)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { safeTop = $0 }
        .task {
            var found: [(UIImage, Bool, Bool)] = []
            for d in stuck.suffix(7) {
                guard !Task.isCancelled else { return }
                let wrapped = d.wrap != nil
                if let png = await d.sticker?.value?.png {
                    guard !Task.isCancelled else { return }
                    let img = await Task.detached(priority: .userInitiated) {
                        UIImage(data: png)?.preparingForDisplay() ?? UIImage(data: png)
                    }.value
                    if let img {
                        found.append((img, true, wrapped))
                        continue
                    }
                }
                if let preview = d.preview { found.append((preview, false, wrapped)) }
            }
            guard !Task.isCancelled else { return }
            cards = found
            Haptics.shared.completed()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.65)) { shown = true }
        }
    }

    private var columnDivider: some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(width: 1)
            .padding(.vertical, 2)
    }

    private func statColumn(label: String, value: String, valueColor: Color, valueSize: CGFloat = 22, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Mono(label, size: 10, weight: 600, spacing: 0.1, color: Palette.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(TaborFont.mono(valueSize, 700))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minHeight: 28, alignment: .leading)
            Text(caption)
                .font(TaborFont.grotesk(11.5))
                .foregroundStyle(Palette.sub)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
    }

    /// The burst's stickers fanned out like a hand of cards, the rarest (dealt last) on top.
    private func fan(glow: Color) -> some View {
        let hand = Array(cards.suffix(7))
        let mid = Double(hand.count - 1) / 2
        let stepX: CGFloat = mid > 0 ? min(26, 49.5 / CGFloat(mid)) : 0
        let stepAngle: Double = mid > 0 ? min(7, 16 / mid) : 0
        return ZStack {
            RadialGradient(colors: [glow.opacity(0.14), .clear], center: .center, startRadius: 10, endRadius: 180)
                .allowsHitTesting(false)
            ForEach(Array(hand.enumerated()), id: \.offset) { i, card in
                let spread = Double(i) - mid
                Group {
                    if card.sticker {
                        Image(uiImage: card.image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 210, maxHeight: 130)
                            .modifier(FoilIf(on: card.wrapped, image: Image(uiImage: card.image), width: 3, animated: false))
                    } else {
                        // No cut-out: the photo as a paper-bordered card, like the reveal shows it.
                        Image(uiImage: card.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 168, height: 115)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(4)
                            .background(
                                card.wrapped
                                    ? AnyShapeStyle(LinearGradient(colors: Palette.foil, startPoint: .topLeading, endPoint: .bottomTrailing))
                                    : AnyShapeStyle(Palette.paper),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                    }
                }
                .shadow(color: .black.opacity(0.5), radius: 10, y: 10)
                .rotationEffect(.degrees(shown ? spread * stepAngle : 0), anchor: .bottom)
                .offset(x: shown ? CGFloat(spread) * stepX : 0, y: shown ? abs(CGFloat(spread)) * 8 : 40)
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.5, dampingFraction: 0.7).delay(0.06 * Double(i)), value: shown)
            }
        }
    }
}
