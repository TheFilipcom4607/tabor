import AVFoundation
import MapKit
import SwiftUI

/// First launch: what TABOR is and why you'd play it, then how, each permission asked for
/// right where it says why. The app proper (and its camera) only starts once it's done;
/// people who already have catches never see it.
struct OnboardingView: View {
    let done: () -> Void
    @State private var page: Page = .welcome
    @State private var askedLocation = false
    @State private var wide = false
    @State private var tall = false
    private let location = LocationService.shared

    enum Page: Int, CaseIterable { case welcome, book, rarity, camera, buttons, rapid, crop, hunt, specials, wraps }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Mono("TABOR", size: 12, weight: 600, spacing: 0.3, color: Palette.ink)
                Spacer()
                if page != .wraps {
                    Button {
                        finish()
                    } label: {
                        Text("Skip")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Palette.routeInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .controlGlass(Capsule(), interactive: true)
                            .hitArea(top: 6, bottom: 6, sides: 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .frame(minHeight: 36)

            TabView(selection: $page) {
                WelcomePage().tag(Page.welcome)
                BookPage().tag(Page.book)
                RarityPage().tag(Page.rarity)
                CameraPage().tag(Page.camera)
                ButtonsPage(active: page == .buttons).tag(Page.buttons)
                RapidPage(active: page == .rapid).tag(Page.rapid)
                CropPage(active: page == .crop).tag(Page.crop)
                HuntPage().tag(Page.hunt)
                SpecialsPage(active: page == .specials).tag(Page.specials)
                WrapsPage(active: page == .wraps).tag(Page.wraps)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: page) {
                Haptics.shared.tick()
                // Seen here, CATCH needn't bring it up again.
                if page == .rapid { UserDefaults.standard.set(true, forKey: RapidTip.seenKey) }
            }

            VStack(spacing: 0) {
                dots
                    .padding(.bottom, 22)
                Button(action: primary) {
                    Text(primaryLabel)
                        .font(TaborFont.grotesk(16, 700))
                        .em(-0.01, size: 16)
                        .foregroundStyle(Palette.bg)
                        .lines(big: 2)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 56)
                        .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(StickerPressStyle())
                // Room for "Not now" on the permission pages, so the button doesn't jump.
                Button("Not now") { advance() }
                    .font(.body)
                    .foregroundStyle(Palette.routeInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(RowPressStyle())
                    .opacity(needsPermission ? 1 : 0)
                    .disabled(!needsPermission)
                    .padding(.bottom, 6)
            }
            .padding(.horizontal, 24)
            .wideColumn(wide || tall)
        }
        .background(Palette.bg.ignoresSafeArea())
        .foregroundStyle(Palette.ink)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            wide = WideLayout.isWide(size)
            tall = WideLayout.isTall(size)
        }
        // Location asks asynchronously; go on once the user has answered.
        .onChange(of: location.authorization) { _, status in
            if askedLocation, status != .notDetermined { askedLocation = false; advance() }
        }
    }

    // MARK: - Controls

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(Page.allCases, id: \.self) { p in
                Capsule()
                    .fill(p == page ? Palette.yellow : Palette.ghost)
                    .frame(width: p == page ? 22 : 7, height: 7)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: page)
    }

    /// The permission this page is about hasn't been asked for yet.
    private var needsPermission: Bool {
        switch page {
        case .welcome, .book, .rarity, .specials, .wraps, .buttons, .rapid, .crop: false
        case .camera: AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
        case .hunt: location.authorization == .notDetermined
        }
    }

    private var primaryLabel: String {
        switch page {
        case .welcome: String(localized: "Let's go")
        case .book, .rarity, .buttons, .rapid, .crop, .specials: String(localized: "Next")
        case .camera: needsPermission ? String(localized: "Allow camera") : String(localized: "Next")
        case .hunt: needsPermission ? String(localized: "Allow location") : String(localized: "Next")
        case .wraps: String(localized: "Start catching")
        }
    }

    private func primary() {
        switch page {
        case .welcome, .book, .rarity, .buttons, .rapid, .crop, .specials:
            advance()
        case .camera:
            guard needsPermission else { return advance() }
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                advance()
            }
        case .hunt:
            guard needsPermission else { return advance() }
            askedLocation = true
            location.requestPermission()
        case .wraps:
            finish()
        }
    }

    private func advance() {
        guard let next = Page(rawValue: page.rawValue + 1) else { return finish() }
        withAnimation(.snappy) { page = next }
    }

    private func finish() {
        // Everything in this version's What's New was just shown here.
        WhatsNew.record()
        Haptics.shared.stick()
        done()
    }
}

// MARK: - Pages

/// Art on top, words below: the same shape on every page, so swiping feels steady.
private struct PageLayout<Art: View>: View {
    let kicker: String
    let title: String
    let text: String
    /// False holds the kicker and text back, so a page can reveal its art first.
    var wordsShown = true
    @ViewBuilder var art: () -> Art
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 520
            let titleSize: CGFloat = compact ? 26 : 30
            let bodySize: CGFloat = compact ? 14.5 : 16
            let words = VStack(alignment: .leading, spacing: 0) {
                Mono(kicker, size: 11, weight: 600, spacing: 0.16, color: Palette.yellow)
                    .opacity(wordsShown ? 1 : 0)
                Text(title)
                    .font(TaborFont.grotesk(titleSize, 700))
                    .em(-0.03, size: titleSize)
                    .lines(3, big: 6)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, compact ? 8 : 10)
                Text(text)
                    .font(TaborFont.grotesk(bodySize))
                    .foregroundStyle(Palette.sub)
                    .lineSpacing(3)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, compact ? 8 : 12)
                    .opacity(wordsShown ? 1 : 0)
                    .offset(y: wordsShown ? 0 : 8)
            }
            if type.isBig {
                // Big words take more than the page: they scroll, with the art kept a picture.
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        art()
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .frame(maxWidth: .infinity)
                            .frame(height: geo.size.height * 0.5)
                        words
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 26)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    art()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    words
                }
                .padding(.horizontal, 24)
                .padding(.bottom, compact ? 16 : 26)
            }
        }
    }
}

/// A real sticker slaps down, like a catch landing in the book: the user's own Yutong U12 #1940.
private struct WelcomePage: View {
    @State private var landed = false
    private let total = Fleet.catalog.totalFleet

    var body: some View {
        PageLayout(kicker: String(localized: "A COLLECTING GAME FOR WARSAW"),
                   title: String(localized: "Catch every bus and tram in Warsaw."),
                   text: String(localized: "Snap one and it becomes a sticker in your book. Some models run by the hundred; a few, only a handful. \(total.grouped) vehicles to find.")) {
            ZStack {
                RadialGradient(colors: [Palette.yellow.opacity(landed ? 0.22 : 0), .clear],
                               center: .center, startRadius: 10, endRadius: 190)
                if landed { SparkleBurst(color: Palette.yellow, reach: 0.9) }
                Image("WelcomeSticker")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 300, maxHeight: 300)
                    .shadow(color: .black.opacity(0.55), radius: 14, y: 12)
                    .scaleEffect(landed ? 1 : 1.6)
                    .rotationEffect(.degrees(landed ? 0 : -14))
                    .opacity(landed ? 1 : 0)
            }
        }
        .task {
            guard !landed else { return }
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) { landed = true }
            try? await Task.sleep(for: .milliseconds(120))
            Haptics.shared.stick()
        }
    }
}

/// Why you'd keep going: a few book rows filling up, one per rarity, so "rare" means
/// something before the first catch does.
private struct BookPage: View {
    @State private var filled = false
    @State private var rowsHeight: CGFloat = 316

    /// The biggest regular model in each tier, buses and trams taking turns: real names,
    /// and the fleet sizes that make the rarity obvious (a dozen against hundreds).
    private let rows: [(model: VehicleModel, share: Double)] = {
        let regular = Fleet.catalog.models.filter(\.regular)
        let picks: [(Tier, VehicleKind, Double)] = [(.legendary, .bus, 0.17), (.gold, .tram, 0.4), (.rare, .bus, 0.55), (.common, .tram, 0.72)]
        return picks.compactMap { tier, kind, share in
            let inTier = regular.filter { $0.tier == tier }
            let pick = inTier.filter { $0.kind == kind }.max { $0.fleet < $1.fleet } ?? inTier.max { $0.fleet < $1.fleet }
            return pick.map { ($0, share) }
        }
    }()

    var body: some View {
        PageLayout(kicker: String(localized: "BOOK"),
                   title: String(localized: "Fill the book, model by model."),
                   text: String(localized: "Every model has a page and every vehicle a slot, and badges come along the way. The colours are rarity: more on that next.")) {
            GeometryReader { g in
                let scale = min(1, g.size.height / max(rowsHeight, 1))
                VStack(spacing: 7) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        MiniRow(model: row.model, share: filled ? row.share : 0)
                            .animation(.spring(response: 0.7, dampingFraction: 0.85).delay(Double(i) * 0.12), value: filled)
                    }
                }
                .frame(maxWidth: 320)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                .scaleEffect(scale)
                .frame(width: g.size.width, height: g.size.height)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            filled = true
        }
    }

    /// A slimmer book row matching `DexRow`: name, metadata with rarity, then how much of the model is caught.
    private struct MiniRow: View {
        let model: VehicleModel
        let share: Double

        var body: some View {
            let owned = Int((Double(model.fleet) * share).rounded(.up))
            VStack(alignment: .leading, spacing: 5) {
                Text(model.name)
                    .font(TaborFont.grotesk(15, 650))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                HStack(spacing: 4) {
                    Image(systemName: model.kind == .tram ? "tram.fill" : "bus.fill")
                        .font(.system(size: 10))
                        .accessibilityLabel(model.kind.name)
                    Mono(detail, size: 10, spacing: 0, color: Palette.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    TierName(tier: model.tier, size: 9.5)
                        .fixedSize()
                }
                .foregroundStyle(Palette.sub)
                HStack(spacing: 10) {
                    ProgressBar(fraction: share, color: model.tier.bar, height: 4)
                    OwnedCount(owned: owned, fleet: model.fleet, size: 12)
                        .contentTransition(.numericText())
                        .frame(minWidth: 54, alignment: .trailing)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
        }

        /// "2005—2016 · 9 BATCHES", or the number span for single-batch models.
        private var detail: String {
            let years = model.yearsDisplay ?? model.trialDisplay ?? String(localized: "YEAR ?")
            if model.batches.count > 1 { return String(localized: "\(years) · \(model.batches.count) BATCHES") }
            return "\(years) · \(model.rangeDisplay)"
        }
    }
}

/// Why a model is the rarity it is, since it isn't obvious: it's how many of it there are,
/// not how old or odd it looks. One dot per vehicle at each tier's ceiling, so the gap
/// between a dozen and hundreds is something you see rather than read.
private struct RarityPage: View {
    @State private var shown = false
    private static let perRow = 32
    /// COMMON has no ceiling; three full rows trailing off say "and lots more".
    private static let commonDots = perRow * 3
    private static let ladder: [Tier] = [.legendary, .gold, .rare, .common]

    var body: some View {
        PageLayout(kicker: String(localized: "RARITY"),
                   title: String(localized: "The fewer there are, the rarer."),
                   text: String(localized: "Rarity is how many of a model run in Warsaw, not how old or unusual it is. A legendary has 12 or fewer, so each one is a find.")) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(Self.ladder.enumerated()), id: \.offset) { i, tier in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            TierName(tier: tier, size: 11, spacing: 0.12, color: tier.color)
                            Spacer()
                            Mono(range(i), size: 11, weight: 600, spacing: 0.08, color: Palette.sub)
                        }
                        dots(tier.maxFleet ?? Self.commonDots, color: tier.bar, fades: tier.maxFleet == nil)
                            .opacity(shown ? 1 : 0)
                            .offset(y: shown ? 0 : 6)
                            .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(Double(i) * 0.15), value: shown)
                    }
                }
            }
            .frame(width: 310)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            shown = true
        }
    }

    /// Each tier starts one above the ceiling of the tier before it.
    private func range(_ i: Int) -> String {
        let floor = (i > 0 ? Self.ladder[i - 1].maxFleet! : 0) + 1
        guard let max = Self.ladder[i].maxFleet else { return String(localized: "\(floor) OR MORE") }
        return i == 0 ? String(localized: "\(max) OR FEWER") : "\(floor)–\(max)"
    }

    private func dots(_ count: Int, color: Color, fades: Bool) -> some View {
        let pitch = 310 / CGFloat(Self.perRow)
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(pitch), spacing: 0), count: Self.perRow),
                         alignment: .leading, spacing: 3) {
            ForEach(0..<count, id: \.self) { _ in
                Circle().fill(color).frame(width: pitch - 3, height: pitch - 3)
            }
        }
        .mask {
            if fades {
                LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom)
            } else {
                Color.black
            }
        }
    }
}

/// The last page, a "one more thing": the stock outside the rarity scale. Works cars most of
/// all: most people don't know they exist, and they're off the live map, so without this
/// you'd see one and think it can't be caught. Their book section only opens once you do.
/// The title stands alone for a beat, then a real sticker of each lands, tier by tier, then
/// the words.
private struct SpecialsPage: View {
    let active: Bool
    @State private var stuck = 0
    @State private var told = false

    /// Laid out on a 340 × 290 board, scaled down to whatever room the page leaves.
    private static let board = CGSize(width: 340, height: 290)
    private static let stickers: [(image: String, tier: Tier, width: CGFloat, at: CGPoint, tilt: Double)] = [
        ("IntroStickerVintage", .vintage, 136, CGPoint(x: 84, y: 66), -5),
        ("IntroStickerTest", .onTest, 180, CGPoint(x: 246, y: 66), 5),
        ("IntroStickerWorks", .works, 270, CGPoint(x: 178, y: 200), -2),
    ]

    var body: some View {
        PageLayout(kicker: String(localized: "SPECIALS"),
                   title: String(localized: "One more thing…"),
                   text: String(localized: "Museum buses and trams on summer weekends, buses here on trial, and the tram company's own works cars: measuring, welding and transport cars with no timetable and no spot on the live map. Spot one, catch it. None of them count toward the fleet %."),
                   wordsShown: told) {
            GeometryReader { g in
                let scale = min(1, g.size.width / Self.board.width, g.size.height / Self.board.height)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(Self.stickers.enumerated()), id: \.offset) { i, s in
                        sticker(s.image, tier: s.tier, width: s.width, shown: stuck > i)
                            .rotationEffect(.degrees(s.tilt))
                            .position(s.at)
                    }
                }
                .frame(width: Self.board.width, height: Self.board.height)
                .scaleEffect(scale)
                .frame(width: g.size.width, height: g.size.height)
            }
        }
        // Only once it's the page on screen: a TabView builds its neighbours early.
        .task(id: active) {
            guard active, !told else { return }
            if stuck == 0 {
                try? await Task.sleep(for: .milliseconds(1300))
                guard !Task.isCancelled else { return }
            }
            for i in stuck..<Self.stickers.count {
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) { stuck = i + 1 }
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                Haptics.shared.stick()
                try? await Task.sleep(for: .milliseconds(i == Self.stickers.count - 1 ? 400 : 480))
                guard !Task.isCancelled else { return }
            }
            withAnimation(.easeOut(duration: 0.45)) { told = true }
        }
    }

    /// A sticker slapping down onto the page, its tier on a tag at the corner.
    private func sticker(_ image: String, tier: Tier, width: CGFloat, shown: Bool) -> some View {
        Image(image)
            .resizable()
            .scaledToFit()
            .frame(width: width)
            .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
            .overlay(alignment: .bottomLeading) {
                TierName(tier: tier, size: 10, spacing: 0.12, color: tier.color)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 9)
                    .background(Palette.chip, in: Capsule())
                    .overlay(Capsule().stroke(tier.color.opacity(0.5)))
                    .offset(x: 6, y: 8)
            }
            .scaleEffect(shown ? 1 : 1.6)
            .rotationEffect(.degrees(shown ? 0 : -12))
            .opacity(shown ? 1 : 0)
    }
}

/// The finale: event wraps, the rarest thing in the book. The app's own sticker turns to foil,
/// then a tag for each event slaps down round it, then the words. The sticker is the
/// Christmas tram of 2026, #3193.
private struct WrapsPage: View {
    let active: Bool
    @State private var dressed = false
    @State private var stuck = 0
    @State private var told = false

    private static let board = CGSize(width: 340, height: 290)
    /// One tag per event, as the fleet file names them, placed round the sticker.
    private static let tags: [(event: String, at: CGPoint, tilt: Double)] = [
        ("christmas", CGPoint(x: 92, y: 34), -8),
        ("valentines", CGPoint(x: 262, y: 52), 6),
        ("summer", CGPoint(x: 64, y: 246), 5),
        ("chopin", CGPoint(x: 250, y: 238), -6),
        ("halloween", CGPoint(x: 170, y: 276), 2),
    ]

    var body: some View {
        PageLayout(kicker: String(localized: "EVENT WRAPS"),
                   title: String(localized: "And a few weeks a year, dressed up."),
                   text: String(localized: "For Christmas, Valentine's or the summer holidays, a bus or tram gets a wrap of its own. Catch it in the wrap and it goes in your book as a separate edition, in foil. The wrap has to be in your photo; HUNT tells you when one is out."),
                   wordsShown: told) {
            GeometryReader { g in
                let scale = min(1, g.size.width / Self.board.width, g.size.height / Self.board.height)
                ZStack(alignment: .topLeading) {
                    Image("IntroStickerWrap")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 290)
                        .modifier(FoilIf(on: dressed, image: Image("IntroStickerWrap"), width: 6, animated: true))
                        .environment(\.tabActive, active)
                        .shadow(color: Palette.foilInk.opacity(dressed ? 0.45 : 0), radius: 18)
                        .scaleEffect(dressed ? 1.04 : 1)
                        .overlay { if dressed { SparkleBurst(color: Palette.foilInk, colors: Palette.foil, reach: 0.8) } }
                        .position(x: Self.board.width / 2, y: Self.board.height / 2 - 6)
                    ForEach(Array(Self.tags.enumerated()), id: \.offset) { i, t in
                        tag(t.event)
                            .rotationEffect(.degrees(t.tilt))
                            .scaleEffect(stuck > i ? 1 : 1.7)
                            .opacity(stuck > i ? 1 : 0)
                            .position(t.at)
                    }
                }
                .frame(width: Self.board.width, height: Self.board.height)
                .scaleEffect(scale)
                .frame(width: g.size.width, height: g.size.height)
            }
        }
        // Only once it's the page on screen: a TabView builds its neighbours early.
        .task(id: active) {
            guard active, !told else { return }
            if !dressed {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                Haptics.shared.wrapReveal()
                try? await Task.sleep(for: .seconds(Haptics.wrapBuild + 0.1))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.5)) { dressed = true }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
            }
            for i in stuck..<Self.tags.count {
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { stuck = i + 1 }
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                Haptics.shared.tick()
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
            }
            withAnimation(.easeOut(duration: 0.45)) { told = true }
        }
    }

    /// The event's name on foil, like a caught wrap's tag.
    private func tag(_ event: String) -> some View {
        WrapTag(wrap: Wrap(id: event, kind: .bus, number: 0, from: "", to: "", name: Wrap.eventName(event), event: event),
                size: 11)
            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
    }
}

/// A real photo of a whole bus framed in the brackets, with the number on its front picked
/// out: the vehicle is what becomes the sticker, the number only has to be in the shot.
/// The line number on its display is marked too, because that's the one people read first.
private struct CameraPage: View {
    @State private var found = false
    /// Where "1058" and the line "107" sit in the photo (the user's own catch of the Urbino),
    /// as fractions of the image.
    private static let number = CGRect(x: 0.334, y: 0.652, width: 0.062, height: 0.058)
    private static let line = CGRect(x: 0.180, y: 0.356, width: 0.039, height: 0.068)

    var body: some View {
        PageLayout(kicker: String(localized: "CATCH"),
                   title: String(localized: "Get the whole bus in the shot."),
                   text: String(localized: "Front, side or back, with its fleet number in view: the number painted on the vehicle, not the line number. TABOR finds it, knows the model and cuts the vehicle out as your sticker. The rarer it is, the bigger the reveal.")) {
            VStack(spacing: 14) {
                Color.clear
                    .aspectRatio(320 / 200, contentMode: .fit)
                    .frame(maxWidth: 320, maxHeight: 200)
                    .overlay {
                        ZStack {
                            Image("ViewfinderBus")
                                .resizable()
                                .scaledToFill()
                            GeometryReader { g in
                                mark(Self.line, in: g.size, color: .white.opacity(0.75), label: String(localized: "LINE"), above: true)
                                    .opacity(found ? 1 : 0)
                                mark(Self.number, in: g.size, color: Palette.green, label: String(localized: "FLEET NO."), above: false)
                                    .scaleEffect(found ? 1 : 2.2)
                                    .opacity(found ? 1 : 0)
                            }
                            ViewfinderBrackets()
                                .padding(12)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                HStack(spacing: 7) {
                    Circle().fill(Palette.green).frame(width: 6, height: 6)
                    Mono("1058 · SOLARIS URBINO 10", size: 11, weight: 600, spacing: 0.1, color: Palette.ink)
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 14)
                .controlGlass(Capsule())
                .opacity(found ? 1 : 0.35)
            }
        }
        .task {
            // Framed, then a beat later the number is picked out, as the shot's read does.
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { found = true }
        }
    }

    /// A box around a spot in the photo, with a small label just outside it.
    private func mark(_ r: CGRect, in size: CGSize, color: Color, label: String, above: Bool) -> some View {
        let box = CGRect(x: size.width * r.minX, y: size.height * r.minY, width: size.width * r.width, height: size.height * r.height)
        return ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(color, lineWidth: 2.5)
                .shadow(color: color.opacity(0.8), radius: 4)
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
            Mono(label, size: 8.5, weight: 700, spacing: 0.1, color: .black)
                .fixedSize()
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .background(color, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .position(x: box.midX, y: above ? box.minY - 10 : box.maxY + 10)
        }
    }
}

/// The hardware shutter: the phone held sideways, as you'd hold it for a bus, its shutter
/// buttons pressed one at a time (one lights up, the photo flashes) so it reads as either
/// button, not both. Camera Control only on phones that have it (iPhone 16 and later, not
/// the 16e), which the capture session knows without a list of models.
private struct ButtonsPage: View {
    let active: Bool
    private enum Press { case none, volumeUp, volumeDown, control }
    private static let hasCameraControl = AVCaptureSession().supportsControls
    @State private var press = Press.none

    /// The phone in the art's points. Held with Camera Control on top, so the volume
    /// buttons end up on the bottom edge and the Dynamic Island on the left.
    private static let size = CGSize(width: 340, height: 230)
    private static let phone = CGRect(x: 40, y: 52, width: 260, height: 126)

    var body: some View {
        PageLayout(kicker: String(localized: "SHUTTER"),
                   title: String(localized: "Press a button, catch the bus."),
                   text: Self.hasCameraControl
                       ? String(localized: "Click Camera Control or either volume button to take the shot: quicker than finding the shutter as a bus pulls away. Slide along Camera Control to zoom.")
                       : String(localized: "Press either volume button to take the shot: quicker than finding the shutter as a bus pulls away.")) {
            GeometryReader { g in
                let scale = min(1, g.size.width / Self.size.width, g.size.height / Self.size.height)
                let r = Self.phone
                ZStack {
                    // Where they sit along an iPhone 16 Pro, from the Dynamic Island end. Bottom
                    // edge: Action button, volume up, volume down; top edge: the side button
                    // across from the volume buttons, then Camera Control.
                    key(x: r.minX + 0.22 * r.width, length: 12, top: false, shutter: false, pressed: false)
                    key(x: r.minX + 0.32 * r.width, length: 22, top: false, shutter: true, pressed: press == .volumeUp)
                    key(x: r.minX + 0.43 * r.width, length: 22, top: false, shutter: true, pressed: press == .volumeDown)
                    label(String(localized: "VOLUME"), x: r.minX + 0.375 * r.width, top: false,
                          pressed: press == .volumeUp || press == .volumeDown)
                    key(x: r.minX + 0.375 * r.width, length: 32, top: true, shutter: false, pressed: false)
                    if Self.hasCameraControl {
                        key(x: r.minX + 0.66 * r.width, length: 24, top: true, shutter: true, pressed: press == .control)
                        label(String(localized: "CAMERA CONTROL"), x: r.minX + 0.66 * r.width, top: true, pressed: press == .control)
                    }
                    phone
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                }
                .frame(width: Self.size.width, height: Self.size.height)
                .scaleEffect(scale)
                .frame(width: g.size.width, height: g.size.height)
            }
        }
        // Only once it's the page on screen: a TabView builds its neighbours early.
        .task(id: active) {
            guard active else {
                press = .none
                return
            }
            // One button per shot, each in turn, slowly enough to read, for as long as the
            // page is up.
            while !Task.isCancelled {
                for p in Self.hasCameraControl ? [Press.volumeUp, .control, .volumeDown] : [.volumeUp, .volumeDown] {
                    guard !Task.isCancelled else { return }
                    try? await Task.sleep(for: .milliseconds(1200))
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(response: 0.15, dampingFraction: 0.6)) { press = p }
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.35)) { press = .none }
                }
            }
        }
    }

    /// The welcome sticker in the viewfinder; each shot flashes the screen and bumps the
    /// sticker, like a catch landing.
    private var phone: some View {
        let body = RoundedRectangle(cornerRadius: 30, style: .continuous)
        let screen = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let shot = press != .none
        return ZStack {
            body.fill(Palette.card)
                .overlay(body.stroke(Color.white.opacity(0.14), lineWidth: 1.5))
            ZStack {
                RadialGradient(colors: [Palette.yellow.opacity(0.16), .clear], center: .center, startRadius: 4, endRadius: 120)
                Image("WelcomeSticker")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 92, height: 92)
                    .rotationEffect(.degrees(shot ? 4 : -6))
                    .scaleEffect(shot ? 1.08 : 1)
                Brackets()
                    .stroke(Palette.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(width: 128, height: 104)
                // The Dynamic Island, on the left with the phone on its side.
                Capsule().fill(Color.white.opacity(0.08))
                    .frame(width: 9, height: 30)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                Color.white.opacity(shot ? 0.55 : 0)
            }
            .background(Palette.bg)
            .clipShape(screen)
            .padding(6)
        }
    }

    /// A button on the phone's top or bottom edge. Only the one being pressed lights up and
    /// sinks in, so it reads as "either of these", never "both".
    private func key(x: CGFloat, length: CGFloat, top: Bool, shutter: Bool, pressed: Bool) -> some View {
        let r = Self.phone
        let edge = top ? r.minY - 1.5 : r.maxY + 1.5
        return Capsule()
            .fill(pressed ? Palette.yellow : shutter ? Palette.sub.opacity(0.7) : Palette.ghost)
            .frame(width: length, height: 3)
            .shadow(color: Palette.yellow.opacity(pressed ? 0.8 : 0), radius: 6)
            .position(x: x, y: edge + (pressed ? (top ? 1.5 : -1.5) : 0))
    }

    /// The button's name, lit while it's the one being pressed.
    private func label(_ text: String, x: CGFloat, top: Bool, pressed: Bool) -> some View {
        let r = Self.phone
        return Mono(text, size: 10, weight: 700, spacing: 0.12, color: pressed ? Palette.bg : Palette.dim)
            .fixedSize()
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(pressed ? Palette.yellow : Color.clear, in: Capsule())
            .position(x: x, y: top ? r.minY - 20 : r.maxY + 20)
    }
}

/// Rapid fire and the Lock Screen camera, in the intro.
private struct RapidPage: View {
    let active: Bool

    var body: some View {
        PageLayout(kicker: RapidTip.kicker, title: RapidTip.title, text: RapidTip.text) {
            RapidArt(active: active)
        }
    }
}

/// A shot that cut the bus in half, CROP's frame sliding over the whole photo until it's all
/// in, and the sticker that comes out of it: the user's own catch of #9046 and its own cut.
/// Szpieg0 made the movable frame (#145): his thanks sit under it.
private struct CropPage: View {
    let active: Bool
    @State private var moved = false
    @State private var cut = false
    /// Where the frame starts (the back half of the bus) and ends (the whole bus), as
    /// fractions of the photo.
    private static let missed = CGRect(x: 0.48, y: 0.17, width: 0.50, height: 0.68)
    private static let whole = CGRect(x: 0.10, y: 0.17, width: 0.70, height: 0.68)

    var body: some View {
        PageLayout(kicker: String(localized: "CROP"),
                   title: String(localized: "Shot didn't come out?"),
                   text: String(localized: "It might still be saved. Tap Crop to cut it down or move the frame.")) {
            VStack(spacing: 14) {
                Color.clear
                    .aspectRatio(320 / 200, contentMode: .fit)
                    .frame(maxWidth: 320, maxHeight: 200)
                    .overlay {
                        GeometryReader { g in
                            let r = moved ? Self.whole : Self.missed
                            let box = CGRect(x: g.size.width * r.minX, y: g.size.height * r.minY,
                                             width: g.size.width * r.width, height: g.size.height * r.height)
                            ZStack {
                                Image("IntroCropBus")
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: g.size.width, height: g.size.height)
                                // Outside the frame dims, as in CROP; once cut, all of it.
                                Color.black.opacity(cut ? 0.7 : 0.55)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .frame(width: box.width, height: box.height)
                                            .position(x: box.midX, y: box.midY)
                                            .blendMode(.destinationOut)
                                    }
                                    .compositingGroup()
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Palette.yellow, lineWidth: 2.5)
                                    .frame(width: box.width, height: box.height)
                                    .position(x: box.midX, y: box.midY)
                                    .opacity(cut ? 0 : 1)
                                // The sticker the new frame gives, slapped down like a reveal.
                                Image("IntroCropSticker")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: g.size.width * 0.86)
                                    .position(x: g.size.width / 2, y: g.size.height / 2)
                                    .scaleEffect(cut ? 1 : 1.5)
                                    .rotationEffect(.degrees(cut ? -3 : -14))
                                    .opacity(cut ? 1 : 0)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                Text("Thanks to [Szpieg0](https://github.com/Szpieg0) for the PR!")
                    .font(TaborFont.grotesk(13))
                    .foregroundStyle(Palette.sub)
                    .tint(Palette.yellow)
            }
        }
        .task(id: active) {
            guard active, !moved else { return }
            // Long enough on the bad crop to see what's wrong with it, then a slow slide.
            try? await Task.sleep(for: .milliseconds(1150))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.9)) { moved = true }
            try? await Task.sleep(for: .milliseconds(1300))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) { cut = true }
            try? await Task.sleep(for: .milliseconds(120))
            Haptics.shared.stick()
        }
    }
}

/// Camera-style corner brackets.
private struct Brackets: Shape {
    func path(in r: CGRect) -> Path {
        let l: CGFloat = 26
        var p = Path()
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1, 1), (r.minX, r.maxY, 1, -1), (r.maxX, r.maxY, -1, -1)] {
            p.move(to: CGPoint(x: x, y: y + dy * l))
            p.addLine(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + dx * l, y: y))
        }
        return p
    }
}

/// A frozen HUNT around Rondo Dmowskiego: what the live feed really showed there at 11:27 on
/// 14 Oct 2026, each vehicle put on its line's route shape (as HUNT does), so none sits in a
/// building. It's a picture, not a map to use, so it doesn't take touches (and the page still
/// swipes over it).
private struct HuntPage: View {
    private struct MockPin: Identifiable {
        let id: Int
        let tier: Tier
        let line: String
        let tram: Bool
        let arrow: String
        let filled: Bool
        let at: CLLocationCoordinate2D
    }

    /// Rondo Dmowskiego, where Marszałkowska crosses Aleje Jerozolimskie.
    private static let here = CLLocationCoordinate2D(latitude: 52.2302, longitude: 21.0117)
    /// A little north-east of you, where the vehicles are.
    private static let camera = MapCameraPosition.region(
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 52.2312, longitude: 21.01258),
                           latitudinalMeters: 1100, longitudinalMeters: 1100))

    // Commons outlined, as for a model already in the book.
    private let pins = [
        // #1058 Solaris Urbino 10
        MockPin(id: 0, tier: .gold, line: "107", tram: false, arrow: "arrow.up", filled: true,
                at: CLLocationCoordinate2D(latitude: 52.234471, longitude: 21.013760)),
        // #2060 Konstal 105N2k
        MockPin(id: 1, tier: .gold, line: "24", tram: true, arrow: "arrow.up.right", filled: true,
                at: CLLocationCoordinate2D(latitude: 52.230855, longitude: 21.015986)),
        // #7313 Solbus Solcity 18
        MockPin(id: 2, tier: .rare, line: "525", tram: false, arrow: "arrow.up", filled: true,
                at: CLLocationCoordinate2D(latitude: 52.228402, longitude: 21.012374)),
        // #3623 Pesa 128N Jazz Duo
        MockPin(id: 3, tier: .rare, line: "4", tram: true, arrow: "arrow.down.right", filled: true,
                at: CLLocationCoordinate2D(latitude: 52.227113, longitude: 21.013090)),
        // #1368 Konstal 105Na
        MockPin(id: 4, tier: .common, line: "22", tram: true, arrow: "arrow.right", filled: false,
                at: CLLocationCoordinate2D(latitude: 52.229252, longitude: 21.008547)),
        // #5871 Solaris Urbino 18 electric
        MockPin(id: 5, tier: .common, line: "503", tram: false, arrow: "arrow.down.right", filled: false,
                at: CLLocationCoordinate2D(latitude: 52.232294, longitude: 21.019999)),
    ]

    var body: some View {
        PageLayout(kicker: String(localized: "HUNT"),
                   title: String(localized: "See what you haven't caught, live."),
                   text: String(localized: "HUNT maps every bus and tram running near you that isn't in your book yet, and which way it's going. Location is only used while TABOR is open.")) {
            Map(initialPosition: Self.camera, interactionModes: []) {
                // HUNT's own dot for you.
                Annotation("", coordinate: Self.here) {
                    ZStack {
                        Circle().fill(.white).frame(width: 20, height: 20)
                            .shadow(color: .black.opacity(0.35), radius: 3)
                        Circle().fill(Color(uiColor: .systemBlue)).frame(width: 14, height: 14)
                    }
                }
                .annotationTitles(.hidden)
                ForEach(pins) { p in
                    Annotation("", coordinate: p.at, anchor: .bottom) { tag(p) }
                        .annotationTitles(.hidden)
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
            .mapControls {}
            .environment(\.colorScheme, .dark)
            // Shown before the tiles load, or if they can't.
            .background(Palette.mapBg)
            .allowsHitTesting(false)
            .frame(maxWidth: 360, maxHeight: 280)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Palette.hairline))
        }
    }

    /// HUNT's own pin: filled for a model new to you, outlined for one you have.
    private func tag(_ p: MockPin) -> some View {
        let color = p.tier.mapColor
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: p.tram ? "tram.fill" : "bus.fill")
                    .font(.system(size: 9.5, weight: .bold))
                Text(p.line)
                    .font(TaborFont.mono(12.5, 700))
                Image(systemName: p.arrow)
                    .font(.system(size: 10, weight: .heavy))
            }
            .foregroundStyle(p.filled ? p.tier.onMapColor : color)
            .padding(.vertical, 4)
            .padding(.horizontal, 7)
            .background(p.filled ? color : Palette.bg.opacity(0.88), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(p.filled ? Palette.bg.opacity(0.6) : color, lineWidth: 1.5))
            Triangle()
                .fill(color)
                .frame(width: 9, height: 5)
        }
    }
}
