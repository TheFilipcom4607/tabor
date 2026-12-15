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
    @Query private var sightings: [Sighting]
    @State private var filter: DexFilter = .all
    @AppStorage("bookOrder") private var order: BookOrder = .progress
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall
    @Environment(Router.self) private var router
    private let catalog = Fleet.catalog

    var body: some View {
        let stats = sightings.stats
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
        let pictures = VehicleSightings(sightings)

        VStack(alignment: .leading, spacing: 0) {
            // A phone's width on a tall screen: one row stretched across it is mostly empty bar.
            VStack(alignment: .leading, spacing: 0) {
                TopBar {
                    Mono("YOUR BOOK", size: 12, spacing: 0.16)
                } trailing: {
                    // Same count as the widget: the total leaves vintage, test and works stock out, so the count must too.
                    Mono("\(stats.fleetCaught(catalog: catalog).grouped) / \(catalog.totalFleet.grouped)", size: 12)
                }
                ScreenTitle(text: String(localized: "Warsaw rolling stock"))
                    .padding(.top, 14)
                    .padding(.horizontal, 22)
            }
            .wideColumn(tall, width: Self.tallColumn)

            ScrollView {
                LazyVStack(spacing: 9) {
                    // Event wraps first: a set of their own, each only out for a few weeks. Hidden
                    // until the first one's caught: before that it's a row of slots for wraps most
                    // people never had a chance at.
                    let caughtWraps = Set(sightings.compactMap(\.wrap))
                    let wraps = Wrap.shelf(catalog.wraps, caught: caughtWraps).filter { w in
                        switch filter {
                        case .all, .missing: true
                        case .bus: w.kind == .bus
                        case .tram: w.kind == .tram
                        }
                    }
                    if !caughtWraps.isEmpty, !wraps.isEmpty {
                        WrapShelf(wraps: wraps, sightings: sightings, catalog: catalog)
                            .padding(.bottom, 8)
                    }
                    ForEach(sorted.filter(\.regular)) { m in row(m, stats: stats, pictures: pictures) }
                    // Test, tourist-line and works stock live in sections of their own: they're
                    // passing through, seasonal or not for passengers, not rare.
                    let onTest = sorted.filter(\.onTest)
                    if !onTest.isEmpty {
                        sectionHeader(.onTest, note: onTest.allSatisfy(\.trialOver)
                            ? String(localized: "PAST TRIALS · NOT PART OF THE FLEET %")
                            : String(localized: "BUSES ON TRIAL · NOT PART OF THE FLEET %"))
                        ForEach(onTest) { m in row(m, stats: stats, pictures: pictures) }
                    }
                    let vintage = sorted.filter(\.vintage)
                    if !vintage.isEmpty {
                        sectionHeader(.vintage, note: String(localized: "TOURIST LINES ON SUMMER WEEKENDS · NOT PART OF THE FLEET %"))
                        ForEach(vintage) { m in row(m, stats: stats, pictures: pictures) }
                    }
                    // Shown from the start: hidden until the first catch, nobody could find
                    // them to go looking (#78).
                    let works = sorted.filter(\.works)
                    if !works.isEmpty {
                        sectionHeader(.works, note: String(localized: "TRAMWAJE WARSZAWSKIE'S OWN CARS · NOT PART OF THE FLEET %"))
                        ForEach(works) { m in row(m, stats: stats, pictures: pictures) }
                    }
                    // Models that have left Warsaw altogether: only once you've caught one, since
                    // there's nothing left to go looking for.
                    let gone = sorted.filter { $0.retiredOut && stats.ownedCount(modelId: $0.id) > 0 }
                    if !gone.isEmpty {
                        sectionHeader(String(localized: "RETIRED"), color: Palette.dim,
                                      note: String(localized: "NO LONGER IN WARSAW · NOT PART OF THE FLEET %"))
                        ForEach(gone) { m in row(m, stats: stats, pictures: pictures) }
                    }
                    Mono(catalog.sourceDisplay.uppercased(), size: 9, spacing: 0.06, color: Palette.faint)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 18)
                }
                .padding(.top, 10)
                .padding(.horizontal, 22)
                .frame(maxWidth: tall ? Self.tallColumn : .infinity)
                .fitScrollWidth()
            }
            .scrollIndicators(.hidden)
            .softTopEdge()
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 8) {
                    if #available(iOS 26, *) {
                        filters
                            .controlSize(.large)
                            .padding(3)
                            .glassEffect(.regular, in: Capsule())
                        orderMenu
                            .glassEffect(.regular.interactive(), in: Circle())
                    } else {
                        filters
                        orderMenu
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 2)
                .wideColumn(tall, width: Self.tallColumn)
                .background {
                    LinearGradient(colors: [Palette.bg, Palette.bg.opacity(0.65), .clear],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .taborScreen()
    }

    private static let tallColumn: CGFloat = 560

    private var filters: some View {
        Picker("YOUR BOOK", selection: $filter) {
            ForEach(DexFilter.allCases, id: \.self) { f in
                Text(f.name.capitalized).tag(f)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: filter) { Haptics.shared.tick() }
    }

    private var orderMenu: some View {
        Menu {
            Picker(String(localized: "Order"), selection: $order) {
                ForEach(BookOrder.allCases, id: \.self) { o in Text(o.name).tag(o) }
            }
        } label: {
            // Lit up while it isn't the usual order, so a reordered book doesn't look broken.
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(order == .progress ? Palette.ink : Palette.yellow)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel(String(localized: "Order"))
        .onChange(of: order) { Haptics.shared.tick() }
    }

    private func sectionHeader(_ tier: Tier, note: String) -> some View {
        sectionHeader(tier.name, color: tier.color, note: note)
    }

    private func sectionHeader(_ name: String, color: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Mono(name, size: 10.5, weight: 700, spacing: 0.14, color: color)
            Mono(note, size: 9.5, color: Palette.faint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 18)
        .padding(.bottom, 2)
    }

    private func row(_ m: VehicleModel, stats: CollectionStats, pictures: VehicleSightings) -> some View {
        BookLink(route: .model(m.id)) {
            DexRow(model: m, owned: stats.progress(model: m), latest: latestSticker(m.id, stats: stats, pictures: pictures),
                   selected: wide && router.bookPath.first == .model(m.id))
        }
        .buttonStyle(RowPressStyle())
    }

    private func latestSticker(_ modelId: String, stats: CollectionStats,
                               pictures: VehicleSightings) -> (number: Int, sticker: String?, photo: String?)? {
        guard let v = stats.owned(modelId: modelId).max(by: { $0.lastSeen < $1.lastSeen }) else { return nil }
        return (v.number, pictures.sticker(number: v.number, modelId: modelId), pictures.photo(number: v.number, modelId: modelId))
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
    var grouped: String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        // No-break, so "2 673" never splits across a line end.
        f.groupingSeparator = "\u{00A0}"
        return f.string(from: NSNumber(value: self)) ?? String(self)
    }
}

/// The event wraps caught, and those still out or coming, newest first: the catch in it on foil,
/// or a slot to find it in. Each opens its vehicle's page, where the wraps are forms side by side.
private struct WrapShelf: View {
    let wraps: [Wrap]
    let sightings: [Sighting]
    let catalog: FleetCatalog

    var body: some View {
        let caught = Dictionary(sightings.compactMap { s in s.wrap.map { ($0, s) } }) { a, b in a.date > b.date ? a : b }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Event wraps")
                    .font(TaborFont.grotesk(18, 650))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Mono("\(wraps.filter { caught[$0.id] != nil }.count)/\(wraps.count)", size: 13, weight: 600, spacing: 0, color: Palette.foilInk)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(wraps.reversed()) { w in card(w, caught: caught[w.id]) }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func card(_ w: Wrap, caught: Sighting?) -> some View {
        let modelId = caught?.modelId ?? catalog.match(number: w.number, kind: w.kind).suggested?.id
        let label = VStack(spacing: 8) {
            ZStack {
                if let caught {
                    DieCut(number: w.number, sticker: caught.stickerFile, photo: caught.photoFile, height: 66, tagSize: 11,
                           maxPixel: 300, foil: true)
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
