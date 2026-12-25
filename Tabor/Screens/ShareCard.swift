import CoreImage.CIFilterBuiltins
import SwiftUI

/// The App Store link that rides along with every share, so a friend who sees the card can get
/// the app in one tap. Each kind of card has its own campaign label, so App Store Connect's
/// Campaigns report shows which shares bring installs.
enum ShareInvite {
    case catchCard, badge, stats

    var link: String {
        let label = switch self {
        case .catchCard: "share-catch"
        case .badge: "share-badge"
        case .stats: "share-stats"
        }
        return "https://apps.apple.com/app/tabor/id6816408610?pt=129517810&ct=\(label)&mt=8"
    }

    /// The share's sentence with the link on a line of its own.
    func message(_ text: String) -> String { "\(text)\n\(link)" }
}

/// What goes out when you share a catch: a styled 4:5 card plus a one-line brag.
struct CatchShare {
    let image: UIImage
    let title: String
    let message: String

    /// Renders the card for the sighting a vehicle's page shows: the picked one, else the latest. Main actor: ImageRenderer needs it.
    /// `partner` is a coupled tram's other car, caught with it: "#1282+1281".
    @MainActor
    static func make(number: Int, model: VehicleModel?, sighting: Sighting, sticker: String?, photo: String?,
                     owned: Int, partner: Int? = nil, style: ShareCard.Style = .sticker) -> CatchShare? {
        let card = ShareCard(number: number, model: model, sighting: sighting, sticker: sticker, photo: photo, owned: owned,
                             style: style)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3 // 360×450 pt → 1080×1350 px, Instagram's portrait size.
        guard let image = renderer.uiImage else { return nil }

        let name = model?.name(of: number) ?? String(localized: "vehicle")
        let n = partner.map { "\(number)+\($0)" } ?? FleetNumber.label(number)
        let emoji = model?.kind == .tram ? "🚋" : "🚌"
        let place = sighting.district ?? sighting.street
        let today = Calendar.current.isDateInToday(sighting.date)
        let day = ShareCard.day.string(from: sighting.date)
        // Whole sentences, not glued pieces, so each language can order them its own way.
        let caught = switch (place, today) {
        case (let place?, true): String(localized: "I caught \(name) #\(n) in \(place) today!")
        case (let place?, false): String(localized: "I caught \(name) #\(n) in \(place) on \(day)!")
        case (nil, true): String(localized: "I caught \(name) #\(n) today!")
        case (nil, false): String(localized: "I caught \(name) #\(n) on \(day)!")
        }
        let wrap = sighting.wrap.flatMap(Fleet.catalog.wrap(id:)).map { " " + String(localized: "In its \($0.nameDisplay) wrap ✨") } ?? ""
        return CatchShare(image: image, title: "\(name) #\(n)", message: ShareInvite.catchCard.message("\(caught)\(wrap) \(emoji) — TABOR"))
    }
}

struct ShareCard: View {
    let number: Int
    let model: VehicleModel?
    let sighting: Sighting
    let sticker: String?
    let photo: String?
    let owned: Int
    var style: Style = .sticker

    /// The die-cut sticker, or the whole photo you took (#63), for when the cut went wrong
    /// or the scene is the point.
    enum Style: String, CaseIterable {
        case sticker, photo
    }

    /// The event wrap it was caught in: foil all over the card.
    private var wrap: Wrap? { sighting.wrap.flatMap(Fleet.catalog.wrap(id:)) }

    var body: some View {
        let tier = model?.tier ?? .common
        let wrap = wrap
        let accent = wrap != nil ? Palette.foilInk : tier == .common ? Palette.yellow : tier.color

        VStack(alignment: .leading, spacing: 0) {
            ShareHeader {
                Mono("CAUGHT · \(Self.day.string(from: sighting.date).uppercased())", size: 10, weight: 600,
                     spacing: 0.06, color: accent)
            }

            artwork
                .rotationEffect(.degrees(stickerTilt(number, range: style == .photo ? 2 : 4)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 16)
                .layoutPriority(-1)

            VStack(alignment: .leading, spacing: 6) {
                if let wrap { WrapTag(wrap: wrap, size: 10) }
                Text(model?.name(of: number) ?? String(localized: "Unknown model"))
                    .font(TaborFont.grotesk(28, 700))
                    .em(-0.03, size: 28)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                HStack(spacing: 7) {
                    if let model {
                        Image(systemName: model.kind == .bus ? "bus.fill" : "tram.fill")
                    }
                    if let line = sighting.line?.nonEmpty {
                        Text(line.uppercased()).fixedSize()
                    }
                    Text([sighting.district, sighting.street].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(Palette.routeInk)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if let model {
                        Mono(model.tier.name, size: 11, weight: 700, spacing: 0.06, color: tier.bar)
                            .fixedSize()
                    }
                }
                .font(TaborFont.mono(12, 500))
                .foregroundStyle(Palette.ink)
            }

            Rectangle().fill(Palette.hairline).frame(height: 1)
                .padding(.vertical, 14)

            HStack(spacing: 16) {
                // Nothing to show off when the only one is a number put on the model by hand.
                if let model, owned > 0 {
                    let total = model.countsApart(number) ? model.fleet : model.progressFleet
                    VStack(alignment: .leading, spacing: 8) {
                        (Text("\(owned)").foregroundStyle(Palette.ink)
                            + Text(" / \(total) IN MY BOOK").foregroundStyle(Palette.routeInk))
                            .font(TaborFont.mono(11, 600))
                            .lineLimit(1).minimumScaleFactor(0.75)
                        ProgressBar(fraction: Double(owned) / Double(max(total, 1)), color: accent, height: 5)
                    }
                }
                Spacer(minLength: 0)
                ShareQR()
            }
        }
        .padding(24)
        .frame(width: 360, height: 450)
        .background {
            let glow = wrap != nil ? (color: Palette.foilInk, peak: 0.32) : Self.glow(tier)
            ZStack {
                Palette.bg
                // Bright right behind the sticker, falling off fast, so it reads as light rather
                // than a tinted wash. Fades to the same colour, not to black.
                RadialGradient(stops: [
                    .init(color: glow.color.opacity(glow.peak), location: 0),
                    .init(color: glow.color.opacity(glow.peak * 0.3), location: 0.45),
                    .init(color: glow.color.opacity(0), location: 1),
                ], center: .init(x: 0.5, y: 0.42), startRadius: 8, endRadius: 260)
            }
        }
        .supporterRim()
        .environment(\.colorScheme, .dark)
    }

    /// The light behind the sticker. A faint yellow on near-black turns olive, so COMMON gets a
    /// plain white spotlight and GOLD a warmer amber; the other tiers keep their own colour.
    private static func glow(_ tier: Tier) -> (color: Color, peak: Double) {
        switch tier {
        case .common: (.white, 0.13)
        case .gold: (Color(hex: 0xFFA800), 0.30)
        case .legendary: (tier.color, 0.34)
        case .rare: (tier.color, 0.30)
        case .vintage: (tier.color, 0.32)
        case .onTest: (tier.color, 0.30)
        case .works: (tier.color, 0.30)
        }
    }

    nonisolated private static let pictureSize = 1400

    /// Opens what the card draws off the main thread, which would otherwise do it as the
    /// vehicle's page slides in.
    static func prepare(sticker: String?, photo: String?, style: Style) async {
        await Task.detached(priority: .userInitiated) {
            _ = ShareQR.code
            if let file = style == .sticker ? sticker ?? photo : photo { _ = PhotoStore.thumbnail(file, maxPixel: pictureSize) }
        }.value
    }

    /// The die-cut sticker when there is one; otherwise the whole photo, including upright imports (#68).
    @ViewBuilder private var artwork: some View {
        Group {
            if style == .sticker, let sticker, let img = PhotoStore.thumbnail(sticker, maxPixel: Self.pictureSize) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .modifier(FoilIf(on: wrap != nil, image: Image(uiImage: img), width: 5, animated: false))
            } else if let photo, let img = PhotoStore.thumbnail(photo, maxPixel: Self.pictureSize) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(wrap == nil ? 0 : 4)
                    .background {
                        if wrap != nil {
                            LinearGradient(colors: Palette.foil, startPoint: .topLeading, endPoint: .bottomTrailing)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                    }
            } else {
                Color.clear
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 10, y: 7)
        .overlay(alignment: .bottomLeading) {
            NumberTag(number: number, size: 24) { EmptyView() }
                .offset(x: 4, y: 9)
        }
        .padding(.bottom, 10)
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        return f
    }()
}

// MARK: - Badges

/// What goes out when you share a badge (#65): the medal with the stickers that earned it.
struct BadgeShare {
    let image: UIImage
    let title: String
    let message: String

    /// A vehicle on the card.
    struct Pick {
        let number: Int
        let sticker: String?
        let photo: String?
        let note: String?
    }

    /// Two rows of three; the rest become "+N MORE".
    static let fits = 6

    @MainActor
    static func make(badge: Achievement, sightings: [Sighting]) -> BadgeShare? {
        let picks = picks(for: badge, sightings: sightings)
        let card = BadgeShareCard(badge: badge, picks: picks,
                                  more: badge.proof.isEmpty ? 0 : badge.proof.count - picks.count,
                                  fromBook: badge.proof.isEmpty)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }

        // Whole sentences, and none that say "I earned" (Polish would need a gender for that).
        // Platinum has a sentence of its own: the only medal whose name changes in it (PLATYNĘ).
        let text = badge.tiered && badge.medal == .platinum
            ? String(localized: "I got PLATINUM in the \(badge.title) badge!")
            : badge.tiered
            ? String(localized: "I got \(badge.medal.name) in the \(badge.title) badge!")
            : String(localized: "I got the \(badge.title) badge!")
        return BadgeShare(image: image, title: badge.title, message: ShareInvite.badge.message("\(text) 🏅 — TABOR"))
    }

    /// The badge's own vehicles, rarest first, then newest. Badges that don't list any (counts
    /// like Collector) show the rarest of the whole book instead.
    @MainActor
    static func picks(for badge: Achievement, sightings: [Sighting]) -> [Pick] {
        struct Key: Hashable { let modelId: String; let number: Int }
        var newest: [Key: Date] = [:]
        for s in sightings {
            let k = Key(modelId: s.modelId, number: s.number)
            newest[k] = max(newest[k] ?? .distantPast, s.date)
        }
        let vehicles: [(key: Key, note: String?)] = badge.proof.isEmpty
            ? newest.keys.map { ($0, nil) }
            : badge.proof.map { (Key(modelId: $0.modelId, number: $0.number), $0.note) }
        let catalog = Fleet.catalog
        let rank = { (k: Key) in catalog.model(id: k.modelId).map { Wanted.huntRank($0.tier) } ?? Int.max }
        let ranked = vehicles.sorted { a, b in
            (rank(a.key), newest[b.key] ?? .distantPast) < (rank(b.key), newest[a.key] ?? .distantPast)
        }
        // One of each model before any repeats: six of the same bus make a dull card.
        var models = Set<String>()
        let firsts = ranked.filter { models.insert($0.key.modelId).inserted }
        let first = Set(firsts.map(\.key))
        let sorted = firsts + ranked.filter { !first.contains($0.key) }
        let pictures = VehicleSightings(sightings)
        var picks: [Pick] = []
        for v in sorted where picks.count < fits {
            let sticker = pictures.sticker(number: v.key.number, modelId: v.key.modelId)
            let photo = pictures.photo(number: v.key.number, modelId: v.key.modelId)
            guard sticker != nil || photo != nil else { continue }
            picks.append(Pick(number: v.key.number, sticker: sticker, photo: photo, note: v.note))
        }
        return picks
    }
}

struct BadgeShareCard: View {
    let badge: Achievement
    let picks: [BadgeShare.Pick]
    let more: Int
    let fromBook: Bool

    var body: some View {
        let medal = badge.medal

        VStack(spacing: 0) {
            ShareHeader {
                Mono(badge.kicker, size: 9.5, spacing: 0.14, color: medal.ink)
            }

            Medallion(badge: badge, size: 96, still: true)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
                .padding(.top, 12)
            if badge.tiered {
                LevelPips(badge: badge)
                    .padding(.top, 10)
            }
            Text(badge.title)
                .font(TaborFont.grotesk(24, 700))
                .em(-0.02, size: 24)
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.top, badge.tiered ? 8 : 12)
            Text(badge.reached)
                .font(TaborFont.grotesk(13))
                .foregroundStyle(Palette.sub)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.top, 3)
                .padding(.horizontal, 12)

            Spacer(minLength: 6)
            stickers
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
            Spacer(minLength: 6)

            Rectangle().fill(Palette.hairline).frame(height: 1)
                .padding(.bottom, 12)
            HStack(alignment: .center) {
                if more > 0 {
                    Mono("+\(more) MORE", size: 10, weight: 600, spacing: 0.08, color: medal.ink)
                } else if fromBook && !picks.isEmpty {
                    Mono("FROM MY BOOK", size: 9, spacing: 0.12, color: Palette.sub)
                }
                Spacer()
                ShareQR()
            }
        }
        .padding(24)
        .frame(width: 360, height: 450)
        .background {
            ZStack {
                Palette.bg
                // The medal's own light, behind it.
                RadialGradient(stops: [
                    .init(color: medal.glow.opacity(0.32), location: 0),
                    .init(color: medal.glow.opacity(0.1), location: 0.45),
                    .init(color: medal.glow.opacity(0), location: 1),
                ], center: .init(x: 0.5, y: 0.22), startRadius: 8, endRadius: 280)
            }
        }
        .supporterRim()
        .environment(\.colorScheme, .dark)
    }

    /// Up to two rows of three, a little crooked like they were stuck on by hand. A single row
    /// gets bigger stickers.
    private var stickers: some View {
        let height: CGFloat = picks.count > 3 ? 50 : 76
        let rows = stride(from: 0, to: picks.count, by: 3).map { Array(picks[$0..<min($0 + 3, picks.count)]) }
        return VStack(spacing: 8) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(alignment: .bottom, spacing: 12) {
                    // By position: a bus and a tram can share a number (the twins badge).
                    ForEach(rows[r].indices, id: \.self) { i in
                        let p = rows[r][i]
                        VStack(spacing: 3) {
                            DieCut(number: p.number, sticker: p.sticker, photo: p.photo, height: height,
                                   tagSize: 9.5, maxPixel: 600)
                                .rotationEffect(.degrees(stickerTilt(p.number, range: 5)))
                            if let note = p.note {
                                Mono(note, size: 8, weight: 600, spacing: 0.08, color: badge.medal.ink)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 96)
                    }
                }
            }
        }
    }
}

struct ShareHeader<Label: View>: View {
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: 8) {
            Text("TABOR")
                .font(TaborFont.grotesk(17, 700))
                .em(0.02, size: 17)
                .foregroundStyle(Palette.ink)
            SupporterMark()
            Spacer()
            label()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

/// A QR code on every share card, for when the caption gets dropped (Instagram stories, a
/// forwarded picture). It opens zlaptabor.app/qr, which sends iPhones to the App Store and
/// everyone else to TABOR's page. The short link keeps the code coarse, so a camera reads it
/// off a small card on someone else's screen. More than 26 characters would need a finer grid.
struct ShareQR: View {
    static let link = "https://zlaptabor.app/qr"

    var body: some View {
        HStack(spacing: 9) {
            VStack(alignment: .trailing, spacing: 3) {
                Mono("GET TABOR", size: 9, weight: 700, spacing: 0.12, color: Palette.sub)
                Mono("ZLAPTABOR.APP/QR", size: 8.5, spacing: 0.08, color: Palette.sub)
            }
            if let code = Self.code {
                Image(uiImage: code)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 44, height: 44)
                    .padding(3)
                    .background(.white, in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .fixedSize()
    }

    /// Made once: the link never changes. Scaled up square by square, so the edges stay sharp.
    nonisolated static let code: UIImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let qr = filter.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(qr, from: qr.extent) else { return nil }
        return UIImage(cgImage: image)
    }()
}

/// Supporters' share cards: a gold edge, and ♥ SUPPORTER by the wordmark, a thank-you that
/// travels with what they share.
struct SupporterMark: View {
    var body: some View {
        if TipJar.shared.isSupporter {
            HStack(spacing: 3) {
                Image(systemName: "heart.fill").font(.system(size: 7.5, weight: .bold))
                Mono("SUPPORTER", size: 8.5, weight: 700, spacing: 0.12, color: Palette.yellow)
            }
            .foregroundStyle(Palette.yellow)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Palette.yellow.opacity(0.14), in: Capsule())
            .fixedSize()
        }
    }
}

extension View {
    func supporterRim() -> some View {
        overlay {
            if TipJar.shared.isSupporter {
                Rectangle().strokeBorder(
                    LinearGradient(colors: [Palette.goldWash, Palette.yellow, Palette.brass, Palette.yellow, Palette.goldWash],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 5)
            }
        }
    }
}
