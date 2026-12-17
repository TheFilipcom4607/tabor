import SwiftData
import SwiftUI

enum DexFilter: String, CaseIterable {
    case all = "ALL", bus = "BUS", tram = "TRAM", missing = "MISSING"

    var name: String {
        switch self {
        case .all: String(localized: "ALL", comment: "Book filter")
        case .bus: String(localized: "filter.bus", defaultValue: "BUS", comment: "Book filter: buses only")
        case .tram: String(localized: "filter.tram", defaultValue: "TRAM", comment: "Book filter: trams only")
        case .missing: String(localized: "MISSING", comment: "Book filter: models you have under a quarter of")
        }
    }
}

struct BookIndexView: View {
    @Query private var queried: [Sighting]
    @State private var filter: DexFilter = .all
    @AppStorage("bookOrder") private var order: BookOrder = .progress
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall
    @Environment(\.tabActive) private var onScreen
    @Environment(Router.self) private var router
    @Namespace private var filterPill
    @State private var cache = BookIndexCache()
    private let catalog = Fleet.catalog

    var body: some View {
        let snapshot = cache.resolve(queried: queried, onScreen: onScreen, catalog: catalog)
        let sections = cache.sections(for: snapshot, filter: filter, order: order, catalog: catalog)
        let selectedModelId: String? = if wide, case .model(let id) = router.bookPath.first { id } else { nil }

        VStack(alignment: .leading, spacing: 0) {
            // A phone's width on a tall screen: one row stretched across it is mostly empty bar.
            VStack(alignment: .leading, spacing: 0) {
                TopBar {
                    Mono("YOUR BOOK", size: 12, spacing: 0.16)
                } trailing: {
                    // Same count as the widget: the total leaves vintage, test and works stock out, so the count must too.
                    Mono("\(snapshot.fleetCaught.grouped) / \(catalog.totalFleet.grouped)", size: 12)
                }
                ScreenTitle(text: String(localized: "Warsaw rolling stock"))
                    .padding(.top, 14)
                    .padding(.horizontal, 22)
                HStack(spacing: 10) {
                    filters
                    orderMenu
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 2)
            }
            .wideColumn(tall, width: Self.tallColumn)

            BookIndexList(
                version: sections.version,
                filter: filter,
                wide: wide,
                tall: tall,
                selectedModelId: selectedModelId,
                snapshot: snapshot,
                sections: sections,
                catalog: catalog
            )
            .equatable()
        }
        .taborScreen()
    }

    private static let tallColumn: CGFloat = 560

    private var filters: some View {
        HStack(spacing: 0) {
            ForEach(DexFilter.allCases, id: \.self) { f in
                let on = f == filter
                Button {
                    guard !on else { return }
                    Haptics.shared.tick()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        filter = f
                    }
                } label: {
                    Text(f.name.sentenceCased)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? Palette.bg : Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background {
                            if on {
                                Capsule()
                                    .fill(Palette.ink)
                                    .matchedGeometryEffect(id: "bookFilter", in: filterPill)
                            }
                        }
                        .hitArea(top: 6, bottom: 6, sides: 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(f.name.sentenceCased)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .controlGlass(Capsule())
    }

    private var orderMenu: some View {
        Menu {
            Picker(String(localized: "Order"), selection: $order) {
                ForEach(BookOrder.allCases, id: \.self) { o in Text(o.name).tag(o) }
            }
        } label: {
            // Lit up while it isn't the usual order, so a reordered book doesn't look broken.
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(order == .progress ? Palette.ink : Palette.yellow)
                .frame(width: 36, height: 36)
                .controlGlass(Circle(), interactive: true)
                .hitArea(top: 4, bottom: 4, sides: 4)
        }
        .accessibilityLabel(String(localized: "Order"))
        .onChange(of: order) { Haptics.shared.tick() }
    }
}

/// Isolated `Equatable` list so switching tabs away from or back to BOOK without a new catch
/// skips the entire `ScrollView` and `LazyVStack` diff.
private struct BookIndexList: View, Equatable {
    nonisolated static func == (a: BookIndexList, b: BookIndexList) -> Bool {
        a.version == b.version
            && a.filter == b.filter
            && a.wide == b.wide
            && a.tall == b.tall
            && a.selectedModelId == b.selectedModelId
    }

    let version: Int
    let filter: DexFilter
    let wide: Bool
    let tall: Bool
    let selectedModelId: String?
    let snapshot: BookIndexCache.Snapshot
    let sections: BookIndexCache.Sections
    let catalog: FleetCatalog
    @State private var scrollWidth: CGFloat?

    private static let tallColumn: CGFloat = 560

    var body: some View {
        let stats = snapshot.stats
        ScrollView {
            LazyVStack(spacing: 9) {
                if !snapshot.caughtWraps.isEmpty, !sections.wraps.isEmpty {
                    WrapShelf(wraps: sections.wraps, caught: snapshot.latestByWrap, catalog: catalog)
                        .padding(.bottom, 6)
                }
                if !sections.hasVisibleModels {
                    emptyState
                } else {
                    ForEach(sections.regular) { m in row(m, stats: stats, latest: snapshot.latestByModel[m.id]) }
                    // Test, tourist-line and works stock live in sections of their own: they're
                    // passing through, seasonal or not for passengers, not rare.
                    if !sections.onTest.isEmpty {
                        sectionHeader("On test", color: Tier.onTest.color,
                                      note: sections.onTest.allSatisfy(\.trialOver)
                                      ? String(localized: "Past trials · not part of the fleet %")
                                      : String(localized: "Buses on trial · not part of the fleet %"))
                        ForEach(sections.onTest) { m in row(m, stats: stats, latest: snapshot.latestByModel[m.id]) }
                    }
                    if !sections.vintage.isEmpty {
                        sectionHeader("Vintage", color: Tier.vintage.color,
                                      note: String(localized: "Tourist lines on summer weekends · not part of the fleet %"))
                        ForEach(sections.vintage) { m in row(m, stats: stats, latest: snapshot.latestByModel[m.id]) }
                    }
                    // Shown from the start: hidden until the first catch, nobody could find
                    // them to go looking (#78).
                    if !sections.works.isEmpty {
                        sectionHeader("Works", color: Tier.works.color,
                                      note: String(localized: "Tramwaje Warszawskie's own cars · not part of the fleet %"))
                        ForEach(sections.works) { m in row(m, stats: stats, latest: snapshot.latestByModel[m.id]) }
                    }
                    // Models that have left Warsaw altogether: only once you've caught one, since
                    // there's nothing left to go looking for.
                    if !sections.gone.isEmpty {
                        sectionHeader("Retired", color: Palette.dim,
                                      note: String(localized: "No longer in Warsaw · not part of the fleet %"))
                        ForEach(sections.gone) { m in row(m, stats: stats, latest: snapshot.latestByModel[m.id]) }
                    }
                }
                Mono(catalog.sourceDisplay.uppercased(), size: 9, spacing: 0.06, color: Palette.faint)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 18)
            }
            .padding(.top, 16)
            .padding(.horizontal, 22)
            .frame(maxWidth: tall ? Self.tallColumn : .infinity)
            .frame(width: scrollWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Whole points only. A width a hair over (402.00000001) came back from the content a
        // rounding error wider, was set as its width again, and so on for ever: the app froze.
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { if $0 > 0 { scrollWidth = $0 } }
        .scrollIndicators(.hidden)
        .softTopEdge()
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: filter == .missing ? "checkmark.seal.fill" : "magnifyingglass")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(filter == .missing ? Palette.green : Palette.dim)
            Text(filter == .missing ? String(localized: "All caught up") : String(localized: "No models match this filter"))
                .font(TaborFont.grotesk(18, 650))
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
            Text(filter == .missing
                 ? String(localized: "You've caught at least a quarter of every model in Warsaw.")
                 : String(localized: "Try switching the filter above to see more models."))
                .font(TaborFont.grotesk(12.5))
                .foregroundStyle(Palette.sub)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 16)
    }

    private func sectionHeader(_ name: LocalizedStringKey, color: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Rectangle()
                .fill(Palette.hairline)
                .frame(height: 1)
                .padding(.bottom, 14)
            HStack(spacing: 7) {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                SectionHeading(name)
            }
            Text(note)
                .font(TaborFont.grotesk(12.5))
                .foregroundStyle(Palette.sub)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private func row(_ m: VehicleModel, stats: CollectionStats,
                     latest: (number: Int, sticker: String?, photo: String?)?) -> some View {
        BookLink(route: .model(m.id)) {
            DexRow(model: m, owned: stats.progress(model: m), latest: latest,
                   selected: selectedModelId == m.id)
        }
        .buttonStyle(RowPressStyle())
    }
}

/// Book index figures cached across filter/order toggles and off-screen saves so background
/// catch saves do zero `CollectionStats` / `VehicleSightings` work until BOOK is shown again.
private final class BookIndexCache {
    typealias LatestPicture = (number: Int, sticker: String?, photo: String?)

    struct WrapPicture {
        let modelId: String
        let sticker: String?
        let photo: String?
        let date: Date
    }

    struct Snapshot {
        var version = 0
        var stats = CollectionStats(sightings: [])
        var caughtWraps: Set<String> = []
        var latestByWrap: [String: WrapPicture] = [:]
        var latestByModel: [String: LatestPicture] = [:]
        var fleetCaught = 0
    }

    struct Sections {
        var version = 0
        var wraps: [Wrap] = []
        var regular: [VehicleModel] = []
        var onTest: [VehicleModel] = []
        var vintage: [VehicleModel] = []
        var works: [VehicleModel] = []
        var gone: [VehicleModel] = []
        var hasVisibleModels = false
    }

    private struct Fingerprint: Equatable {
        let count: Int
        let digest: Int
    }

    private struct SectionsKey: Equatable {
        let snapshotVersion: Int
        let filter: DexFilter
        let order: BookOrder
    }

    private var book: [Sighting] = []
    private var hasBook = false
    private var fingerprint: Fingerprint?
    private var sharedBookKey: Int?
    private var snapshotVersion = 0
    private var last = Snapshot()
    private var sectionsKey: SectionsKey?
    private var sectionsVersion = 0
    private var lastSections = Sections()

    @MainActor
    func resolve(queried: [Sighting], onScreen: Bool, catalog: FleetCatalog) -> Snapshot {
        // Fast O(1) path before scanning every SwiftData object for `isDeleted`: when `BookChores`
        // reports the exact same `bookKey` and count, nothing was added, edited or deleted.
        let bookState = BookState.shared
        if hasBook, fingerprint != nil, bookState.ready, sharedBookKey == bookState.bookKey, book.count == queried.count {
            return last
        }
        let hasDeleted = book.contains(where: { $0.isDeleted || $0.modelContext == nil })
        if onScreen || !hasBook || hasDeleted {
            book = queried
            hasBook = true
        }
        guard onScreen || hasDeleted || fingerprint == nil else {
            return last
        }
        let next = Self.fingerprint(for: book)
        if next == fingerprint, !hasDeleted {
            if bookState.ready { sharedBookKey = bookState.bookKey }
            return last
        }
        let t = CACurrentMediaTime()
        let stats = book.stats
        let pictures = VehicleSightings(book)
        var caughtWraps: Set<String> = []
        var latestByWrap: [String: WrapPicture] = [:]
        for s in book {
            guard let wrap = s.wrap else { continue }
            caughtWraps.insert(wrap)
            if let existing = latestByWrap[wrap] {
                if s.date > existing.date {
                    latestByWrap[wrap] = WrapPicture(modelId: s.modelId, sticker: s.stickerFile, photo: s.photoFile, date: s.date)
                }
            } else {
                latestByWrap[wrap] = WrapPicture(modelId: s.modelId, sticker: s.stickerFile, photo: s.photoFile, date: s.date)
            }
        }
        var latestByModel: [String: LatestPicture] = [:]
        for model in catalog.models {
            guard let v = stats.owned(modelId: model.id).max(by: { $0.lastSeen < $1.lastSeen }) else { continue }
            latestByModel[model.id] = (
                v.number,
                pictures.sticker(number: v.number, modelId: model.id),
                pictures.photo(number: v.number, modelId: model.id)
            )
        }
        snapshotVersion += 1
        last = Snapshot(
            version: snapshotVersion,
            stats: stats,
            caughtWraps: caughtWraps,
            latestByWrap: latestByWrap,
            latestByModel: latestByModel,
            fleetCaught: stats.fleetCaught(catalog: catalog)
        )
        fingerprint = next
        if bookState.ready { sharedBookKey = bookState.bookKey }
        TabTiming.step("bookCache", since: t)
        return last
    }

    func sections(for snapshot: Snapshot, filter: DexFilter, order: BookOrder, catalog: FleetCatalog) -> Sections {
        let key = SectionsKey(snapshotVersion: snapshot.version, filter: filter, order: order)
        if key == sectionsKey { return lastSections }
        let stats = snapshot.stats
        let rows = catalog.models.filter { m in
            switch filter {
            case .all: true
            case .bus: m.kind == .bus
            case .tram: m.kind == .tram
            // Prototype rule: under a quarter collected.
            case .missing: Double(stats.progress(model: m)) / Double(max(m.progressFleet, 1)) < 0.25
            }
        }
        let sorted = order.sort(rows, stats: stats)
        let regular = sorted.filter(\.regular)
        let onTest = sorted.filter(\.onTest)
        let vintage = sorted.filter(\.vintage)
        let works = sorted.filter(\.works)
        let gone = sorted.filter { $0.retiredOut && stats.ownedCount(modelId: $0.id) > 0 }
        let wraps = Wrap.shelf(catalog.wraps, caught: snapshot.caughtWraps).filter { w in
            switch filter {
            case .all, .missing: true
            case .bus: w.kind == .bus
            case .tram: w.kind == .tram
            }
        }
        sectionsVersion += 1
        lastSections = Sections(
            version: sectionsVersion,
            wraps: wraps,
            regular: regular,
            onTest: onTest,
            vintage: vintage,
            works: works,
            gone: gone,
            hasVisibleModels: !regular.isEmpty || !onTest.isEmpty || !vintage.isEmpty || !works.isEmpty || !gone.isEmpty
        )
        sectionsKey = key
        return lastSections
    }

    private static func fingerprint(for sightings: [Sighting]) -> Fingerprint {
        var hasher = Hasher()
        for s in sightings {
            hasher.combine(s.id)
            hasher.combine(s.number)
            hasher.combine(s.modelId)
            hasher.combine(s.date)
            hasher.combine(s.photoFile)
            hasher.combine(s.stickerFile)
            hasher.combine(s.cover)
            hasher.combine(s.wrap)
        }
        return Fingerprint(count: sightings.count, digest: hasher.finalize())
    }
}

struct DexRow: View {
    let model: VehicleModel
    let owned: Int
    var latest: (number: Int, sticker: String?, photo: String?)? = nil
    /// The page open beside the index, on a wide screen: edged in its tier's colour.
    var selected = false
    @Environment(\.wide) private var wide
    /// Inside the edge where the picked row is lit up.
    private var inset: Bool { wide }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.name)
                .font(TaborFont.grotesk(18, 650))
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Image(systemName: model.kind == .bus ? "bus.fill" : "tram.fill")
                    .font(.system(size: 11))
                    .accessibilityLabel(model.kind.name)
                Mono(detail, size: 10.5, spacing: 0, color: Palette.sub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 0)
                Mono(model.tier.name, size: 10, weight: 700, spacing: 0.04, color: model.tier.bar)
                    .fixedSize()
            }
            .foregroundStyle(Palette.sub)
            HStack(spacing: 10) {
                ProgressBar(fraction: Double(owned) / Double(max(model.progressFleet, 1)), color: model.tier.bar, height: 4)
                OwnedCount(owned: owned, fleet: model.progressFleet, size: 13)
            }
        }
        .padding(.vertical, 13)
        .padding(.horizontal, 15)
        // Room for the sticker: more where it sits inside the edge.
        .padding(.trailing, latest == nil ? 0 : inset ? 98 : 86)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        // Under the sticker, which peeks over the edge.
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(selected ? model.tier.color : .clear, lineWidth: 1.5))
        // Your latest catch of this model, peeking off the edge of the row.
        .overlay(alignment: .trailing) {
            if let latest {
                DieCut(number: latest.number, sticker: latest.sticker, photo: latest.photo, height: 62, tagSize: 11, maxPixel: ThumbStore.indexRow)
                    .frame(width: 96)
                    .rotationEffect(.degrees(stickerTilt(latest.number, range: 6)))
                    .offset(x: inset ? -8 : 6)
            }
        }
        .contentShape(Rectangle())
    }

    /// "2005—2016 · 9 BATCHES", or the number span for single-batch models.
    private var detail: String {
        let years = model.yearsDisplay ?? model.trialDisplay ?? String(localized: "YEAR ?")
        if model.batches.count > 1 { return String(localized: "\(years) · \(model.batches.count) BATCHES") }
        return "\(years) · \(model.rangeDisplay)"
    }
}

/// A way into a page from the index: pushed on a phone; on a wide screen the page opens
/// beside the index instead (`BookTab`).
struct BookLink<Label: View>: View {
    let route: BookRoute
    @ViewBuilder var label: () -> Label
    @Environment(\.wide) private var wide
    @Environment(Router.self) private var router

    var body: some View {
        if wide {
            Button { router.pick(route) } label: { label() }
        } else {
            NavigationLink(value: route) { label() }
        }
    }
}

/// Rows dim and shrink a touch under the finger. Silent: navigation doesn't click.
struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// "3/48" with the denominator dimmed.
struct OwnedCount: View {
    let owned: Int
    let fleet: Int
    var size: CGFloat = 13

    var body: some View {
        (Text("\(owned)").foregroundStyle(Palette.ink)
            + Text("/\(fleet)").foregroundStyle(Palette.faint))
            .font(TaborFont.mono(size, 700))
    }
}

extension Int {
    /// "2 836" — thin grouping like the design.
    var grouped: String { TaborFormat.grouped(self) }
}

/// The event wraps caught, and those still out or coming, newest first: the catch in it on foil,
/// or a slot to find it in. Each opens its vehicle's page, where the wraps are forms side by side.
private struct WrapShelf: View {
    let wraps: [Wrap]
    let caught: [String: BookIndexCache.WrapPicture]
    let catalog: FleetCatalog

    var body: some View {
        let caughtCount = wraps.filter { caught[$0.id] != nil }.count
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Event wraps") {
                Mono("\(caughtCount)/\(wraps.count)", size: 13, weight: 600, spacing: 0, color: Palette.foilInk)
                    .fixedSize()
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(wraps.reversed()) { w in card(w, caught: caught[w.id]) }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            Rectangle()
                .fill(Palette.hairline)
                .frame(height: 1)
                .padding(.top, 4)
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func card(_ w: Wrap, caught: BookIndexCache.WrapPicture?) -> some View {
        let modelId = caught?.modelId ?? catalog.match(number: w.number, kind: w.kind).suggested?.id
        let label = VStack(spacing: 8) {
            ZStack {
                if let caught {
                    DieCut(number: w.number, sticker: caught.sticker, photo: caught.photo, height: 66, tagSize: 11,
                           maxPixel: ThumbStore.indexRow, foil: true)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.foilInk.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                        .background(Palette.slot.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: w.symbol).font(.system(size: 17, weight: .bold))
                                Mono(FleetNumber.label(w.number), size: 13, weight: 600, spacing: 0, color: Palette.routeInk)
                            }
                            .foregroundStyle(Palette.foilInk)
                        }
                }
            }
            .frame(height: 76)
            Mono(w.nameDisplay, size: 11, weight: 600, spacing: 0, color: caught == nil ? Palette.routeInk : Palette.foilInk)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(width: 128)
        if let modelId {
            BookLink(route: .vehicle(modelId: modelId, number: w.number)) { label }
                .buttonStyle(StickerPressStyle(tilt: stickerTilt(w.number)))
                .accessibilityLabel(caught == nil ? Text("\(w.nameDisplay), \(String(w.number)): not caught yet")
                                                  : Text("\(w.nameDisplay), \(String(w.number)): caught"))
        } else {
            label
        }
    }
}
