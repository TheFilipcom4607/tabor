import SwiftData
import SwiftUI

enum StickerSort: String {
    case number = "NUMBER", date = "DATE"

    var name: String {
        switch self {
        case .number: String(localized: "NUMBER", comment: "Sort stickers by")
        case .date: String(localized: "DATE", comment: "Sort stickers by")
        }
    }
}

struct ModelPageView: View {
    let modelId: String
    /// This model's catches only: the page shows nothing else, and going through the whole
    /// book on each redraw (the bounce of a sticker just stuck in is two) cost more the
    /// bigger the book got.
    @Query private var sightings: [Sighting]
    @State private var sort: StickerSort = .number
    @AppStorage("huntTargets") private var huntTargets = HuntTargets()
    @AppStorage("huntFilter") private var huntFilter: HuntFilter = .uncaught
    /// The vehicle picked for deletion, waiting for confirmation.
    @State private var deleting: Int?
    /// The sticker just stuck in, bouncing once it's scrolled into view.
    @State private var landed: Int?
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router
    /// Beside the index on a wide screen, where there's nothing to go back to.
    @Environment(\.wide) private var wide

    init(modelId: String) {
        self.modelId = modelId
        _sightings = Query(filter: #Predicate<Sighting> { $0.modelId == modelId })
    }

    var body: some View {
        if let model = Fleet.catalog.model(id: modelId) {
            content(model)
        } else {
            missingModel
        }
    }

    /// A catch whose model a fleet update dropped (retired, or renamed by ZTM): a way back,
    /// not a dead end.
    private var missingModel: some View {
        VStack(alignment: .leading, spacing: 0) {
            TopBar {
                if !wide {
                    BookBackButton(title: String(localized: "BACK").sentenceCased)
                }
            } trailing: { EmptyView() }
            ScreenTitle(text: String(localized: "Model not in the fleet data"))
                .padding(.top, 16)
                .padding(.horizontal, 22)
            Text("ZTM no longer lists this model, so it has no page in the book. Your catches of it are still saved.")
                .font(TaborFont.grotesk(14))
                .foregroundStyle(Palette.sub)
                .padding(.top, 8)
                .padding(.horizontal, 22)
        }
        .taborScreen()
    }

    private func content(_ model: VehicleModel) -> some View {
        let stats = sightings.stats
        let owned = stats.owned(modelId: model.id)
        let ownedByNumber = Dictionary(uniqueKeysWithValues: owned.map { ($0.number, $0) })
        // Today's fleet, as the fleet % counts it; retired catches go in a section of their own.
        let counted = owned.filter { model.counts($0.number) }.count
        let retiredCaught = owned.filter { model.isRetired($0.number) }.map(\.number)
        let pictures = VehicleSightings(sightings)

        return VStack(alignment: .leading, spacing: 0) {
            TopBar {
                if !wide {
                    BookBackButton(title: String(localized: "All models"))
                }
            } trailing: {
                HStack(spacing: 8) {
                    StarButton(modelId: model.id, chip: false, glass: true)
                    Button {
                        Haptics.shared.tick()
                        withAnimation(.snappy) { sort = sort == .number ? .date : .number }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(TaborFont.system(13, 600))
                            Text(sort.name.sentenceCased)
                                .font(TaborFont.system(13, 600))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(sort == .number ? Palette.ink : Palette.yellow)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .controlGlass(Capsule(), tint: sort == .date ? Palette.yellow.opacity(0.14) : nil, interactive: true)
                        .hitArea(top: 4, bottom: 4, sides: 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "SORT: \(sort.name)"))
                }
            }

            // Tags above the name (as on the share card), so the name and the subtitle get
            // the full width instead of wrapping and truncating next to the pill.
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: model.kind == .bus ? "bus.fill" : "tram.fill")
                        .font(TaborFont.system(13, 600))
                        .foregroundStyle(Palette.sub)
                        .accessibilityLabel(model.kind.name)
                    TierPill(tier: model.tier, fleet: model.fleet)
                    Spacer(minLength: 6)
                    if !model.retiredOut, counted < model.inService {
                        showOnMapButton(model, haveSome: !owned.isEmpty)
                    }
                }
                // One line at full size, else one line a little smaller, else wrap on spaces.
                ViewThatFits(in: .horizontal) {
                    title(model.name, size: 27).lineLimit(1)
                    title(model.name, size: 23).lineLimit(1)
                    title(model.name, size: 25).lineLimit(2)
                }
                .padding(.top, 10)
                Mono(subtitle(model), size: 11, spacing: 0.1, color: Palette.sub)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)
            .padding(.horizontal, 22)
            .padding(.bottom, 14)

            if let place = model.whereToFind {
                Group {
                    if model.onTest, !model.trialOver {
                        TrialWhere(model: model, place: place)
                    } else {
                        Mono(place, size: 10.5, spacing: 0.1, color: model.tier.color)
                    }
                }
                // Wraps rather than shrinking away: a test bus's lines and dates run long.
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 22)
                .padding(.top, -6)
                .padding(.bottom, 12)
            }
            if let going = leavingLine(model) {
                DepartureInfoButton(info: going.info) {
                    Mono(text: Text(going.text) + Text(verbatim: " ") + Text(Image(systemName: "info.circle")),
                         size: 10.5, weight: 400, spacing: 0.1, color: Palette.hiVis)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hitArea(top: 8, bottom: 8, sides: 6)
                }
                .padding(.horizontal, 22)
                .padding(.top, -6)
                .padding(.bottom, 12)
            }

            HStack(spacing: 11) {
                ProgressBar(fraction: Double(counted) / Double(max(model.progressFleet, 1)), color: model.tier.bar)
                OwnedCount(owned: counted, fleet: model.progressFleet)
            }
            .padding(.horizontal, 22)
            // The scroll's soft top edge makes up the rest of the gap.
            .padding(.bottom, 4)

            ScrollViewReader { reader in
                ScrollView {
                    // One lazy stack of rows, not a lazy grid per batch: scrolled to a catch far down,
                    // the nested grids guessed their heights, and a sticker redrawn mid-way (its bounce)
                    // threw the page back up or to the bottom (TestFlight, 123N #2158).
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Starts below the soft top edge so the first hairline and specs never open faded.
                        if let spread = model.spread {
                            specsRow(spread, kind: model.kind)
                        }
                        // Today's fleet, batch by batch: a batch that has all left is only in RETIRED.
                        let shown = model.batches.enumerated().filter { !model.inService($0.element).isEmpty }
                        ForEach(shown, id: \.offset) { i, batch in
                            let numbers = model.inService(batch)
                            let hasAbove = i != shown.first?.offset || model.spread != nil
                            sectionDivider(top: hasAbove ? 16 : 0)
                            batchHeader(batch, numbers: numbers, have: numbers.filter { ownedByNumber[$0] != nil }.count,
                                        trial: model.trialDisplay, drive: model.drive(of: batch))
                                .padding(.bottom, 10)
                            stickerRows(ordered(numbers, owned: ownedByNumber), grid: i) { n in
                                if let v = ownedByNumber[n] {
                                    sticker(n, model: model, timesSeen: v.timesSeen, pictures: pictures)
                                } else {
                                    // Its page has things to read before it's caught: specs, notes.
                                    Button { router.bookPath.append(.vehicle(modelId: model.id, number: n)) } label: {
                                        EmptySlot(label: FleetNumber.label(n)).frame(height: Self.cell)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !model.retired.isEmpty {
                            let hasAbove = !shown.isEmpty || model.spread != nil
                            sectionDivider(top: hasAbove ? 16 : 0)
                            // Uncaught retired vehicles stay hidden: slots you could never fill.
                            DepartureInfoButton(info: DepartureInfo.retiredSection(model)) {
                                retiredHeader(count: model.retired.count, have: retiredCaught.count)
                            }
                            .padding(.bottom, retiredCaught.isEmpty ? 0 : 10)
                            stickerRows(ordered(retiredCaught, owned: ownedByNumber), grid: Self.retiredGrid) { n in
                                sticker(n, model: model, timesSeen: ownedByNumber[n]?.timesSeen ?? 1, pictures: pictures)
                            }
                        }
                        let strays = owned.filter { v in !model.numbers.contains(v.number) }
                        if !strays.isEmpty {
                            let hasAbove = !shown.isEmpty || !model.retired.isEmpty || model.spread != nil
                            sectionDivider(top: hasAbove ? 16 : 0)
                            Mono("NOT IN ZTM DATABASE · ADDED BY YOU", size: 10.5, spacing: 0.06, color: Palette.sub)
                                .padding(.bottom, 10)
                            stickerRows(strays.map(\.number), grid: Self.strays) { n in
                                sticker(n, model: model, timesSeen: ownedByNumber[n]?.timesSeen ?? 1, pictures: pictures)
                            }
                        }
                    }
                    .padding(.top, Self.softEdge)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                    .fitScrollWidth()
                }
                .scrollIndicators(.hidden)
                .softTopEdge(Self.softEdge)
                // A catch just stuck in: down to it, wherever its batch is, rather than the top (#51).
                .task(id: router.landing) {
                    guard let n = router.landing, let row = row(of: n, model: model, owned: owned) else { return }
                    // Cleared so coming back from a vehicle page doesn't scroll again, but only at the
                    // end: it's the task's id, and changing it cancels the task.
                    defer { router.landing = nil }
                    // The reveal has gone by now (`Router.revealGone`); a beat for the page to settle.
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) { reader.scrollTo(row, anchor: .center) }
                    try? await Task.sleep(for: .milliseconds(450))
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.5)) { landed = n }
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { landed = nil }
                }
            }
        }
        .taborScreen()
        // String(n): a fleet number is an id, never "1,075".
        .confirmationDialog(deleting.map { Text("Delete #\(FleetNumber.label($0)) from your book?") } ?? Text(verbatim: ""),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            if let n = deleting {
                let count = pictures.count(number: n, modelId: model.id)
                Button(count > 1 ? "Delete all \(count) sightings" : "Delete it", role: .destructive) { delete(n, model: model) }
            }
        } message: {
            Text("Its photos and sticker go too; the rest of your book stays. Shots saved to Photos stay. This can't be undone.")
        }
    }

    /// Long-press a caught sticker to take it out of the book.
    private func deleteButton(_ number: Int) -> some View {
        Button("Delete from book", systemImage: "trash", role: .destructive) {
            // Let the menu finish closing, or the dialog has nothing to present from.
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                deleting = number
            }
        }
    }

    private func delete(_ number: Int, model: VehicleModel) {
        sightings.filter { $0.number == number && $0.modelId == model.id }.forEach(context.deleteSighting)
        try? context.save()
        deleting = nil
        Haptics.shared.nope()
    }

    private static let softEdge: CGFloat = 16
    private static let cell: CGFloat = 104, columns = 3
    /// The strays' grid, after the batches.
    private static let strays = -1
    /// The retired vehicles' grid, between the batches and the strays.
    private static let retiredGrid = -2

    /// One row of stickers, the scroll's target for a catch in it.
    private struct Row: Hashable {
        let grid: Int, index: Int
    }

    /// Numbers three to a row, each row its own item in the lazy stack.
    private func stickerRows(_ numbers: [Int], grid: Int, @ViewBuilder cell: @escaping (Int) -> some View) -> some View {
        let rows = stride(from: 0, to: numbers.count, by: Self.columns).map { Array(numbers[$0..<min($0 + Self.columns, numbers.count)]) }
        return ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
            HStack(spacing: 11) {
                ForEach(0..<Self.columns, id: \.self) { c in
                    Group {
                        if c < row.count { cell(row[c]) } else { Color.clear.frame(height: Self.cell) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, r == 0 ? 0 : 11)
            .id(Row(grid: grid, index: r))
        }
    }

    private func sticker(_ n: Int, model: VehicleModel, timesSeen: Int, pictures: VehicleSightings) -> some View {
        // A button, not a NavigationLink: a link steals the long press the delete menu needs.
        Button { router.bookPath.append(.vehicle(modelId: model.id, number: n)) } label: {
            DieCut(number: n, sticker: pictures.sticker(number: n, modelId: model.id),
                   photo: pictures.photo(number: n, modelId: model.id), maxPixel: ThumbStore.page,
                   foil: pictures.pictured(number: n, modelId: model.id)?.wrap != nil) {
                // Caught in an event wrap: a form of its own, marked on the tag.
                if pictures.inWrap(number: n, modelId: model.id) {
                    Image(systemName: "sparkles")
                        .font(TaborFont.system(9, 700))
                        .foregroundStyle(Palette.foilInk)
                }
                if timesSeen > 1 {
                    Mono("×\(timesSeen)", size: 9.5, spacing: 0, color: Palette.stickerCount)
                }
            }
            .frame(height: Self.cell)
            .scaleEffect(landed == n ? 1.12 : 1)
        }
        .buttonStyle(StickerPressStyle(tilt: stickerTilt(n)))
        .contextMenu { deleteButton(n) }
    }

    /// The row a caught number's sticker is in, laid out as the page draws it.
    private func row(of n: Int, model: VehicleModel, owned: [OwnedVehicle]) -> Row? {
        guard owned.contains(where: { $0.number == n }) else { return nil }
        let byNumber = Dictionary(uniqueKeysWithValues: owned.map { ($0.number, $0) })
        if model.isRetired(n) {
            let caught = owned.map(\.number).filter(model.isRetired)
            return ordered(caught, owned: byNumber).firstIndex(of: n).map { Row(grid: Self.retiredGrid, index: $0 / Self.columns) }
        }
        if let i = model.batches.firstIndex(where: { $0.numbers.contains(n) }) {
            return ordered(model.inService(model.batches[i]), owned: byNumber).firstIndex(of: n).map { Row(grid: i, index: $0 / Self.columns) }
        }
        // In the order the strays' rows draw them.
        return owned.filter { !model.numbers.contains($0.number) }.firstIndex { $0.number == n }
            .map { Row(grid: Self.strays, index: $0 / Self.columns) }
    }

    /// Length, drive and room, from the city's open data; each column only if it's known. A model
    /// the city lists under several types shows each drive and the range of the rest.
    private func specsRow(_ s: SpecsSpread, kind: VehicleKind) -> some View {
        let drives = s.drives.isEmpty && kind == .tram ? [ModelSpecs.Drive.electric] : s.drives
        let airCon: String? = switch s.airCon {
        case .all?: String(localized: "Air-conditioned")
        case .none?: String(localized: "No air-con")
        case .some?: String(localized: "Some air-conditioned")
        case nil: nil
        }
        let metres = FloatingPointFormatStyle<Double>(locale: .app).precision(.fractionLength(0...1))
        // A third of the screen is too narrow for big text: one under the other then.
        let row = type.isHuge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return row {
            if let m = s.metres {
                StatTile(label: String(localized: "LENGTH"), value: "\(span(m) { $0.formatted(metres) }) m",
                         valueSize: 17, caption: s.floor?.name, stretch: true).content
            }
            if !drives.isEmpty {
                // One drive a line: "ELECTRIC / DIESEL" on one would shrink to fit a third of the screen.
                let labels = drives.map { $0 == .cng || $0 == .lng ? $0.name : $0.name.sentenceCased }
                StatTile(label: String(localized: "DRIVE"), value: labels.joined(separator: "\n"),
                         valueSize: 17, valueLines: drives.count, caption: airCon, stretch: true).content
            }
            if let places = s.places {
                StatTile(label: String(localized: "PASSENGERS"), value: span(places) { "\($0)" }, valueSize: 17,
                         caption: s.seats.map { String(localized: "\(span($0) { "\($0)" }) seated") }, stretch: true).content
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "18", or "10.5—12" where the vehicles differ. Word joiners keep a range on one line:
    /// "siedzących: 25—29" otherwise broke before the dash on a 390 pt phone.
    private func span<T>(_ r: ClosedRange<T>, _ show: (T) -> String) -> String {
        r.lowerBound == r.upperBound ? show(r.lowerBound) : "\(show(r.lowerBound))\u{2060}—\u{2060}\(show(r.upperBound))"
    }

    private func subtitle(_ m: VehicleModel) -> String {
        // The ZTM type code is what's painted in the depot books; the operator tells you where to look.
        var parts = [String]()
        if let code = m.code, code != m.name { parts.append(code.uppercased()) }
        parts.append(m.operators.prefix(2).joined(separator: " / ").uppercased())
        if let years = m.yearsDisplay { parts.append(years) }
        return parts.joined(separator: " · ")
    }

    private func title(_ name: String, size: CGFloat) -> some View {
        Text(name)
            .font(TaborFont.grotesk(size, 700))
            .em(-0.03, size: size)
    }

    private func sectionDivider(top: CGFloat) -> some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(height: 1)
            .padding(.top, top)
            .padding(.bottom, 13)
    }

    /// "2022 BATCH · R-3 MOKOTÓW · 4209—4282" with how much of it you have; green once complete.
    /// The drive goes after the year when the model has more than one.
    /// `numbers`: the batch's vehicles still in service.
    private func batchHeader(_ b: Batch, numbers: [Int], have: Int, trial: String?, drive: ModelSpecs.Drive?) -> some View {
        let year = b.year.map { String(localized: "\(String($0)) BATCH") } ?? trial ?? String(localized: "YEAR UNKNOWN")
        let done = have == numbers.count
        return HStack(spacing: 8) {
            Mono([year, drive?.name ?? "", b.placeDisplay, NumberSpan.display(numbers)].filter { !$0.isEmpty }.joined(separator: " · "),
                 size: 10.5, spacing: 0.06, color: Palette.sub)
                .lineLimit(type.isHuge ? 3 : type.isBig ? 2 : 1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            if done {
                Image(systemName: "checkmark")
                    .font(TaborFont.system(9, 800))
                    .foregroundStyle(Palette.green)
            }
            Mono("\(have)/\(numbers.count)", size: 10.5, weight: done ? 700 : 500, spacing: 0.04,
                 color: done ? Palette.green : have > 0 ? Palette.sub : Palette.dim)
                .fixedSize()
        }
    }

    /// "RETIRED · LEFT WARSAW" with how many of them you caught before they went.
    private func retiredHeader(count: Int, have: Int) -> some View {
        HStack(spacing: 8) {
            Mono("RETIRED · LEFT WARSAW", size: 10.5, spacing: 0.06, color: Palette.sub)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Image(systemName: "info.circle")
                .font(TaborFont.system(10, 600))
                .foregroundStyle(Palette.sub)
            Spacer(minLength: 0)
            Mono("\(have)/\(count)", size: 10.5, weight: have > 0 ? 500 : 400, spacing: 0.04,
                 color: have > 0 ? Palette.sub : Palette.dim)
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hitArea(top: 10, bottom: 10, sides: 4)
    }

    /// "54 LEAVING WARSAW ON 30 NOV", or "17 ON THEIR LAST RUNS · LEAVING WARSAW SOON" once the
    /// day has gone by.
    private func leavingLine(_ m: VehicleModel) -> (text: String, info: DepartureInfo)? {
        let going = m.leaving.map { l in (l, l.numbers.filter { !m.isRetired($0) }) }.filter { !$0.1.isEmpty }
        guard let (l, numbers) = going.first else { return nil }
        let past = Leaving.isPast(l.until)
        if past { return (String(localized: "\(numbers.count) ON THEIR LAST RUNS · LEAVING WARSAW SOON"), .leaving(l, past: true)) }
        let day = Leaving.date(l.until).map { $0.formatted(.dateTime.day().month(.abbreviated).locale(.app)).uppercased(with: .app) } ?? l.until
        return (String(localized: "\(numbers.count) LEAVING WARSAW ON \(day)"), .leaving(l, past: false))
    }

    /// Owned first (as the design shows), then the rest, by number or catch date.
    /// Adds the model to HUNT's filter and goes to where it's running (#45).
    private func showOnMapButton(_ model: VehicleModel, haveSome: Bool) -> some View {
        Button {
            Haptics.shared.tick()
            huntTargets = huntTargets.adding(model)
            // MISSING hides a model you already have, so it would show nothing.
            if haveSome, huntFilter == .newModels { huntFilter = .uncaught }
            router.showOnHunt(model.id)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(TaborFont.system(11, 600))
                // In big text there's room for the icon only.
                if !type.isBig {
                    Text("Show on map")
                        .font(TaborFont.system(12.5, 600))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(Palette.radar)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .controlGlass(Capsule(), tint: Palette.radar.opacity(0.16), interactive: true)
            .hitArea(top: 7, bottom: 7, sides: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show on the HUNT map")
    }

    private func ordered(_ numbers: [Int], owned: [Int: OwnedVehicle]) -> [Int] {
        let have = numbers.filter { owned[$0] != nil }
        let rest = numbers.filter { owned[$0] == nil }
        switch sort {
        case .number: return have.sorted() + rest.sorted()
        case .date: return have.sorted { owned[$0]!.lastSeen > owned[$1]!.lastSeen } + rest.sorted()
        }
    }
}

/// Where a test bus runs, with the lines it was meant for swapped for the one it's on right
/// now while it's out: "ON LINE 519 NOW · 3–4 WEEKS FROM 16 NOV 2026". Its own view, so a
/// poll redraws this line, not the page; and off screen it doesn't read the feed at all.
private struct TrialWhere: View {
    let model: VehicleModel
    let place: String
    @Environment(\.tabActive) private var tabActive
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // Off CATCH and HUNT the feed stops after a minute: an older snapshot says nothing about now.
        let feed = tabActive ? LiveFleetService.shared.fresh(maxAge: 120) : nil
        let lines = Array(Set(model.numbers.compactMap { feed?.vehicle(number: $0, kind: model.kind)?.line })).sorted()
        if lines.isEmpty {
            Mono(place, size: 10.5, spacing: 0.1, color: model.tier.color)
        } else {
            let now = Text("ON LINE \(lines.joined(separator: ", ")) NOW").font(TaborFont.mono(10.5 * TaborFont.scale(type, for: 10.5), 700).fixed).foregroundStyle(Palette.radar)
            let rest = model.whereToFindBesidesLines.map { Text(verbatim: " · \($0)") } ?? Text(verbatim: "")
            Mono(text: now + rest, size: 10.5, weight: 400, spacing: 0.1, color: model.tier.color)
        }
    }
}
