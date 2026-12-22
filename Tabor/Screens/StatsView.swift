import SwiftUI

/// Caches period calculations and sticker lookups so switching tabs, paging calendar months,
/// or receiving the rendered share card never recomputes `PeriodStats`.
private final class StatsCache {
    struct Snapshot {
        let fingerprint: Int
        let records: [SightingRecord]
        let periods: [StatsPeriod]
        let firstDate: Date?
        let allDaysOut: Int
        let perDay: [Date: Int]
        let monthRange: ClosedRange<Date>
        let currentStreak: Int
        let pictures: VehicleSightings
        let periodStats: PeriodStats
        let rarestOwned: Int
    }

    private var fingerprint: Int?
    private var cachedPeriod: StatsPeriod?
    private var records: [SightingRecord] = []
    private var periods: [StatsPeriod] = [.all]
    private var firstDate: Date?
    private var allDaysOut = 0
    private var perDay: [Date: Int] = [:]
    private var monthRange: ClosedRange<Date> = Date.now...Date.now
    private var currentStreak = 0
    private var pictures = VehicleSightings([])
    private var periodStats: PeriodStats?
    private var rarestOwned = 0

    @MainActor
    func snapshot(sightings: [Sighting], period: StatsPeriod, catalog: FleetCatalog) -> Snapshot {
        let next = Self.fingerprint(for: sightings)
        if next != fingerprint {
            fingerprint = next
            let recs = sightings.map(\.record)
            records = recs
            let dates = recs.map(\.date)
            periods = StatsPeriod.available(dates, calendar: .current)
            firstDate = dates.min()
            let days = PeriodStats.perDay(recs)
            perDay = days
            allDaysOut = days.count
            let cal = Calendar.current
            let now = cal.dateInterval(of: .month, for: .now)?.start ?? .now
            let firstMonth = firstDate.flatMap { cal.dateInterval(of: .month, for: $0)?.start } ?? now
            monthRange = min(firstMonth, now)...now
            currentStreak = Streak.days(dates)
            pictures = VehicleSightings(sightings)
            cachedPeriod = nil
            periodStats = nil
        }
        let resolvedStats: PeriodStats
        if cachedPeriod != period || periodStats == nil {
            cachedPeriod = period
            let stats = PeriodStats(records, period: period, catalog: catalog)
            periodStats = stats
            rarestOwned = stats.records.rarest.map { r in
                let m = catalog.model(id: r.modelId)
                return Set(records.filter { $0.modelId == r.modelId && (m?.counts($0.number) ?? true) }.map(\.number)).count
            } ?? 0
            resolvedStats = stats
        } else if let cached = periodStats {
            resolvedStats = cached
        } else {
            resolvedStats = PeriodStats(records, period: period, catalog: catalog)
        }
        return Snapshot(fingerprint: next, records: records, periods: periods, firstDate: firstDate,
                        allDaysOut: allDaysOut, perDay: perDay, monthRange: monthRange,
                        currentStreak: currentStreak, pictures: pictures,
                        periodStats: resolvedStats, rarestOwned: rarestOwned)
    }

    @MainActor
    private static func fingerprint(for sightings: [Sighting]) -> Int {
        var hasher = Hasher()
        hasher.combine(sightings.count)
        hasher.combine(Calendar.current.startOfDay(for: .now))
        // `BookState` has hashed the same fields already, and this runs on every tap in here.
        if BookState.shared.ready {
            hasher.combine(BookState.shared.meKey)
            return hasher.finalize()
        }
        for s in sightings {
            hasher.combine(s.id)
            hasher.combine(s.number)
            hasher.combine(s.modelId)
            hasher.combine(s.date)
            hasher.combine(s.line)
            hasher.combine(s.district)
            hasher.combine(s.street)
            hasher.combine(s.temperature)
            hasher.combine(s.weatherCode)
            hasher.combine(s.photoFile)
            hasher.combine(s.stickerFile)
            hasher.combine(s.cover)
            hasher.combine(s.wrap)
            hasher.combine(s.pairedWith)
        }
        return hasher.finalize()
    }
}

/// Every number in the book, Flighty-passport style: a period to look at, the headline
/// totals, when and where you catch, your top models and lines, and the records.
struct StatsSheet: View {
    let sightings: [Sighting]
    let onOpen: (BookRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var path: [StatsRoute] = []
    /// Where in the comparison you were, back from a vehicle's page.
    @State private var spot: StatsSpot?
    @State private var period: StatsPeriod = .all
    @State private var tab: TopTab = .models
    @State private var month: Date?
    @State private var share: StatsShare?
    @State private var cache = StatsCache()
    @Namespace private var periodPill
    @Namespace private var tabPill
    private let catalog = Fleet.catalog

    private struct ShareKey: Equatable {
        let period: StatsPeriod
        let fingerprint: Int
    }

    enum TopTab: CaseIterable {
        case models, places, depots, vehicles

        var label: String {
            switch self {
            case .models: String(localized: "MODELS").sentenceCased
            case .places: String(localized: "PLACES").sentenceCased
            case .depots: String(localized: "DEPOTS").sentenceCased
            case .vehicles: String(localized: "VEHICLES").sentenceCased
            }
        }
    }

    var body: some View {
        let snap = cache.snapshot(sightings: sightings, period: period, catalog: catalog)
        let s = snap.periodStats

        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let first = snap.firstDate {
                        Mono("SINCE \(Self.dayMonthYear(first)) · \(snap.allDaysOut) DAYS OUT",
                             size: 11, color: Palette.sub)
                            .padding(.top, 10)
                            .padding(.horizontal, 22)
                    }

                    periodPicker(snap.periods)
                        .padding(.top, 12)

                    HeroCard(stats: s, isAll: period == .all)
                        .padding(.top, 14)
                        .padding(.horizontal, 22)

                    section(String(localized: "ACTIVITY"),
                            trailing: s.records.bestStreak.map { String(localized: "\($0.days)-DAY BEST STREAK") })
                    CalendarCard(perDay: snap.perDay, month: shownMonth(snap.records),
                                 range: snap.monthRange, onMonth: { month = $0 })
                        .padding(.horizontal, 22)

                    if s.catches > 0 {
                        section(String(localized: "WHEN YOU CATCH"))
                        WhenCard(hours: s.hours, weekdays: s.weekdays)
                            .padding(.horizontal, 22)

                        section(String(localized: "YOUR TOP"))
                        topTabs
                        TopList(rows: topRows(s, tab: tab))
                            .padding(.horizontal, 22)

                        if !s.topLines.isEmpty {
                            section(String(localized: "LINES"), trailing: String(localized: "\(s.lines) IN ALL"))
                            LinesGrid(lines: s.topLines)
                                .padding(.horizontal, 22)
                        }

                        if !s.operators.isEmpty {
                            section(String(localized: "WHO RUNS WHAT YOU CATCH"))
                            OperatorsCard(operators: s.operators, depots: s.depots, catalog: catalog)
                                .padding(.horizontal, 22)
                        }

                        section(String(localized: "RECORDS"))
                        RecordsView(records: s.records, pictures: snap.pictures, rarestOwned: snap.rarestOwned,
                                    currentStreak: snap.currentStreak, catalog: catalog, onOpen: onOpen)
                            .padding(.horizontal, 22)

                        if let share {
                            ShareLink(item: Image(uiImage: share.image), subject: Text(share.title), message: Text(share.message),
                                      preview: SharePreview(share.title, image: Image(uiImage: share.image))) {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.up").font(.system(size: 14, weight: .bold))
                                    Text(Self.shareLabel(period))
                                        .font(TaborFont.grotesk(16, 700))
                                }
                                .foregroundStyle(Palette.bg)
                                .frame(maxWidth: .infinity)
                                .frame(height: 54)
                                .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(StickerPressStyle())
                            .padding(.top, 28)
                            .padding(.horizontal, 22)
                        }
                    }
                }
                .padding(.bottom, 40)
                .fitScrollWidth()
            }
            .scrollIndicators(.hidden)
            .background(Palette.bg)
            .navigationTitle("Your stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { shareMenu }
                done
            }
            .navigationDestination(for: StatsRoute.self) { page($0, snap: snap).toolbar { done } }
        }
        .tint(Palette.yellow)
        .foregroundStyle(Palette.ink)
        .environment(\.colorScheme, .dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .onChange(of: period) { month = nil }
        .onChange(of: router.scannedStats, initial: true) { _, code in
            guard let code else { return }
            router.scannedStats = nil
            take(code, records: snap.records)
        }
        .onChange(of: router.statsBack?.id, initial: true) {
            guard let back = router.statsBack else { return }
            router.statsBack = nil
            spot = back.spot
            path = back.path
        }
        // Render the card up front so SHARE opens instantly.
        .task(id: ShareKey(period: period, fingerprint: snap.fingerprint)) {
            share = StatsShare.make(stats: s, period: period, sightings: sightings, catalog: catalog,
                                    pictures: snap.pictures)
        }
    }

    // MARK: Comparing

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
        }
    }

    private var shareMenu: some View {
        Menu {
            Button { path = [.code] } label: {
                Text("Show my QR code")
                Text("A friend scans it to see your stats")
                Image(systemName: "qrcode")
            }
            Button { path = [.scan(nil)] } label: {
                Text("Compare with a friend")
                Text("Scan their QR code")
                Image(systemName: "qrcode.viewfinder")
            }
            if let share {
                ShareLink(item: Image(uiImage: share.image), subject: Text(share.title), message: Text(share.message),
                          preview: SharePreview(share.title, image: Image(uiImage: share.image))) {
                    Text("Share a picture")
                    Text("For a story or a chat")
                    Image(systemName: "photo")
                }
            }
        } label: {
            Label(String(localized: "SHARE").sentenceCased, systemImage: "square.and.arrow.up")
        }
        .tint(Palette.yellow)
    }

    @ViewBuilder
    private func page(_ route: StatsRoute, snap: StatsCache.Snapshot) -> some View {
        switch route {
        case .code:
            StatsCodeView(periods: snap.periods, figures: { figures($0, snap.records) },
                          collection: { SharedStats.collection(of: snap.records, catalog: catalog) }, period: period)
        case .scan(let problem):
            StatsScanView(problem: problem, figures: { figures($0, snap.records) }) { compare($0, records: snap.records) }
        case .compare(let mine, let theirs):
            StatsCompareView(mine: mine, theirs: theirs, spot: spot) { open($0, from: $1) }
        case .vehicles(let mine, let theirs):
            StatsVehiclesView(mine: mine, theirs: theirs, spot: spot) { open($0, from: $1) }
        }
    }

    private func open(_ route: BookRoute, from spot: StatsSpot) {
        let path = path
        onOpen(route)
        router.returnToStats(path, at: spot)
    }

    private func figures(_ period: StatsPeriod, _ records: [SightingRecord]) -> SharedStats {
        SharedStats(PeriodStats(records, period: period, catalog: catalog), catalog: catalog)
    }

    /// Yours over the same stretch as theirs.
    private func compare(_ theirs: SharedStats, records: [SightingRecord]) {
        var mine = figures(theirs.period, records)
        mine.collection = SharedStats.collection(of: records, catalog: catalog)
        path.append(.compare(mine: mine, theirs: theirs))
    }

    /// A code the iPhone's Camera opened: straight to the comparison, or to what's wrong with it.
    private func take(_ code: String, records: [SightingRecord]) {
        path = []
        switch StatsCode.decode(code) {
        case .failure(let p): path = [.scan(ScanProblem(p))]
        case .success(let theirs):
            if theirs.catches > 0, theirs.sameFigures(as: figures(theirs.period, records)) { path = [.scan(.own)] }
            else { compare(theirs, records: records) }
        }
    }

    // MARK: Pieces

    private func periodPicker(_ periods: [StatsPeriod]) -> some View {
        SlidingPillBar(options: periods, selected: period, namespace: periodPill, title: Self.label) { p in
            period = p
        }
    }

    private var topTabs: some View {
        SlidingPillBar(options: TopTab.allCases, selected: tab, namespace: tabPill, title: \.label) { t in
            tab = t
        }
        .padding(.bottom, 10)
    }

    private func section(_ title: String, trailing: String? = nil) -> some View {
        SectionHeading(title.sentenceCased) {
            if let trailing { Mono(trailing, size: 10.5, weight: 600, color: Palette.yellow) }
        }
        .padding(.top, 28)
        .padding(.bottom, 10)
        .padding(.horizontal, 22)
    }

    private func topRows(_ s: PeriodStats, tab: TopTab) -> [TopList.Row] {
        switch tab {
        case .models:
            return s.topModels.map { m in
                let model = catalog.model(id: m.modelId)
                return TopList.Row(name: model?.name ?? m.modelId, count: m.catches,
                                   sub: model.map { String(localized: "\(m.owned) OF \($0.progressFleet)") } ?? "",
                                   color: model.map { $0.tier.bar } ?? Palette.sub,
                                   open: { onOpen(.model(m.modelId)) })
            }
        case .places:
            return s.topPlaces.map { TopList.Row(name: $0.name, count: $0.count, sub: String(localized: "CATCHES"), color: Palette.ink) }
        case .depots:
            return s.topDepots.map { TopList.Row(name: $0.name, count: $0.count, sub: String(localized: "VEHICLES"), color: Palette.ink) }
        case .vehicles:
            return s.topVehicles.map { v in
                let model = catalog.model(id: v.modelId)
                return TopList.Row(name: "#\(FleetNumber.label(v.number)) \(model?.name ?? "")", count: v.times,
                                   sub: v.times == 1 ? String(localized: "SEEN ONCE") : String(localized: "SEEN \(v.times)×"),
                                   color: model.map { $0.tier.bar } ?? Palette.sub,
                                   open: { onOpen(.vehicle(modelId: v.modelId, number: v.number)) })
            }
        }
    }

    // MARK: Months

    private func monthStart(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: date)?.start ?? date
    }

    /// The month the calendar opens on: the period's own, else the latest with a catch.
    private func shownMonth(_ records: [SightingRecord]) -> Date {
        if let month { return month }
        let cal = Calendar.current
        if case .month(let y, let m) = period, let d = cal.date(from: DateComponents(year: y, month: m, day: 1)) { return d }
        let inPeriod = records.filter { period.contains($0.date, calendar: cal) }.map(\.date)
        return monthStart(inPeriod.max() ?? .now)
    }

    // MARK: Words

    static func label(_ p: StatsPeriod) -> String {
        switch p {
        case .all: return String(localized: "ALL TIME").sentenceCased
        case .year(let y): return String(y)
        case .month(let y, let m):
            let name = monthName(m)
            return y == Calendar.current.component(.year, from: .now) ? name : "\(name) \(y)"
        }
    }

    static func monthName(_ m: Int) -> String {
        var cal = Calendar.current
        cal.locale = .app
        return firstUppercased(cal.standaloneMonthSymbols[m - 1])
    }

    static func firstUppercased(_ s: String) -> String {
        guard let first = s.first else { return s }
        return String(first).uppercased(with: .app) + s.dropFirst()
    }

    private static func shareLabel(_ p: StatsPeriod) -> String {
        p == .all ? String(localized: "SHARE YOUR STATS").sentenceCased : String(localized: "Share your \(label(p))")
    }

    static func dayMonthYear(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.abbreviated).year().locale(.app)).uppercased(with: .app)
    }

    static func dayMonth(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.abbreviated).locale(.app)).uppercased(with: .app)
    }
}

// MARK: - Bits

struct SlidingPillBar<Option: Hashable>: View {
    let options: [Option]
    let selected: Option
    let namespace: Namespace.ID
    let title: (Option) -> String
    let onSelect: (Option) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    let on = option == selected
                    Button {
                        guard !on else { return }
                        Haptics.shared.tick()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                            onSelect(option)
                        }
                    } label: {
                        Text(title(option))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(on ? Palette.bg : Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 12)
                            .background {
                                if on {
                                    Capsule().fill(Palette.ink).matchedGeometryEffect(id: "pill", in: namespace)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .controlGlass(Capsule())
            .padding(.horizontal, 22)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }
}

private struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
    }
}

/// A fleet number on its tier's colour, like the book's tags.
struct TierNumber: View {
    let number: Int
    let tier: Tier
    var size: CGFloat = 11

    var body: some View {
        Text(FleetNumber.label(number))
            .font(TaborFont.mono(size, 700))
            .foregroundStyle(tier == .legendary ? Palette.ink : Palette.bg)
            .padding(.horizontal, size * 0.5)
            .padding(.vertical, size * 0.1)
            .background(tier == .common ? Palette.paper : tier.color, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// "3.0%", one decimal under 10% so the first few hundred catches visibly move it.
func fleetShareText(_ v: Double, signed: Bool = false) -> String {
    let pct = FloatingPointFormatStyle<Double>.Percent().locale(.app)
    let text: String
    if v <= 0 { text = 0.0.formatted(pct.precision(.fractionLength(0))) }
    else if v < 0.001 { text = "<" + 0.001.formatted(pct.precision(.fractionLength(1))) }
    else if v < 0.1 { text = v.formatted(pct.precision(.fractionLength(1))) }
    else { text = v.formatted(pct.precision(.fractionLength(0))) }
    return signed && v > 0 ? "+" + text : text
}

// MARK: - Hero

private struct HeroCard: View {
    let stats: PeriodStats
    let isAll: Bool

    var body: some View {
        let s = stats
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.catches.formatted())
                            .font(TaborFont.grotesk(76, 500))
                            .em(-0.04, size: 76)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .contentTransition(.numericText())
                        Mono("CATCHES", size: 10.5, weight: 500, spacing: 0.12, color: Palette.sub)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(fleetShareText(s.fleetShare, signed: !isAll))
                            .font(TaborFont.mono(26, 700))
                            .foregroundStyle(Palette.yellow)
                            .contentTransition(.numericText())
                        Mono("OF WARSAW'S FLEET", size: 10, weight: 500, spacing: 0.1, color: Palette.sub)
                    }
                    .padding(.bottom, 4)
                }
                tiles
                if s.wraps > 0 { wrapsLine(s.wraps) }
                if s.buses + s.trams > 0 { split }
            }
        }
    }

    /// Forms caught in an event wrap: rare enough to say on their own, in foil.
    private func wrapsLine(_ n: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .bold))
            Mono(n == 1 ? String(localized: "1 VEHICLE IN AN EVENT WRAP") : String(localized: "\(n) VEHICLES IN EVENT WRAPS"),
                 size: 10.5, weight: 700, spacing: 0.1, color: Palette.foilDeep)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.foilDeep)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background { Foil().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) }
    }

    private var tiles: some View {
        let s = stats
        let items: [(String, String)] = [
            (s.newVehicles.formatted(), isAll ? String(localized: "VEHICLES") : String(localized: "NEW VEHICLES")),
            (isAll ? s.models.formatted() : s.newModels.formatted(), isAll ? String(localized: "MODELS") : String(localized: "NEW MODELS")),
            (s.daysOut.formatted(), String(localized: "DAYS OUT")),
            (s.lines.formatted(), String(localized: "LINES")),
            (s.depots.formatted(), String(localized: "DEPOTS")),
            ((s.records.bestStreak?.days ?? 0).formatted(), String(localized: "BEST STREAK")),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 3), spacing: 1) {
            ForEach(items.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 3) {
                    Text(items[i].0)
                        .font(TaborFont.mono(20, 700))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    Mono(items[i].1, size: 9, spacing: 0.1, color: Palette.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
                .background(Palette.slot)
            }
        }
        .background(Palette.hairline)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.hairline))
    }

    /// Buses against trams, like Flighty's domestic / international bar.
    private var split: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let total = Double(stats.buses + stats.trams)
                HStack(spacing: 2) {
                    if stats.buses > 0 {
                        Rectangle().fill(Palette.ink).frame(width: max(4, (geo.size.width - 2) * Double(stats.buses) / total))
                    }
                    if stats.trams > 0 { Rectangle().fill(Palette.radar) }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Palette.ink).frame(width: 6, height: 6)
                    Mono("\(stats.buses) BUSES", size: 10, spacing: 0.08, color: Palette.ink)
                }
                Spacer()
                HStack(spacing: 6) {
                    Mono("\(stats.trams) TRAMS", size: 10, spacing: 0.08, color: Palette.radar)
                    Circle().fill(Palette.radar).frame(width: 6, height: 6)
                }
            }
        }
    }
}

// MARK: - Calendar

private struct CalendarCard: View {
    let perDay: [Date: Int]
    let month: Date
    let range: ClosedRange<Date>
    let onMonth: (Date) -> Void

    var body: some View {
        var cal = Calendar.current
        cal.locale = .app
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let best = max(perDay.values.max() ?? 1, 1)
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let order = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 }
        let dates = (0..<days).compactMap { cal.date(byAdding: .day, value: $0, to: month) }
        let monthTotal = dates.reduce(0) { $0 + (perDay[$1] ?? 0) }
        let monthDays = dates.filter { (perDay[$0] ?? 0) > 0 }.count

        return Card {
            VStack(spacing: 12) {
                HStack {
                    arrow("chevron.left", to: cal.date(byAdding: .month, value: -1, to: month))
                    Spacer()
                    Text(StatsSheet.firstUppercased(month.formatted(.dateTime.month(.wide).year().locale(.app))))
                        .font(TaborFont.grotesk(15, 650))
                        .foregroundStyle(Palette.ink)
                    Spacer()
                    arrow("chevron.right", to: cal.date(byAdding: .month, value: 1, to: month))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                    ForEach(order, id: \.self) { i in
                        Mono(symbols[i].uppercased(with: .app), size: 9.5, color: Palette.dim)
                    }
                    ForEach(0..<lead, id: \.self) { _ in Color.clear.frame(height: 36) }
                    ForEach(dates, id: \.self) { d in
                        cell(d, count: perDay[d] ?? 0, best: best, cal: cal)
                    }
                }
                HStack {
                    Mono(monthDays == 1 ? String(localized: "\(monthTotal) CATCHES · 1 DAY") : String(localized: "\(monthTotal) CATCHES · \(monthDays) DAYS"),
                         size: 10, color: Palette.sub)
                    Spacer()
                    legend
                }
            }
        }
    }

    private func arrow(_ symbol: String, to target: Date?) -> some View {
        let ok = target.map { range.contains($0) } ?? false
        return Button {
            guard let target else { return }
            Haptics.shared.tick()
            withAnimation(.snappy) { onMonth(target) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(ok ? Palette.sub : Palette.ghost)
                .frame(width: 36, height: 30)
                .hitArea(top: 7, bottom: 7, sides: 4)
        }
        .buttonStyle(.plain)
        .disabled(!ok)
    }

    /// Four shades of yellow, relative to your busiest day.
    static func level(_ count: Int, best: Int) -> Int {
        count == 0 ? 0 : min(4, max(1, Int((Double(count) / Double(best) * 4).rounded(.up))))
    }

    static func fill(_ level: Int) -> Color {
        switch level {
        case 0: Palette.thumb
        case 4: Palette.yellow
        default: Palette.yellow.opacity(0.25 * Double(level))
        }
    }

    private func cell(_ d: Date, count: Int, best: Int, cal: Calendar) -> some View {
        let level = Self.level(count, best: best)
        return Text(String(cal.component(.day, from: d)))
            .font(TaborFont.mono(11, 600))
            .foregroundStyle(level >= 3 ? Palette.bg : count > 0 ? Palette.ink : Palette.faint)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Self.fill(level), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if cal.isDateInToday(d) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Palette.ink, lineWidth: 1.5)
                }
            }
    }

    private var legend: some View {
        HStack(spacing: 3) {
            Mono("LESS", size: 9, color: Palette.dim).padding(.trailing, 2)
            ForEach(0..<5, id: \.self) { l in
                RoundedRectangle(cornerRadius: 3).fill(Self.fill(l)).frame(width: 10, height: 10)
            }
            Mono("MORE", size: 9, color: Palette.dim).padding(.leading, 2)
        }
    }
}

// MARK: - When

struct WhenCard: View {
    let hours: [Int]
    let weekdays: [Int]

    var body: some View {
        var cal = Calendar.current
        cal.locale = .app
        let peakHour = hours.indices.max { hours[$0] < hours[$1] } ?? 0
        let peakDay = weekdays.max() ?? 0
        let order = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 }
        let topDays = order.filter { weekdays[$0] == peakDay && peakDay > 0 }
            .map { cal.standaloneWeekdaySymbols[$0] }

        return Card {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    header(String(localized: "Your hour: \(Self.hourName(peakHour))"),
                           String(localized: "\(hours[peakHour]) CATCHES"))
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(0..<24, id: \.self) { h in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(h == peakHour ? Palette.yellow : hours[h] > 0 ? Palette.sub : Palette.track)
                                .frame(height: max(3, 64 * Double(hours[h]) / Double(max(hours[peakHour], 1))))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 64, alignment: .bottom)
                    HStack {
                        ForEach(["00", "06", "12", "18", "23"], id: \.self) { t in
                            Mono(t, size: 9, color: Palette.dim)
                            if t != "23" { Spacer() }
                        }
                    }
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    header(topDays.count == 1 ? String(localized: "Your day: \(topDays[0])")
                           : String(localized: "Your days: \(topDays.joined(separator: ", "))"),
                           topDays.count == 1 ? String(localized: "\(peakDay) CATCHES") : String(localized: "\(peakDay) EACH"))
                    HStack(alignment: .bottom, spacing: 8) {
                        ForEach(order, id: \.self) { i in
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(weekdays[i] == peakDay && peakDay > 0 ? Palette.yellow : weekdays[i] > 0 ? Palette.sub : Palette.track)
                                    .frame(height: max(3, 50 * Double(weekdays[i]) / Double(max(peakDay, 1))))
                                Mono(cal.veryShortStandaloneWeekdaySymbols[i].uppercased(with: .app), size: 9.5, color: Palette.sub)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 70, alignment: .bottom)
                }
            }
        }
    }

    private func header(_ title: String, _ trailing: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(TaborFont.grotesk(18, 650))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer()
            Mono(trailing, size: 10, color: Palette.sub)
        }
    }

    /// "4 PM" or "16", as the phone writes hours.
    static func hourName(_ h: Int) -> String {
        let d = Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: .now) ?? .now
        return d.formatted(.dateTime.hour().locale(.app))
    }
}

// MARK: - Top lists

private struct TopList: View {
    struct Row {
        let name: String
        let count: Int
        let sub: String
        let color: Color
        var open: (() -> Void)? = nil
    }

    let rows: [Row]

    var body: some View {
        let top = max(rows.first?.count ?? 1, 1)
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { i in
                    let r = rows[i]
                    if let open = r.open {
                        Button(action: open) { row(r, rank: i + 1, top: top) }
                            .buttonStyle(RowPressStyle())
                    } else {
                        row(r, rank: i + 1, top: top)
                    }
                    if i < rows.count - 1 { Rectangle().fill(Palette.hairline).frame(height: 1).padding(.horizontal, 16) }
                }
            }
        }
        .animation(.snappy, value: rows.map(\.name))
    }

    private func row(_ r: Row, rank: Int, top: Int) -> some View {
        HStack(spacing: 10) {
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    Mono("\(rank)", size: 11, color: Palette.dim).frame(width: 14, alignment: .leading)
                    Circle().fill(r.color).frame(width: 8, height: 8)
                    Text(r.name)
                        .font(TaborFont.grotesk(15, 500))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(r.count.formatted()).font(TaborFont.mono(13, 700))
                }
                HStack(spacing: 10) {
                    ProgressBar(fraction: Double(r.count) / Double(top), color: r.color, height: 4)
                    Mono(r.sub, size: 9.5, color: Palette.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .fixedSize()
                }
                .padding(.leading, 24)
            }
            if r.open != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.faint)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }
}

private struct LinesGrid: View {
    let lines: [RankedItem]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(lines.prefix(6), id: \.name) { l in
                // Warsaw's tram lines are 1–79; everything else is a bus.
                let tram = Int(l.name).map { $0 < 100 } ?? false
                // No stack spacing: HStack's even split left a 3-digit line too little room on
                // 390 pt phones and wrapped it onto two rows (#71). The number never wraps; the
                // count shrinks first.
                HStack(spacing: 0) {
                    Text(l.name)
                        .font(TaborFont.mono(14, 700))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Palette.bg)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tram ? Palette.radar : Palette.ink, in: RoundedRectangle(cornerRadius: 6))
                    Spacer(minLength: 6)
                    Mono("×\(l.count)", size: 12, weight: 600, color: Palette.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(12)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
            }
        }
    }
}

private struct OperatorsCard: View {
    let operators: [RankedItem]
    let depots: Int
    let catalog: FleetCatalog

    private static let colors = [Palette.ink, Palette.radar, Palette.green, Palette.violet, Palette.brass, Palette.red]

    var body: some View {
        let total = Double(operators.reduce(0) { $0 + $1.count })
        let allOperators = Set(catalog.models.flatMap { $0.batches.compactMap(\.operator) }).count
        Card {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { geo in
                    let width = geo.size.width - 2 * Double(operators.count - 1)
                    HStack(spacing: 2) {
                        ForEach(operators.indices, id: \.self) { i in
                            Rectangle().fill(color(i))
                                .frame(width: max(3, width * Double(operators[i].count) / total))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(operators.indices, id: \.self) { i in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(color(i)).frame(width: 8, height: 8)
                            Text(operators[i].name)
                                .font(TaborFont.grotesk(13, 500))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 2)
                            Mono("\(operators[i].count)", size: 11, weight: 600, color: Palette.sub)
                        }
                    }
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
                Mono("\(operators.count) OF \(allOperators) OPERATORS · \(depots) OF \(catalog.depots.count) DEPOTS",
                     size: 10, color: Palette.sub)
            }
        }
    }

    private func color(_ i: Int) -> Color { Self.colors[i % Self.colors.count] }
}

// MARK: - Records

private struct RecordsView: View {
    let records: StatsRecords
    let pictures: VehicleSightings
    let rarestOwned: Int
    let currentStreak: Int
    let catalog: FleetCatalog
    let onOpen: (BookRoute) -> Void

    struct Item: Identifiable {
        let id: String
        let label: String
        let value: String
        let detail: String
        let foot: String
        var open: BookRoute? = nil
    }

    var body: some View {
        VStack(spacing: 10) {
            if let r = records.rarest, let model = catalog.model(id: r.modelId) {
                wide(String(localized: "RAREST"), number: r.number, model: model,
                     detail: String(localized: "\(model.tier.name) · \(rarestOwned) OF \(model.progressFleet)"), detailColor: model.tier.bar)
            }
            if let m = records.mostSeen, let model = catalog.model(id: m.modelId) {
                wide(String(localized: "MOST SEEN"), number: m.number, model: model,
                     detail: String(localized: "SEEN \(m.times)×"), detailColor: Palette.sub)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(items) { item in
                    // A plain view when there's nothing to open: a disabled button would grey it out.
                    if let route = item.open {
                        Button { onOpen(route) } label: { tile(item) }
                            .buttonStyle(RowPressStyle())
                    } else {
                        tile(item)
                    }
                }
            }
        }
    }

    private var items: [Item] {
        let r = records
        let temp = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(.app)
        var out: [Item] = []
        func name(_ s: SightingRecord) -> String { "#\(FleetNumber.label(s.number)) \(catalog.model(id: s.modelId)?.name ?? "")" }
        func route(_ s: SightingRecord) -> BookRoute { .vehicle(modelId: s.modelId, number: s.number) }
        if let day = r.busiestDay {
            out.append(Item(id: "busiest", label: String(localized: "BUSIEST DAY"), value: r.busiestCount.formatted(),
                            detail: String(localized: "catches on \(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(.app)))"),
                            foot: r.busiestTies.first.map { String(localized: "AND AGAIN ON \(StatsSheet.dayMonth($0))") } ?? ""))
        }
        if let run = r.bestStreak {
            let short = { (d: Date) in d.formatted(.dateTime.day().month(.abbreviated).locale(.app)) }
            out.append(Item(id: "streak", label: String(localized: "BEST STREAK"),
                            value: run.days == 1 ? String(localized: "1 day") : String(localized: "\(run.days) days"),
                            detail: run.days == 1 ? short(run.start) : "\(short(run.start)) – \(short(run.end))",
                            foot: String(localized: "NOW: \(currentStreak)")))
        }
        if let o = r.oldest {
            out.append(Item(id: "oldest", label: String(localized: "OLDEST"), value: String(o.year), detail: name(o.record),
                            foot: footer(o.record), open: route(o.record)))
        }
        if let n = r.newest, n.record != r.oldest?.record {
            out.append(Item(id: "newest", label: String(localized: "NEWEST"), value: String(n.year), detail: name(n.record),
                            foot: footer(n.record), open: route(n.record)))
        }
        if let c = r.coldest, let t = c.temperature {
            out.append(Item(id: "coldest", label: String(localized: "COLDEST"), value: t.formatted(temp) + "°", detail: name(c),
                            foot: when(c), open: route(c)))
        }
        if let w = r.warmest, let t = w.temperature, w != r.coldest {
            out.append(Item(id: "warmest", label: String(localized: "WARMEST"), value: t.formatted(temp) + "°", detail: name(w),
                            foot: when(w), open: route(w)))
        }
        if let f = r.first {
            out.append(Item(id: "first", label: String(localized: "FIRST CATCH"),
                            value: f.date.formatted(.dateTime.hour().minute().locale(.app)), detail: name(f),
                            foot: [StatsSheet.dayMonth(f.date), f.district?.uppercased(with: .app)].compactMap { $0 }.joined(separator: " · "),
                            open: route(f)))
        }
        if let age = r.averageAge {
            let years = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1)).locale(.app)
            out.append(Item(id: "age", label: String(localized: "AVERAGE AGE"),
                            value: String(localized: "\(age.formatted(years)) yrs"),
                            detail: String(localized: "of what you've caught"),
                            foot: r.fleetAverageAge.map { String(localized: "WARSAW: \($0.formatted(years))") } ?? ""))
        }
        return out
    }

    private func when(_ s: SightingRecord) -> String {
        "\(StatsSheet.dayMonth(s.date)) · \(s.date.formatted(.dateTime.hour().minute().locale(.app)))"
    }

    /// Who runs it and where it lives: "MZA · WORONICZA".
    private func footer(_ s: SightingRecord) -> String {
        guard let b = catalog.model(id: s.modelId)?.batch(containing: s.number) else { return "" }
        return [b.operator, b.depotName.isEmpty ? nil : b.depotName].compactMap { $0?.uppercased(with: .app) }.joined(separator: " · ")
    }

    private func tile(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Mono(item.label, size: 9.5, weight: 500, spacing: 0.12, color: Palette.sub)
            Text(item.value)
                .font(TaborFont.mono(24, 700))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(item.detail)
                .font(TaborFont.grotesk(12.5))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 6) {
                Mono(item.foot, size: 9.5, color: Palette.sub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if item.open != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .padding(14)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
    }

    private func wide(_ label: String, number: Int, model: VehicleModel, detail: String, detailColor: Color) -> some View {
        Button { onOpen(.vehicle(modelId: model.id, number: number)) } label: {
            HStack(spacing: 14) {
                StickerArt(number: number, modelId: model.id, pictures: pictures)
                    .frame(width: 112, height: 80)
                VStack(alignment: .leading, spacing: 4) {
                    Mono(label, size: 10.5, weight: 500, spacing: 0.12, color: Palette.sub)
                    Text(model.name).font(TaborFont.grotesk(17, 600)).lineLimit(1).minimumScaleFactor(0.8)
                    HStack(spacing: 6) {
                        TierNumber(number: number, tier: model.tier)
                        Mono(detail, size: 10, weight: 600, color: detailColor).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
        }
        .buttonStyle(RowPressStyle())
    }
}

/// A vehicle's sticker, or its photo on white card stock, or an empty slot.
private struct StickerArt: View {
    let number: Int
    let modelId: String
    let pictures: VehicleSightings

    var body: some View {
        let sticker = pictures.sticker(number: number, modelId: modelId)
        let photo = pictures.photo(number: number, modelId: modelId)
        let wrapped = pictures.inWrap(number: number, modelId: modelId)
        if let sticker, let img = PhotoStore.thumbnail(sticker, maxPixel: 400) {
            Image(uiImage: img).resizable().scaledToFit()
                .modifier(FoilIf(on: wrapped, image: Image(uiImage: img), width: 2.5, animated: false))
                .shadow(color: .black.opacity(0.5), radius: 3, y: 3)
        } else if photo != nil {
            CatchPhoto(file: photo, maxPixel: 400)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(4)
                .background(wrapped ? AnyShapeStyle(LinearGradient(colors: Palette.foil, startPoint: .topLeading, endPoint: .bottomTrailing))
                                    : AnyShapeStyle(Palette.paper),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            EmptySlot(label: FleetNumber.label(number))
        }
    }
}

// MARK: - Share card

/// The period as a story-sized card: the headline number over a pile of your rarest stickers.
struct StatsShare {
    let image: UIImage
    let title: String
    let message: String

    @MainActor
    static func make(stats: PeriodStats, period: StatsPeriod, sightings: [Sighting], catalog: FleetCatalog,
                     pictures: VehicleSightings) -> StatsShare? {
        guard stats.catches > 0 else { return nil }
        let card = StatsShareCard(stats: stats, period: period,
                                  stickers: stickers(period: period, sightings: sightings, pictures: pictures, catalog: catalog),
                                  pictures: pictures, catalog: catalog)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3 // 360×640 pt → 1080×1920 px, a story.
        guard let image = renderer.uiImage else { return nil }
        let title = StatsShareCard.heading(period)
        let message = String(localized: "\(stats.catches) buses and trams caught, \(fleetShareText(stats.fleetShare, signed: period != .all)) of Warsaw's fleet 🚌 — TABOR")
        return StatsShare(image: image, title: title, message: ShareInvite.stats.message(message))
    }

    /// Up to five stickers from the period, rarest model first.
    @MainActor
    private static func stickers(period: StatsPeriod, sightings: [Sighting], pictures: VehicleSightings,
                                 catalog: FleetCatalog) -> [(Int, Tier, UIImage)] {
        var seen = Set<String>()
        var vehicles: [(sighting: Sighting, model: VehicleModel)] = []
        for s in sightings where s.pairedWith == nil && period.contains(s.date, calendar: .current) {
            guard seen.insert("\(s.modelId)#\(s.number)").inserted, let model = catalog.model(id: s.modelId) else { continue }
            vehicles.append((s, model))
        }
        vehicles.sort { a, b in
            a.model.fleet != b.model.fleet ? a.model.fleet < b.model.fleet : a.sighting.date < b.sighting.date
        }
        var out: [(Int, Tier, UIImage)] = []
        for (s, model) in vehicles {
            guard let file = pictures.sticker(number: s.number, modelId: s.modelId),
                  let img = PhotoStore.thumbnail(file, maxPixel: 700) else { continue }
            out.append((s.number, model.tier, img))
            if out.count == 5 { break }
        }
        return out
    }
}

private struct StatsShareCard: View {
    let stats: PeriodStats
    let period: StatsPeriod
    let stickers: [(Int, Tier, UIImage)]
    let pictures: VehicleSightings
    let catalog: FleetCatalog

    static func heading(_ p: StatsPeriod) -> String {
        p == .all ? String(localized: "MY TABOR") : String(localized: "MY \(StatsSheet.label(p).uppercased(with: .app))")
    }

    var body: some View {
        let s = stats
        let rarest = s.records.rarest.flatMap { r in catalog.model(id: r.modelId).map { (r, $0) } }
        VStack(alignment: .leading, spacing: 0) {
            ShareHeader {
                Mono(dateLine, size: 10.5, color: Palette.sub)
            }
            VStack(alignment: .leading, spacing: 2) {
                Mono(Self.heading(period), size: 11, weight: 600, spacing: 0.14, color: Palette.yellow)
                Text(s.catches.formatted())
                    .font(TaborFont.grotesk(92, 700))
                    .em(-0.045, size: 92)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("buses and trams caught")
                    .font(TaborFont.grotesk(22))
                    .foregroundStyle(Palette.routeInk)
            }
            .padding(.top, 12)

            pile
                .frame(height: 214)
                .padding(.top, 6)

            Spacer(minLength: 8)

            grid(rarest: rarest?.1)

            Rectangle().fill(Palette.hairline).frame(height: 1)
                .padding(.top, 12)
                .padding(.bottom, 10)

            // The rarest catch beside the QR code, wrapping within its height rather than pushing the
            // code off the bottom of the story.
            HStack(alignment: .bottom, spacing: 12) {
                if let rarest {
                    Mono([String(localized: "RAREST: \(rarest.1.name.uppercased(with: .app))"), rarest.0.line.map { String(localized: "LINE \($0)") }]
                        .compactMap { $0 }.joined(separator: " · "), size: 10, color: Palette.sub)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .lineSpacing(3)
                }
                Spacer(minLength: 0)
                ShareQR()
            }
        }
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(width: 360, height: 640, alignment: .topLeading)
        .background {
            ZStack {
                Palette.bg
                RadialGradient(stops: [
                    .init(color: Palette.yellow.opacity(0.18), location: 0),
                    .init(color: Palette.yellow.opacity(0.05), location: 0.48),
                    .init(color: Palette.yellow.opacity(0), location: 1),
                ], center: .init(x: 0.5, y: 0.44), startRadius: 8, endRadius: 245)
            }
        }
        .supporterRim()
        .environment(\.colorScheme, .dark)
    }

    private var dateLine: String {
        switch period {
        case .all: String(localized: "WARSAW · ALL TIME")
        case .year(let y): String(localized: "WARSAW · \(String(y))")
        case .month(let y, let m):
            String(localized: "WARSAW · \(Calendar.current.date(from: DateComponents(year: y, month: m))?.formatted(.dateTime.month(.abbreviated).year().locale(.app)).uppercased(with: .app) ?? "")")
        }
    }

    /// The rarest in the middle, the others tucked around it.
    private var pile: some View {
        let spots: [(x: Double, y: Double, w: Double, tilt: Double)] = [
            (0, 0, 192, -2), (-92, -56, 148, -7), (92, -60, 144, 6), (-86, 58, 138, 4), (88, 56, 144, -5),
        ]
        return ZStack {
            ForEach(Array(stickers.enumerated()).reversed(), id: \.offset) { i, s in
                let spot = spots[i]
                Image(uiImage: s.2).resizable().scaledToFit()
                    .frame(width: spot.w, height: spot.w * 0.7)
                    .shadow(color: .black.opacity(0.55), radius: 5, y: 4)
                    .rotationEffect(.degrees(spot.tilt))
                    .offset(x: spot.x, y: spot.y)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func grid(rarest: VehicleModel?) -> some View {
        let s = stats
        let isAll = period == .all
        var items: [(String, String, Color)] = [
            (s.newVehicles.formatted(), isAll ? String(localized: "VEHICLES") : String(localized: "NEW VEHICLES"), Palette.ink),
            ((isAll ? s.models : s.newModels).formatted(), isAll ? String(localized: "MODELS") : String(localized: "NEW MODELS"), Palette.ink),
            (fleetShareText(s.fleetShare, signed: !isAll), String(localized: "OF THE FLEET"), Palette.yellow),
            (String(localized: "\(s.records.bestStreak?.days ?? 0)d"), String(localized: "BEST STREAK"), Palette.ink),
            (s.topLines.first?.name ?? "–", String(localized: "TOP LINE"), Palette.ink),
        ]
        if let rarest {
            let models = catalog.models.filter { $0.tier == rarest.tier && !$0.retiredOut }
            let caught = models.reduce(0) { total, model in
                total + model.numbersInService.count { pictures.count(number: $0, modelId: model.id) > 0 }
            }
            let fleet = models.reduce(0) { $0 + $1.inService }
            items.append(("\(caught)/\(fleet)", rarest.tier.name, rarest.tier.bar))
        } else {
            items.append((s.daysOut.formatted(), String(localized: "DAYS OUT"), Palette.ink))
        }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 3), spacing: 1) {
            ForEach(items.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 2) {
                    Text(items[i].0).font(TaborFont.grotesk(21, 700)).foregroundStyle(items[i].2)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Mono(items[i].1, size: 9, color: Palette.sub).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.horizontal, 10)
                .background(Palette.card)
            }
        }
        .background(Palette.hairline)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
    }
}
