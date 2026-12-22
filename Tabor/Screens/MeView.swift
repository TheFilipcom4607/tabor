import MapKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct MeView: View, Equatable {
    /// Nothing is handed in from outside: see `HuntView`'s. Without it every pass of
    /// `RootView` ran this body behind the tab on screen.
    nonisolated static func == (a: MeView, b: MeView) -> Bool { true }

    @Query(sort: \Sighting.date, order: .reverse) private var queried: [Sighting]
    /// The book as the page shows it. Behind another tab that's the book as ME last saw it,
    /// the very same array: a save there still runs this body (the query is here), but the
    /// shelf, the log and the map are handed what they already have, and stay as they are.
    /// Unless a catch was deleted meanwhile: one that's gone can't be read any more.
    private var sightings: [Sighting] {
        if onScreen {
            if !figures.matchesBook(queriedCount: queried.count) { figures.book = queried }
            return figures.book
        }
        if !figures.matchesBook(queriedCount: queried.count),
           figures.book.contains(where: { $0.isDeleted || $0.modelContext == nil }) {
            figures.book = queried
        }
        return figures.book
    }
    @Environment(Router.self) private var router
    @Environment(\.wide) private var wide
    /// ME is the tab on screen. From the environment rather than the router's tab: reading
    /// that here worked the whole page out again on every switch between any two tabs.
    @Environment(\.tabActive) private var onScreen
    /// The page's figures, kept until the book changes (see `MeFigures`).
    @State private var figures = MeFigures()
    @State private var showSettings = false
    @State private var showMap = false
    @State private var showStats = false
    @State private var showWidgetHowTo = false
    @AppStorage(WidgetTip.seenKey) private var widgetTipSeen = false
    @AppStorage(SupportTip.seenKey) private var supportTipSeen = false
    private let catalog = Fleet.catalog

    var body: some View {
        // Behind another tab the page isn't looked at: a save there (a catch has a few) keeps
        // the last figures, and the pass that brings ME back on screen catches up — unless a
        // catch was deleted meanwhile, in which case rebuild so nothing touches a deleted model.
        let currentSightings = sightings
        let now: MeFigures.Figures = if figures.matchesCurrent(queriedCount: currentSightings.count) {
            figures.last
        } else {
            (onScreen || figures.builtFromDeleted) ? figures.of(currentSightings, catalog: catalog) : figures.last
        }
        let supporter = TipJar.shared.isSupporter
        let tipped = TipJar.shared.tipped
        let asks = SupportAsks.count

        MeScrollContent(
            version: now.version,
            wide: wide,
            isSupporter: supporter,
            widgetTipSeen: widgetTipSeen,
            supportTipSeen: supportTipSeen,
            tipped: tipped,
            supportAsks: asks,
            figures: now,
            sightings: currentSightings,
            catalog: catalog,
            onOpenSettings: { showSettings = true },
            onOpenStats: { showStats = true },
            onOpenMap: { showMap = true },
            onOpenWidgetHowTo: {
                showWidgetHowTo = true
                widgetTipSeen = true
            },
            onDismissWidgetTip: {
                withAnimation(.snappy) { widgetTipSeen = true }
            },
            onOpenSupport: {
                SupportAsks.record()
                router.supportSheet = .meCard
                supportTipSeen = true
            },
            onDismissSupportTip: {
                withAnimation(.snappy) { supportTipSeen = true }
            }
        )
        .equatable()
        .taborScreen()
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .sheet(isPresented: $showWidgetHowTo) { WidgetHowTo() }
        .sheet(isPresented: $showStats) {
            StatsSheet(sightings: sightings) { route in
                showStats = false
                switch route {
                case .model(let id): router.openModel(id)
                case .vehicle(let modelId, let number): router.openVehicle(modelId: modelId, number: number)
                }
            }
        }
        // Every time ME comes up, not once: the tab stays alive behind the others.
        .task(id: onScreen) {
            guard onScreen else { return }
            if !widgetTipSeen, await WidgetTip.anyInstalled() { widgetTipSeen = true }
        }
        .fullScreenCover(isPresented: $showMap) {
            ZStack(alignment: .topLeading) {
                SpotMap(sightings: sightings) { s in
                    showMap = false
                    router.openVehicle(modelId: s.modelId, number: s.number)
                }
                Button {
                    showMap = false
                } label: {
                    Image(systemName: "xmark")
                        .font(TaborFont.system(14, 700))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 36, height: 36)
                        .controlGlass(Circle(), interactive: true)
                        .hitArea(top: 4, bottom: 4, sides: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .padding(.leading, 18)
                .padding(.top, 8)
            }
            .windowControlsClearance()
            .preferredColorScheme(.dark)
        }
    }
}

/// Isolated `Equatable` scroll content for ME so switching tabs away from or back to ME with no
/// new catches skips the whole scroll tree (`MedalSheen` pauses on its own via `\.tabActive`).
/// Uses `LazyVStack` directly inside `ScrollView` so below-the-fold sections (`CatchLogSection`
/// thumbnails and `SpotSnapshot`'s `MKMapSnapshotter`) stay off the first-open critical path.
private struct MeScrollContent: View, Equatable {
    nonisolated static func == (a: MeScrollContent, b: MeScrollContent) -> Bool {
        a.version == b.version
            && a.wide == b.wide
            && a.isSupporter == b.isSupporter
            && a.widgetTipSeen == b.widgetTipSeen
            && a.supportTipSeen == b.supportTipSeen
            && a.tipped == b.tipped
            && a.supportAsks == b.supportAsks
    }

    let version: Int
    let wide: Bool
    let isSupporter: Bool
    let widgetTipSeen: Bool
    let supportTipSeen: Bool
    let tipped: Bool
    let supportAsks: Int
    let figures: MeFigures.Figures
    let sightings: [Sighting]
    let catalog: FleetCatalog
    let onOpenSettings: () -> Void
    let onOpenStats: () -> Void
    let onOpenMap: () -> Void
    let onOpenWidgetHowTo: () -> Void
    let onDismissWidgetTip: () -> Void
    let onOpenSupport: () -> Void
    let onDismissSupportTip: () -> Void
    @State private var scrollWidth: CGFloat?

    var body: some View {
        let stats = figures.stats
        let trophies = figures.trophies
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                TopBar {
                    HStack(spacing: 8) {
                        Mono("ME", size: 12, spacing: 0.16)
                        if isSupporter {
                            HStack(spacing: 4) {
                                Image(systemName: "heart.fill").font(TaborFont.system(8, 700))
                                Mono("SUPPORTER", size: 9.5, weight: 700, spacing: 0.12, color: Palette.yellow)
                            }
                            .foregroundStyle(Palette.yellow)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Palette.yellow.opacity(0.12), in: Capsule())
                            .accessibilityElement(children: .combine)
                        }
                    }
                } trailing: {
                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .font(TaborFont.system(18, 500))
                            .foregroundStyle(Palette.ink)
                            .frame(width: 40, height: 40)
                            .controlGlass(interactive: true)
                    }
                    .accessibilityLabel("Settings")
                    .buttonStyle(.plain)
                }

                if wide {
                    // An opened foldable: what you've got on the left, the badges and the log
                    // beside it, scrolling together.
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            shelf(trophies, stats: stats, pictures: figures.pictures, wrapped: figures.wrappedTrophies)
                            statsSection(stats, streak: figures.streak, depots: figures.depotsTouched)
                            tipCard
                            spotMap(sightings: sightings, district: figures.topDistrict, pins: figures.pinCount)
                        }
                        .frame(maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: 0) {
                            badgeShelf(figures.badges)
                            catchLog(figures.marks)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    shelf(trophies, stats: stats, pictures: figures.pictures, wrapped: figures.wrappedTrophies)
                    statsSection(stats, streak: figures.streak, depots: figures.depotsTouched)
                    tipCard
                    badgeShelf(figures.badges)
                    catchLog(figures.marks)
                    spotMap(sightings: sightings, district: figures.topDistrict, pins: figures.pinCount)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(width: scrollWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Whole points only. A width a hair over (402.00000001) came back from the content a
        // rounding error wider, was set as its width again, and so on for ever: the app froze.
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { if $0 > 0 { scrollWidth = $0 } }
        .scrollIndicators(.hidden)
    }

    private func shelf(_ trophies: [OwnedVehicle], stats: CollectionStats, pictures: VehicleSightings,
                       wrapped: [String: (sticker: String?, photo: String?)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ScreenTitle(text: String(localized: "Trophy shelf"))
                Mono(trophies.isEmpty ? "NOTHING ON THE SHELF YET"
                     : "YOUR \(trophies.count) RAREST OF \(stats.caught)",
                     size: 11, color: Palette.sub)
            }
            .padding(.top, 16)
            .padding(.horizontal, 22)

            TrophyShelf(trophies: trophies, pictures: pictures, wrapped: wrapped)
                .padding(.top, 20)
                .padding(.horizontal, 22)
        }
    }

    private func statsSection(_ stats: CollectionStats, streak: Int, depots: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading("Stats") {
                if !sightings.isEmpty {
                    SectionChevronLink("All stats", action: onOpenStats)
                }
            }
            .padding(.top, 18)
            .padding(.bottom, 9)
            .padding(.horizontal, 22)

            Button {
                if !sightings.isEmpty { onOpenStats() }
            } label: {
                StatsStrip(items: [
                    (stats.caught.grouped, String(localized: "CAUGHT"), Palette.ink),
                    (fleetShareText(stats.fleetShare(catalog: catalog)), String(localized: "OF FLEET"), Palette.yellow),
                    ("\(streak)", String(localized: "DAY STREAK"), Palette.ink),
                    (depots, String(localized: "DEPOTS"), Palette.ink),
                ])
            }
            .buttonStyle(RowPressStyle())
            .disabled(sightings.isEmpty)
            .padding(.horizontal, 22)
        }
    }

    @ViewBuilder private var tipCard: some View {
        // One nudge at a time: the widgets first, then (much later) the tips.
        if !widgetTipSeen, sightings.count >= WidgetTip.afterCatches {
            TipCard(icon: "square.grid.2x2.fill", kicker: "NEW: WIDGETS", title: "Put your book on your Home Screen",
                    open: onOpenWidgetHowTo, dismiss: onDismissWidgetTip)
                .padding(.top, 18)
                .padding(.horizontal, 22)
        } else if !supportTipSeen, !tipped, supportAsks < SupportAsk.maxAsks,
                  sightings.count >= SupportTip.afterCatches {
            TipCard(icon: "heart.fill", kicker: "ENJOYING TABOR?", title: "Consider supporting it with a tip",
                    open: onOpenSupport, dismiss: onDismissSupportTip)
                .padding(.top, 18)
                .padding(.horizontal, 22)
        }
    }

    private func badgeShelf(_ badges: [Achievement]) -> some View {
        BadgeShelf(badges: badges)
            .padding(.top, 18)
            .padding(.horizontal, 22)
    }

    @ViewBuilder private func catchLog(_ marks: [CatchLog.Mark]) -> some View {
        // The marks are the book's as it was last worked out: the same catches, in step.
        if !sightings.isEmpty, marks.count == sightings.count {
            CatchLogSection(sightings: sightings, marks: marks)
                .padding(.top, 16)
                .padding(.horizontal, 22)
        }
    }

    private func spotMap(sightings: [Sighting], district: String?, pins: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading("Where you spot") {
                SectionChevronLink("Open map", action: onOpenMap)
            }
            .padding(.top, 16)
            .padding(.bottom, 9)
            .padding(.horizontal, 22)

            Button(action: onOpenMap) {
                SpotSnapshot(sightings: sightings)
                    .frame(height: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(RowPressStyle())
            .padding(.horizontal, 22)
            mapCaption(district: district, pins: pins)
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 22)
        }
    }

    private func mapCaption(district: String?, pins: Int) -> some View {
        HStack {
            Mono(district.map { String(localized: "\($0.uppercased()) IS YOUR PATCH") } ?? String(localized: "GEOTAG A CATCH TO START YOUR MAP"),
                 size: 9.5, color: Palette.sub)
            Spacer()
            Mono("\(pins) PINS", size: 9.5, color: Palette.faint)
        }
        .padding(.horizontal, 4)
    }
}

/// What ME shows that takes going through the whole book: the stats, the trophies, every
/// badge rule, the streak, the log's marks, map caption and sticker lookup. Worked out when
/// the book changes, not on each redraw: opening a sheet redraws ME, and with a few hundred
/// catches doing it all again each time held the tap up (about 20 ms in the simulator on a
/// Mac, several times that on an older phone). A plain class in `@State`: filling it in
/// doesn't redraw anything.
private final class MeFigures {
    struct Figures {
        var version = 0
        var stats = CollectionStats(sightings: [])
        var trophies: [OwnedVehicle] = []
        var badges: [Achievement] = []
        var streak = 0
        /// One per catch, in the book's order (see `CatchLog.marks`).
        var marks: [CatchLog.Mark] = []
        var depotsTouched = "0/\(Fleet.catalog.depots.count)"
        var topDistrict: String?
        var pinCount = 0
        var pictures = VehicleSightings([])
        var wrappedTrophies: [String: (sticker: String?, photo: String?)] = [:]
    }

    private struct Fingerprint: Equatable {
        let count: Int
        let digest: Int
        let day: Date
    }

    private var fingerprint: Fingerprint?
    private var sharedMeKey: Int?
    private var figuresVersion = 0
    private var records: [SightingRecord]?
    /// The streak ends at midnight without the book changing.
    private var day = Date.distantPast
    private var figures = Figures()
    var last: Figures { figures }
    /// The book those figures are of (see `MeView.sightings`).
    var book: [Sighting] = []
    /// Exact sightings the cached `figures` (including `pictures` and `wrappedTrophies`) hold.
    private var builtFrom: [Sighting] = []

    var builtFromDeleted: Bool {
        builtFrom.contains { $0.isDeleted || $0.modelContext == nil }
    }

    @MainActor
    func matchesBook(queriedCount: Int) -> Bool {
        let bookState = BookState.shared
        return fingerprint != nil && bookState.ready && sharedMeKey == bookState.meKey && book.count == queriedCount
    }

    @MainActor
    func matchesCurrent(queriedCount: Int) -> Bool {
        let bookState = BookState.shared
        return fingerprint != nil
            && bookState.ready
            && sharedMeKey == bookState.meKey
            && builtFrom.count == queriedCount
            && Calendar.current.isDateInToday(day)
    }

    @MainActor
    func of(_ sightings: [Sighting], catalog: FleetCatalog) -> Figures {
        let today = Calendar.current.startOfDay(for: Date())
        let bookState = BookState.shared
        // Fast O(1) path before scanning every SwiftData object for `isDeleted`: when `BookState`
        // reports the same `meKey`, count and day, nothing changed or was deleted.
        if fingerprint != nil, today == day, bookState.ready,
           sharedMeKey == bookState.meKey, builtFrom.count == sightings.count {
            return figures
        }
        let deleted = builtFromDeleted
        // `BookState` has hashed the same fields already.
        let next = bookState.ready ? Fingerprint(count: sightings.count, digest: bookState.meKey, day: today)
            : Self.fingerprint(for: sightings, day: today)
        if next == fingerprint, !deleted {
            if bookState.ready { sharedMeKey = bookState.meKey }
            return figures
        }
        let t = CACurrentMediaTime()
        fingerprint = next
        if bookState.ready { sharedMeKey = bookState.meKey }
        builtFrom = sightings

        let pictures = VehicleSightings(sightings)
        let recs = sightings.map(\.record)
        figuresVersion += 1
        if recs != records || today != day {
            let stats = CollectionStats(sightings: recs)
            let trophies = stats.rarest(catalog: catalog, limit: 3)
            var hitDepots = Set<String>()
            for v in stats.vehicles {
                if let b = catalog.model(id: v.modelId)?.batch(containing: v.number) {
                    hitDepots.insert(b.depotCode + b.depotName)
                }
            }
            var pinCount = 0
            var districtCounts: [String: Int] = [:]
            for r in recs where r.latitude != nil && r.pairedWith == nil {
                pinCount += 1
                if let d = r.district { districtCounts[d, default: 0] += 1 }
            }
            let badges = bookState.cachedBadges(for: recs) ?? Achievements.evaluate(recs, catalog: catalog)
            figures = Figures(
                version: figuresVersion,
                stats: stats,
                trophies: trophies,
                badges: badges,
                streak: Streak.days(recs.map(\.date)),
                marks: CatchLog.marks(recs),
                depotsTouched: "\(hitDepots.count)/\(catalog.depots.count)",
                topDistrict: districtCounts.max { $0.value < $1.value }?.key,
                pinCount: pinCount,
                pictures: pictures,
                wrappedTrophies: Self.wrappedPictures(for: trophies, in: sightings)
            )
            records = recs
            day = today
        } else {
            figures.version = figuresVersion
            figures.pictures = pictures
            figures.wrappedTrophies = Self.wrappedPictures(for: figures.trophies, in: sightings)
        }
        TabTiming.step("meFigures", since: t)
        return figures
    }

    private static func fingerprint(for sightings: [Sighting], day: Date) -> Fingerprint {
        var hasher = Hasher()
        for s in sightings {
            hasher.combine(s.id)
            hasher.combine(s.number)
            hasher.combine(s.modelId)
            hasher.combine(s.date)
            hasher.combine(s.latitude)
            hasher.combine(s.longitude)
            hasher.combine(s.street)
            hasher.combine(s.district)
            hasher.combine(s.line)
            hasher.combine(s.photoFile)
            hasher.combine(s.stickerFile)
            hasher.combine(s.weatherCode)
            hasher.combine(s.temperature)
            hasher.combine(s.pairedWith)
            hasher.combine(s.cover)
            hasher.combine(s.wrap)
        }
        return Fingerprint(count: sightings.count, digest: hasher.finalize(), day: day)
    }

    private static func wrappedPictures(for trophies: [OwnedVehicle], in sightings: [Sighting]) -> [String: (sticker: String?, photo: String?)] {
        let wrapped = trophies.filter { !$0.wraps.isEmpty }
        guard !wrapped.isEmpty else { return [:] }
        var needed = Set(wrapped.map { "\($0.modelId)#\($0.number)" })
        var out: [String: (sticker: String?, photo: String?)] = [:]
        for s in sightings where s.wrap != nil && s.hasPicture {
            let key = "\(s.modelId)#\(s.number)"
            guard needed.remove(key) != nil else { continue }
            out[key] = (s.stickerFile, s.photoFile)
            if needed.isEmpty { break }
        }
        return out
    }
}

// MARK: - Trophy shelf

private struct TrophyShelf: View {
    let trophies: [OwnedVehicle]
    let pictures: VehicleSightings
    let wrapped: [String: (sticker: String?, photo: String?)]
    @Environment(Router.self) private var router
    @Environment(\.colorSchemeContrast) private var contrast
    private let catalog = Fleet.catalog

    var body: some View {
        if trophies.isEmpty {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                .foregroundStyle(Color.white.opacity(0.14))
                .background(Palette.slot.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(height: 180)
                .overlay(
                    VStack(spacing: 8) {
                        Image(systemName: "trophy")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(Palette.faint)
                        Text(String(localized: "YOUR RAREST CATCHES LIVE HERE").sentenceCased)
                            .font(TaborFont.grotesk(13.5))
                            .foregroundStyle(Palette.sub)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }
                )
        } else if trophies.count == 1 {
            trophy(trophies[0], big: true, tilt: -1.4)
                .frame(maxWidth: 280)
                .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .bottom, spacing: 11) {
                trophy(trophies[0], big: true, tilt: -1.4)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 10) {
                    if trophies.count > 1 { trophy(trophies[1], big: false, tilt: 1.2) }
                    if trophies.count > 2 { trophy(trophies[2], big: false, tilt: -0.8) }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func trophy(_ v: OwnedVehicle, big: Bool, tilt: Double) -> some View {
        let model = catalog.model(id: v.modelId)
        let tier = model?.tier ?? .common
        // On the sticker's white paper: with Increase Contrast the tier's colour is too pale there.
        let ink = contrast == .increased ? Palette.stickerInk
            : tier == .gold ? Palette.goldInk : (tier == .common ? Palette.stickerSub : tier.color)
        // A vehicle caught in a wrap shows off that catch.
        let dressed = v.wraps.isEmpty ? nil : wrapped["\(v.modelId)#\(v.number)"]
        return VStack(spacing: big ? 8 : 6) {
            Button {
                router.openVehicle(modelId: v.modelId, number: v.number)
            } label: {
                DieCut(number: v.number,
                       sticker: dressed != nil ? dressed?.sticker : pictures.sticker(number: v.number, modelId: v.modelId),
                       photo: dressed != nil ? dressed?.photo : pictures.photo(number: v.number, modelId: v.modelId),
                       height: big ? 150 : 70, tagSize: big ? 15 : 11, maxPixel: big ? 900 : 420, foil: dressed != nil) {
                    HStack(spacing: 2.5) {
                        TierSymbol(tier: tier, size: big ? 9 : 7, color: ink)
                        Mono("/\(model?.fleet ?? 0)", size: big ? 10 : 8.5, weight: 700, spacing: 0, color: ink)
                    }
                }
            }
            .buttonStyle(StickerPressStyle(tilt: tilt))
            // The shelf ledge, with the model name engraved underneath.
            Capsule().fill(Palette.track).frame(height: 3)
            if big {
                Mono((model?.name(of: v.number) ?? "").uppercased(), size: 9, color: Palette.faint).lineLimit(1)
            }
        }
    }
}

/// Stickers squish, flatten their tilt and give a soft haptic when pressed.
/// A ButtonStyle (not a drag gesture) so it never fights the scroll view.
struct StickerPressStyle: ButtonStyle {
    var tilt: Double = 0

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .rotationEffect(.degrees(configuration.isPressed ? 0 : tilt))
            .animation(.spring(response: 0.28, dampingFraction: 0.55), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in
                if down { Haptics.shared.press() }
            }
    }
}

// MARK: - Stats strip

private struct StatsStrip: View {
    let items: [(String, String, Color)]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Group {
            if type.isHuge {
                // Two by two: four abreast would cut their names off.
                VStack(spacing: 0) {
                    ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(row..<min(row + 2, items.count), id: \.self) { i in tile(items[i], divided: i > row) }
                        }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in tile(item, divided: i > 0) }
                }
            }
        }
        .padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
    }

    private func tile(_ item: (String, String, Color), divided: Bool) -> some View {
        VStack(spacing: 3) {
            Text(item.0)
                .font(TaborFont.grotesk(22, 700))
                .monospacedDigit()
                .foregroundStyle(item.2)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Mono(item.1, size: 10, spacing: 0.03, color: Palette.sub)
                .lineLimit(1)
                .minimumScaleFactor(type.isHuge ? 0.6 : 0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 3)
        .overlay(alignment: .leading) {
            if divided { Rectangle().fill(Palette.hairline).frame(width: 1) }
        }
    }
}

// MARK: - Map

private struct SpotMap: View {
    let sightings: [Sighting]
    let onOpen: (Sighting) -> Void
    @State private var selected: Sighting?
    static let warsaw = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 52.2297, longitude: 21.0122),
        span: MKCoordinateSpan(latitudeDelta: 0.22, longitudeDelta: 0.22))

    var body: some View {
        ZStack(alignment: .bottom) {
            CatchMap(sightings: sightings, selected: $selected)
                .ignoresSafeArea()

            if let selected {
                SpotCard(sighting: selected, sightings: sightings, onOpen: { onOpen(selected) }, onClose: {
                    Haptics.shared.tick()
                    self.selected = nil
                })
                .id(selected.id)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: selected?.id)
        .onChange(of: selected?.id) { _, id in if id != nil { Haptics.shared.tick() } }
    }
}

/// The book stays put while the map is open. Install its pins once and let MapKit reuse
/// their views as we pan. Picking a catch only changes the old and new pin images.
private struct CatchMap: UIViewRepresentable {
    let sightings: [Sighting]
    @Binding var selected: Sighting?

    func makeCoordinator() -> Coordinator { Coordinator(selected: $selected) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        let style = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        style.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = style
        map.layoutMargins = UIEdgeInsets(top: 8, left: 24, bottom: 0, right: 18)
        context.coordinator.mapScale = context.environment.displayScale
        map.delegate = context.coordinator
        map.register(MKAnnotationView.self, forAnnotationViewWithReuseIdentifier: "catch")
        let pins = sightings.compactMap(Pin.init)
        if pins.isEmpty {
            map.setRegion(SpotMap.warsaw, animated: false)
        } else {
            map.showAnnotations(pins, animated: false)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        if selected == nil, let pin = map.selectedAnnotations.first {
            map.deselectAnnotation(pin, animated: true)
        }
    }

    final class Pin: NSObject, MKAnnotation {
        let coordinate: CLLocationCoordinate2D
        let sighting: Sighting

        init?(_ s: Sighting) {
            // A coupled tram's second car sits on the first one's spot.
            guard s.pairedWith == nil, let lat = s.latitude, let lon = s.longitude else { return nil }
            coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            sighting = s
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        @Binding var selected: Sighting?
        private var images: [Dot: UIImage] = [:]
        var mapScale: CGFloat = 1

        init(selected: Binding<Sighting?>) { _selected = selected }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? Pin else { return nil }
            let view = map.dequeueReusableAnnotationView(withIdentifier: "catch", for: pin)
            view.displayPriority = .required
            view.accessibilityLabel = FleetNumber.label(pin.sighting.number)
            view.image = image(pin, picked: selected?.id == pin.sighting.id)
            return view
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            guard let pin = view.annotation as? Pin else { return }
            view.image = image(pin, picked: true)
            selected = pin.sighting
        }

        func mapView(_ map: MKMapView, didDeselect view: MKAnnotationView) {
            guard let pin = view.annotation as? Pin else { return }
            view.image = image(pin, picked: false)
            if selected?.id == pin.sighting.id { selected = nil }
        }

        private func image(_ pin: Pin, picked: Bool) -> UIImage? {
            let s = pin.sighting
            let dot = Dot(tier: Fleet.catalog.model(id: s.modelId)?.tier ?? .common,
                          wrapped: s.wrap != nil, picked: picked,
                          marked: UIAccessibility.shouldDifferentiateWithoutColor)
            if let cached = images[dot] { return cached }
            let renderer = ImageRenderer(content: dot)
            renderer.scale = mapScale
            images[dot] = renderer.uiImage
            return images[dot]
        }
    }

    private struct Dot: View, Hashable {
        let tier: Tier
        let wrapped: Bool
        let picked: Bool
        /// Differentiate Without Color: the tier's symbol instead of a dot.
        let marked: Bool

        var body: some View {
            let color = wrapped ? Palette.foilInk : tier.mapColor
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [color.opacity(picked ? 0.5 : 0.35), color.opacity(0)],
                                         center: .center, startRadius: 0, endRadius: picked ? 20 : 13))
                    .frame(width: picked ? 40 : 26, height: picked ? 40 : 26)
                if marked, !wrapped, tier != .common {
                    Image(systemName: tier.symbol)
                        .font(.system(size: picked ? 13 : 9, weight: .heavy))
                        .foregroundStyle(tier.onMapColor)
                        .frame(width: picked ? 24 : 17, height: picked ? 24 : 17)
                        .background(color, in: Circle())
                        .overlay(Circle().stroke(picked ? Palette.ink : Palette.bg.opacity(0.8), lineWidth: 2))
                } else {
                Circle().fill(wrapped ? AnyShapeStyle(AngularGradient(colors: Palette.foil, center: .center)) : AnyShapeStyle(color))
                    .frame(width: picked ? 13 : wrapped ? 10 : 7, height: picked ? 13 : wrapped ? 10 : 7)
                    .overlay(Circle().stroke(picked ? Palette.ink : Palette.bg.opacity(0.8), lineWidth: 2))
                }
            }
        }
    }
}

/// ME's map of where you've caught things: a still picture of the map with your catches drawn
/// on it. A live map in the scrolling page lagged it by a frame and wobbled; a picture scrolls
/// with the page. Tapping it opens the real one.
private struct SpotSnapshot: View {
    let sightings: [Sighting]
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    private struct Pin: Hashable {
        let latitude: Double
        let longitude: Double
        let tier: Tier
        /// Caught in an event wrap.
        var wrapped = false
    }

    /// What the picture shows: redrawn when a catch or the size changes.
    private struct Request: Hashable {
        let width: Double
        let height: Double
        let pins: [Pin]
    }

    var body: some View {
        // The full map's pins: one for a coupled pair.
        let pins = sightings.compactMap { s -> Pin? in
            guard s.pairedWith == nil, let lat = s.latitude, let lon = s.longitude else { return nil }
            return Pin(latitude: lat, longitude: lon, tier: Fleet.catalog.model(id: s.modelId)?.tier ?? .common,
                       wrapped: s.wrap != nil)
        }
        GeometryReader { geo in
            ZStack {
                Palette.card
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .transition(.opacity)
                }
            }
            .task(id: Request(width: geo.size.width, height: geo.size.height, pins: pins)) {
                let drawn = await Self.render(pins, size: geo.size, scale: scale)
                guard !Task.isCancelled, let drawn else { return }
                withAnimation(.easeOut(duration: 0.25)) { image = drawn }
            }
        }
        .accessibilityLabel("Map of where you've caught vehicles")
    }

    private static func render(_ pins: [Pin], size: CGSize, scale: CGFloat) async -> UIImage? {
        guard size.width > 0, size.height > 0, !Task.isCancelled else { return nil }
        let options = MKMapSnapshotter.Options()
        options.region = region(fitting: pins)
        options.size = size
        options.traitCollection = UITraitCollection {
            $0.userInterfaceStyle = .dark
            $0.displayScale = scale
        }
        let map = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        map.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = map
        let snapshotter = MKMapSnapshotter(options: options)
        guard let snapshot = try? await withTaskCancellationHandler(operation: {
            try await snapshotter.start()
        }, onCancel: {
            snapshotter.cancel()
        }), !Task.isCancelled else { return nil }
        let base = snapshot.image
        // Pre-resolve one UIColor per distinct tier/wrap so the off-main renderer only builds ~8 gradients.
        let tierColors: [Tier: UIColor] = Dictionary(uniqueKeysWithValues: Tier.allCases.map { ($0, UIColor($0.mapColor)) })
        let wrapColor = UIColor(Palette.foilInk)
        let points: [(CGPoint, UIColor, Bool)] = pins.map { pin in
            (snapshot.point(for: CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude)),
             pin.wrapped ? wrapColor : (tierColors[pin.tier] ?? UIColor(pin.tier.mapColor)),
             pin.wrapped)
        }
        guard !Task.isCancelled else { return nil }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            let edge = UIColor(Palette.bg).withAlphaComponent(0.8).cgColor
            var gradients: [UIColor: CGGradient] = [:]
            for (_, color, _) in points where gradients[color] == nil {
                let glow = [color.withAlphaComponent(0.35).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: nil, colors: glow, locations: [0, 1]) {
                    gradients[color] = gradient
                }
            }
            guard !Task.isCancelled else { return nil }
            let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                base.draw(at: .zero)
                let cg = ctx.cgContext
                // As the full map draws them: a glow, then a dot with a dark edge.
                cg.setStrokeColor(edge)
                cg.setLineWidth(2)
                for (p, color, wrapped) in points {
                    if Task.isCancelled { return }
                    if let gradient = gradients[color] {
                        cg.drawRadialGradient(gradient, startCenter: p, startRadius: 0, endCenter: p, endRadius: 13, options: [])
                    }
                    let r: CGFloat = wrapped ? 5 : 3.5
                    let dot = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                    cg.setFillColor(color.cgColor)
                    cg.fillEllipse(in: dot)
                    cg.strokeEllipse(in: dot)
                }
            }
            return Task.isCancelled ? nil : img
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Every catch with room round the edge, as the live map's automatic view does.
    private static func region(fitting pins: [Pin]) -> MKCoordinateRegion {
        guard let first = pins.first else { return SpotMap.warsaw }
        var lat = (first.latitude, first.latitude), lon = (first.longitude, first.longitude)
        for p in pins {
            lat = (min(lat.0, p.latitude), max(lat.1, p.latitude))
            lon = (min(lon.0, p.longitude), max(lon.1, p.longitude))
        }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (lat.0 + lat.1) / 2, longitude: (lon.0 + lon.1) / 2),
            span: MKCoordinateSpan(latitudeDelta: max((lat.1 - lat.0) * 1.3, 0.01),
                                   longitudeDelta: max((lon.1 - lon.0) * 1.3, 0.01)))
    }
}

/// A catch picked on the full-screen map: its sticker, when and where, and a way to its page.
private struct SpotCard: View {
    let sighting: Sighting
    let sightings: [Sighting]
    let onOpen: () -> Void
    let onClose: () -> Void

    var body: some View {
        let s = sighting
        let model = Fleet.catalog.model(id: s.modelId)
        let tier = model?.tier ?? .common
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                // This sighting's own sticker, else the vehicle's best.
                DieCut(number: s.number,
                       sticker: s.stickerFile ?? sightings.sticker(number: s.number, modelId: s.modelId),
                       photo: s.photoFile ?? sightings.photo(number: s.number, modelId: s.modelId),
                       height: 92, tagSize: 11, maxPixel: 420, foil: s.wrap != nil) { EmptyView() }
                    .frame(width: 128)
                VStack(alignment: .leading, spacing: 5) {
                    Text(model?.name(of: s.number) ?? s.modelId)
                        .font(TaborFont.grotesk(19, 700))
                        .em(-0.03, size: 19)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .padding(.trailing, 36)
                    Text(VehicleView.stamp.string(from: s.date))
                        .font(TaborFont.grotesk(13))
                        .foregroundStyle(Palette.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let line = s.line {
                        Mono("LINE \(line)", size: 10.5, weight: 600, color: Palette.routeInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if let wrap = s.wrap.flatMap(Fleet.catalog.wrap(id:)) {
                        WrapTag(wrap: wrap, size: 9.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if let place = [s.street, s.district].compactMap({ $0 }).joined(separator: " · ").nonEmpty {
                        Mono(place.uppercased(), size: 10.5, color: Palette.dim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                Spacer(minLength: 0)
            }
            .overlay(alignment: .topTrailing) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(TaborFont.system(11, 700))
                        .foregroundStyle(Palette.sub)
                        .frame(width: 30, height: 30)
                        .background(Palette.chip, in: Circle())
                        .hitArea(top: 7, bottom: 7, sides: 7)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            Button(action: onOpen) {
                HStack(spacing: 7) {
                    Image(systemName: AppTab.book.symbol)
                        .font(TaborFont.system(14, 600))
                    Text(String(localized: "OPEN").sentenceCased)
                        .font(TaborFont.grotesk(15, 700))
                }
                .foregroundStyle(tier.onMapColor)
                .frame(maxWidth: .infinity)
                .padding(13)
                .background(tier.mapColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(StickerPressStyle())
            .accessibilityLabel("Open #\(FleetNumber.label(s.number)) in the book")
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(tier.mapColor.opacity(0.35)))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }
}

// MARK: - Settings

struct SettingsSheet: View {
    @AppStorage(Haptics.enabledKey) private var haptics = true
    @AppStorage("saveToGallery") private var saveToGallery = true
    @AppStorage("geotag") private var geotag = true
    @State private var showIntro = false
    @AppStorage(DebugRecord.enabledKey) private var debugMode = false
    @State private var debugCount = DebugRecord.count
    @AppStorage(DebugRecord.unlockedKey) private var debugUnlocked = false
    @State private var versionTaps = 0
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var confirmDelete = false
    @State private var confirmWipe = false
    @AppStorage(FleetUpdater.enabledKey) private var fleetUpdates = true
    @AppStorage(WeatherService.enabledKey) private var weatherLookup = true
    @AppStorage(LiveFleetService.keyOverrideKey) private var umKey = ""
    @State private var fleetStatus: String?
    @State private var checkingFleet = false
    @State private var backingUp = false
    @State private var importing = false
    @State private var backupMessage: String?
    @State private var storage: StorageUsage.Breakdown?
    @State private var showControlHowTo = false
    @State private var showWidgetHowTo = false
    @Query private var allSightings: [Sighting]
    @Query private var manual: [ManualAssignment]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    // First, so it shows at the sheet's half height (the support tip on ME opens here).
                    TipJarSection()
                    Section {
                        Toggle("Haptics", isOn: $haptics)
                            .onChange(of: haptics) { _, on in if on { Haptics.shared.completed() } }
                        Toggle("Save catches to Photos", isOn: $saveToGallery)
                        Toggle("Geotag catches", isOn: $geotag)
                        Toggle("Weather for badges", isOn: $weatherLookup)
                    } footer: {
                        Text("Weather comes from Open-Meteo: TABOR sends each geotagged catch's time and rough location (to about 1 km). Nothing else leaves your phone.")
                    }
                    AppIconSection()
                    if showsDebug {
                        Section {
                            Toggle("Debug mode", isOn: $debugMode)
                            if debugMode || debugCount > 0 {
                                LabeledContent("Logged shots", value: "\(debugCount)")
                                Button(exporting ? "Zipping…" : "Share as ZIP") {
                                    exporting = true
                                    Task {
                                        exportURL = await Task.detached { DebugRecord.exportZip() }.value
                                        exporting = false
                                    }
                                }
                                .disabled(debugCount == 0 || exporting)
                                Button("Delete debug data", role: .destructive) { confirmDelete = true }
                                    .disabled(debugCount == 0)
                            }
                            if debugMode {
                                Button("Delete all catches", role: .destructive) { confirmWipe = true }
                                    .disabled(allSightings.isEmpty)
                            }
                        } header: {
                            Text("Debug")
                        } footer: {
                            Text("Saves every shot — failed reads and retakes included — with what the OCR and sticker cutter saw. Also in Files › On My iPhone › TABOR › Debug.")
                        }
                    }
                    Section {
                        LabeledContent("Key", value: keySource)
                        LabeledContent("Status") {
                            HStack(spacing: 6) {
                                if case .loading = LiveFleetService.shared.status { ProgressView().controlSize(.small) }
                                Text(liveStatus.text).foregroundStyle(liveStatus.color)
                            }
                        }
                        TextField(LiveFleetService.proxy == nil ? "Paste your key" : "Use your own key instead", text: $umKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                            // Checks the key on open, and again once you stop typing.
                            .task(id: umKey) {
                                try? await Task.sleep(for: .milliseconds(600))
                                guard !Task.isCancelled else { return }
                                let live = LiveFleetService.shared
                                live.keyChanged()
                                if live.fresh() == nil, LiveFleetService.source != nil { await live.refresh() }
                            }
                    } header: {
                        Text("Live data")
                    } footer: {
                        Text("HUNT and the camera use Warsaw's open-data feed of live bus and tram positions (dane.um.warszawa.pl) — only while they're on screen. Leave the key empty to go through TABOR's server, or get your own free key at dane.um.warszawa.pl.")
                    }
                    Section {
                        Button {
                            exportBackup()
                        } label: {
                            HStack {
                                Text(backingUp ? "Packing…" : "Export catches")
                                Spacer()
                                if backingUp { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(allSightings.isEmpty || backingUp)
                        Button("Export as spreadsheet (CSV)") { exportCSV() }
                            .disabled(allSightings.isEmpty || backingUp)
                        Button("Import a backup…") { importing = true }
                            .disabled(backingUp)
                    } header: {
                        Text("Backup")
                    } footer: {
                        // No iCloud entitlement in this build (personal teams can't sign it), so the
                        // book only lives on this phone: don't promise sync or a restore on reinstall.
                        Text("Your book lives on this phone — deleting TABOR deletes it. Export a ZIP now and then: it keeps every sighting, photo and sticker. Importing only adds what's missing.")
                    }
                    Section {
                        if let storage {
                            LabeledContent("All together") {
                                Text(StorageUsage.text(storage.total)).fontWeight(.semibold)
                            }
                            storageRow("Photos", storage.photos)
                            storageRow("Stickers", storage.stickers)
                            storageRow("Book", storage.book)
                            storageRow("Fleet and route data", storage.data)
                            storageRow("Debug shots", storage.debug)
                            storageRow("Other", storage.other)
                        } else {
                            LabeledContent("All together") { ProgressView().controlSize(.small) }
                        }
                    } header: {
                        Text("Storage")
                    } footer: {
                        Text("Shots saved to Photos aren't counted here.")
                    }
                    Section {
                        if Fleet.catalog.models.isEmpty {
                            Text("Fleet data couldn't be loaded. Check for an update, or reinstall TABOR.")
                                .foregroundStyle(Palette.red)
                        }
                        LabeledContent("Vehicles", value: Fleet.catalog.totalFleet.grouped)
                        LabeledContent("Models", value: "\(Fleet.catalog.models.count)")
                        Toggle("Download fleet updates", isOn: $fleetUpdates)
                        Button(checkingFleet ? "Checking…" : "Check now") { checkFleet() }
                            .disabled(checkingFleet)
                    } header: {
                        Text("Fleet data")
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            if let fleetStatus { Text(fleetStatus).foregroundStyle(Palette.yellow) }
                            Text(Fleet.catalog.sourceDisplay)
                            Text("New deliveries show up without an app update: TABOR checks GitHub for a fresher ZTM snapshot once a day.")
                            Text("District outlines for the badges: © OpenStreetMap contributors.")
                            Text("Notes on vehicles: [czynaczas.pl](https://czynaczas.pl), with thanks.")
                            Text("Coupled sets, works cars, tram types and notes on trams: [tramwar.pl](https://tramwar.pl), with thanks.")
                        }
                    }
                    Section {
                        settingsLink("Home Screen widgets", icon: "square.grid.2x2.fill") { showWidgetHowTo = true }
                        settingsLink("Catch from the Lock Screen", icon: "lock.fill") { showControlHowTo = true }
                        settingsLink("Show the intro again", icon: "sparkles") { showIntro = true }
                    } footer: { betaNote }
                }
                .listRowBackground(Palette.card)
            }
            .scrollContentBackground(.hidden)
            .background(Palette.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(Palette.yellow)
        .environment(\.colorScheme, .dark)
        .presentationBackground(Palette.bg)
        .presentationDetents([.medium, .large])
        .onAppear { debugCount = DebugRecord.count }
        .task { await measureStorage() }
        .sheet(item: $exportURL) { url in
            // The ZIP or CSV is only for handing over; wherever it went keeps its own copy.
            ShareSheet(items: [url])
                .onDisappear {
                    try? FileManager.default.removeItem(at: url)
                    Task { await measureStorage() }
                }
        }
        .fullScreenCover(isPresented: $showIntro) { OnboardingView { showIntro = false }.windowControlsClearance() }
        .sheet(isPresented: $showControlHowTo) { CatchControlHowTo() }
        .sheet(isPresented: $showWidgetHowTo) { WidgetHowTo() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            if case .success(let url) = result { importBackup(url) }
        }
        .alert("Backup", isPresented: Binding(get: { backupMessage != nil }, set: { if !$0 { backupMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(backupMessage ?? "")
        }
        .confirmationDialog("Delete all \(allSightings.count) catches?", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Delete everything in the book", role: .destructive) { wipeBook() }
        } message: {
            Text("Every sighting, photo, sticker and hand-picked model goes. Shots already saved to your Photos stay. This can't be undone.")
        }
        .confirmationDialog("Delete all debug data?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(debugCount) shots", role: .destructive) {
                DebugRecord.deleteAll()
                debugCount = 0
                Task { await measureStorage() }
            }
        }
    }
}

extension SettingsSheet {
    var liveStatus: (text: String, color: Color) {
        let live = LiveFleetService.shared
        switch live.status {
        case .noKey: return (String(localized: "No key"), Palette.red)
        case .idle, .loading: return (String(localized: "Checking…"), Palette.sub)
        case .live:
            let n = live.snapshot?.vehicles.count ?? 0
            return (String(localized: "Working · \(n) vehicles"), Palette.green)
        case .error(let why): return (live.fresh(maxAge: 120) != nil ? String(localized: "Working (last call failed)") : why, Palette.red)
        case .late(let age): return (String(localized: "Running late · \(Int((age / 60).rounded())) min behind"), Palette.yellow)
        }
    }

    /// Which key is in use, without showing all of it.
    var keySource: String {
        if let own = LiveFleetService.overrideKey { return String(localized: "Your own · …\(String(own.suffix(4)))") }
        if LiveFleetService.proxy != nil { return String(localized: "TABOR's server") }
        return String(localized: "None", comment: "No API key")
    }
}

extension SettingsSheet {
    /// Debug: start the book from scratch.
    func wipeBook() {
        try? context.delete(model: Sighting.self)
        try? context.delete(model: ManualAssignment.self)
        try? context.save()
        PhotoStore.deleteAll()
        Haptics.shared.nope()
        Task { await measureStorage() }
    }
}

extension SettingsSheet {
    /// Xcode builds always show Debug. TestFlight and App Store builds keep it hidden until
    /// it's unlocked, or while it's still on or holding shots from before it was hidden.
    var showsDebug: Bool {
        #if DEBUG
        true
        #else
        debugUnlocked || debugMode || debugCount > 0
        #endif
    }

    /// Signs off the bottom of Settings, with the build to quote. The same for everyone: App
    /// Review runs in the sandbox like TestFlight, so a TestFlight-only beta note would show
    /// the reviewer a beta too (guideline 2.2).
    var betaNote: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let line = debugUnlocked ? "\(version) (\(build)) · DEBUG" : "\(version) (\(build))"
        return VStack(spacing: 6) {
            Text("Thank you for using TABOR 💛")
                .font(TaborFont.grotesk(15, 600))
                .foregroundStyle(Palette.ink)
            // GitHub first (#127): an issue form asks for what a fix needs, and others can see it.
            Text("Something broken, or a bus it got wrong? Open an issue on GitHub, or write to me:")
                .multilineTextAlignment(.center)
            Link("GitHub issues", destination: URL(string: "https://github.com/TheFilipcom4607/tabor/issues/new/choose")!)
                .font(TaborFont.grotesk(14, 600))
                .foregroundStyle(Palette.yellow)
            Link("tabor@thefilip.com", destination: URL(string: "mailto:tabor@thefilip.com")!)
                .font(TaborFont.grotesk(14, 600))
                .foregroundStyle(Palette.yellow)
            // "Public", not "open source": the repo has no licence, so the code isn't free to reuse.
            Text("TABOR's code is public on [GitHub](https://github.com/TheFilipcom4607/tabor).")
                .multilineTextAlignment(.center)
                .padding(.top, 6)
            // The testers whose GitHub issues shaped the app (#76). Handles, so never translated.
            Text("Thanks to everyone who tested the beta, above all \(["Szpieg0", "Pepe-PL", "flyingkonstal"].formatted(.list(type: .and))).")
                .multilineTextAlignment(.center)
                .padding(.top, 6)
            Mono(line, size: 10, spacing: 0.12, color: debugUnlocked ? Palette.yellow : Palette.faint)
                .padding(.top, 4)
                .contentShape(Rectangle())
                // Seven taps unlock Debug, like Android's developer options.
                .onTapGesture {
                    guard !debugUnlocked else { return }
                    versionTaps += 1
                    if versionTaps >= 7 {
                        withAnimation { debugUnlocked = true }
                        Haptics.shared.completed()
                    }
                }
        }
        .font(TaborFont.grotesk(13))
        .foregroundStyle(Palette.sub)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private func settingsLink(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Label {
                    Text(title).foregroundStyle(Palette.ink)
                } icon: {
                    Image(systemName: icon).foregroundStyle(Palette.yellow)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.faint)
            }
            .contentShape(Rectangle())
        }
    }

    func exportBackup() {
        backingUp = true
        let manifest = BackupService.manifest(sightings: allSightings, manual: manual)
        Task {
            let result = await Task.detached { Result { try BackupService.export(manifest) } }.value
            backingUp = false
            switch result {
            case .success(let url): exportURL = url
            case .failure(let error): backupMessage = String(localized: "Couldn't export: \(error.localizedDescription)")
            }
        }
    }

    /// The catches as a table for Excel or Numbers (#97). Not a backup: no photos, and
    /// nothing reads it back in.
    func exportCSV() {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TABOR catches \(stamp.string(from: Date())).csv")
        do {
            try Data(CatchCSV.make(records: allSightings.map(\.record), catalog: Fleet.catalog).utf8).write(to: url)
            exportURL = url
        } catch {
            backupMessage = String(localized: "Couldn't export: \(error.localizedDescription)")
        }
    }

    func importBackup(_ url: URL) {
        backingUp = true
        Task {
            // Unzipping and writing photos happens off the main thread; inserting records on it.
            let result = await Task.detached { Result { try BackupService.read(url) } }.value
            backingUp = false
            do {
                let added = try context.restore(try result.get(), into: allSightings, manual: manual)
                Haptics.shared.completed()
                backupMessage = added == 0 ? String(localized: "Everything in that backup is already in your book.")
                    : String(localized: "Added \(added) sightings to your book.")
                await measureStorage()
            } catch {
                backupMessage = String(localized: "Couldn't import: \(error.localizedDescription)")
            }
        }
    }

    func measureStorage() async {
        let stickers = Set(allSightings.compactMap(\.stickerFile))
        storage = await Task.detached { StorageUsage.measure(stickers: stickers) }.value
    }

    /// Empty parts are left out.
    @ViewBuilder func storageRow(_ title: LocalizedStringKey, _ bytes: Int64) -> some View {
        if bytes > 0 {
            LabeledContent(title, value: StorageUsage.text(bytes))
        }
    }

    func checkFleet() {
        checkingFleet = true
        Task {
            let outcome = await FleetUpdater.check()
            checkingFleet = false
            switch outcome {
            case .downloaded(let fetched): fleetStatus = String(localized: "Snapshot from \(fetched) downloaded — it's used next time you open TABOR.")
            case .upToDate: fleetStatus = String(localized: "You have the latest fleet data.")
            case .failed(let why): fleetStatus = String(localized: "Couldn't check: \(why)")
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// UIKit share sheet, for files that only exist once a button is tapped.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
