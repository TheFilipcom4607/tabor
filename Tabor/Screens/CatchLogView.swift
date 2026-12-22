import SwiftData
import SwiftUI

/// ME's look at the diary: your last few catches, newest first, and the way into all of them.
struct CatchLogSection: View {
    let sightings: [Sighting]
    /// One per sighting, in the same order (`CatchLog.marks`): ME works them out with the rest
    /// of its figures, once per change of the book.
    var marks: [CatchLog.Mark]? = nil
    @Environment(Router.self) private var router
    @State private var showAll = false

    static let preview = 3

    var body: some View {
        let resolvedMarks = (marks?.count == sightings.count ? marks : nil) ?? CatchLog.marks(sightings.map(\.record))
        let shown = Array(sightings.prefix(Self.preview))
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading("Catch log") {
                SectionChevronLink("Full log") { showAll = true }
            }
            .padding(.bottom, 6)
            // `sightings` comes newest first.
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                CatchLogRow(sighting: s, mark: resolvedMarks[i], showsDay: true) {
                    router.openVehicle(modelId: s.modelId, number: s.number)
                }
                if i < shown.count - 1 {
                    Rectangle().fill(Palette.hairline).frame(height: 1)
                }
            }
        }
        .sheet(isPresented: $showAll) {
            CatchLogSheet(sightings: sightings, marks: resolvedMarks) { s in
                showAll = false
                router.openVehicle(modelId: s.modelId, number: s.number)
            }
        }
    }
}

/// Caches day grouping for `CatchLogSheet` so switching filter pills never re-groups the book.
private final class CatchLogCache {
    private var fingerprint: Int?
    private var days: [(day: Date, indices: [Int])] = []

    func days(for sightings: [Sighting]) -> [(day: Date, indices: [Int])] {
        let next = Self.fingerprint(for: sightings)
        if next == fingerprint { return days }
        fingerprint = next
        days = CatchLog.days(sightings.map(\.date))
        return days
    }

    private static func fingerprint(for sightings: [Sighting]) -> Int {
        var hasher = Hasher()
        hasher.combine(sightings.count)
        for s in sightings {
            hasher.combine(s.id)
            hasher.combine(s.number)
            hasher.combine(s.modelId)
            hasher.combine(s.date)
            hasher.combine(s.line)
            hasher.combine(s.district)
            hasher.combine(s.street)
            hasher.combine(s.wrap)
            hasher.combine(s.photoFile)
            hasher.combine(s.stickerFile)
        }
        return hasher.finalize()
    }
}

/// Every catch, by day, newest first. A row opens its vehicle's page.
struct CatchLogSheet: View {
    let sightings: [Sighting]
    var marks: [CatchLog.Mark]? = nil
    let onOpen: (Sighting) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var filter: Filter = .all
    @State private var cache = CatchLogCache()
    @Namespace private var filterPill
    private let catalog = Fleet.catalog

    enum Filter: CaseIterable {
        case all, new, bus, tram

        var label: String {
            switch self {
            case .all: String(localized: "ALL").sentenceCased
            case .new: String(localized: "burst.new", defaultValue: "NEW", comment: "Burst summary tile: vehicles new to the book").sentenceCased
            case .bus: String(localized: "filter.bus", defaultValue: "BUS", comment: "Book filter: buses only").sentenceCased
            case .tram: String(localized: "filter.tram", defaultValue: "TRAM", comment: "Book filter: trams only").sentenceCased
            }
        }
    }

    var body: some View {
        let resolvedMarks = (marks?.count == sightings.count ? marks : nil) ?? CatchLog.marks(sightings.map(\.record))
        let days = cache.days(for: sightings)
        let filteredDays: [(day: Date, indices: [Int])] = filter == .all ? days : days.compactMap { day in
            let matching = day.indices.filter { matches(i: $0, marks: resolvedMarks) }
            return matching.isEmpty ? nil : (day: day.day, indices: matching)
        }
        let shownCount = filter == .all ? sightings.count : filteredDays.reduce(0) { $0 + $1.indices.count }

        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    VStack(alignment: .leading, spacing: 10) {
                        Mono("\(shownCount) IN ALL", size: 10.5, color: Palette.sub)
                            .contentTransition(.numericText())
                            .padding(.horizontal, 22)
                        filterBar
                        legend
                            .padding(.horizontal, 22)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                    if filteredDays.isEmpty {
                        Text("No catches match this filter.")
                            .font(TaborFont.grotesk(14.5))
                            .foregroundStyle(Palette.sub)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                            .padding(.horizontal, 22)
                    } else {
                        ForEach(filteredDays, id: \.day) { day in
                            Section {
                                ForEach(Array(day.indices.enumerated()), id: \.element) { offset, i in
                                    CatchLogRow(sighting: sightings[i], mark: resolvedMarks[i], showsDay: false) { onOpen(sightings[i]) }
                                        .padding(.horizontal, 22)
                                    if offset < day.indices.count - 1 {
                                        Rectangle().fill(Palette.hairline).frame(height: 1)
                                            .padding(.horizontal, 22)
                                    }
                                }
                            } header: {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(Self.dayName(day.day))
                                        .font(TaborFont.grotesk(15, 650))
                                        .foregroundStyle(Palette.ink)
                                        .padding(.top, 14)
                                        .padding(.bottom, 7)
                                        .padding(.horizontal, 22)
                                    Rectangle().fill(Palette.hairline).frame(height: 1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.bg)
                            }
                        }
                    }
                }
                .padding(.bottom, 30)
                .fitScrollWidth()
            }
            .scrollIndicators(.hidden)
            .background(Palette.bg)
            .navigationTitle("Catch log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Palette.yellow)
        .foregroundStyle(Palette.ink)
        .environment(\.colorScheme, .dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
    }

    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Filter.allCases, id: \.self) { f in
                    let on = f == filter
                    Button {
                        guard !on else { return }
                        Haptics.shared.tick()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { filter = f }
                    } label: {
                        Text(f.label)
                            .font(TaborFont.system(13, 600))
                            .foregroundStyle(on ? Palette.bg : Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 12)
                            .background {
                                if on {
                                    Capsule().fill(Palette.ink).matchedGeometryEffect(id: "filter", in: filterPill)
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

    /// What the three catch mark pills mean: "NEW" alone read as "new in Warsaw" (#40).
    private var legend: some View {
        VStack(alignment: .leading, spacing: 7) {
            legendRow(String(localized: "NEW MODEL").sentenceCased, color: Palette.yellow,
                      String(localized: "Your first of that model, in its rarity's colour"))
            legendRow(String(localized: "NEW VEHICLE").sentenceCased, color: Palette.sub,
                      String(localized: "A model you had, but a number you didn't"))
            legendRow(String(localized: "NEW EDITION").sentenceCased, color: Palette.foilInk,
                      String(localized: "First catch in an event wrap"))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
    }

    private func legendRow(_ tag: String, color: Color, _ meaning: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            CatchMarkPill(text: tag, color: color)
            Text(meaning)
                .font(TaborFont.grotesk(12))
                .foregroundStyle(Palette.sub)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func matches(i: Int, marks: [CatchLog.Mark]) -> Bool {
        switch filter {
        case .all: true
        case .new: marks[i] != .again
        case .bus: catalog.model(id: sightings[i].modelId)?.kind == .bus
        case .tram: catalog.model(id: sightings[i].modelId)?.kind == .tram
        }
    }

    static func dayName(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return String(localized: "TODAY").sentenceCased }
        if cal.isDateInYesterday(day) { return String(localized: "YESTERDAY").sentenceCased }
        let sameYear = cal.component(.year, from: day) == cal.component(.year, from: .now)
        let formatted = (sameYear ? dayMonth : dayMonthYear).string(from: day)
        guard let first = formatted.first else { return formatted }
        return String(first).uppercased(with: .app) + formatted.dropFirst()
    }

    private static let dayMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return f
    }()

    private static let dayMonthYear: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMMMyyyy")
        return f
    }()
}

private struct CatchMarkPill: View {
    let text: String
    let color: Color
    var tier: Tier? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let tier { TierSymbol(tier: tier, size: 8, color: color) }
            Text(text)
                .font(TaborFont.grotesk(10, 700))
                .foregroundStyle(color)
                .lineLimit(1)
        }
            .fixedSize()
            .padding(.vertical, 2.5)
            .padding(.horizontal, 7)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(0.28), lineWidth: 0.75))
    }
}

/// One catch: when, what, where, and whether it was a first.
private struct CatchLogRow: View {
    let sighting: Sighting
    let mark: CatchLog.Mark
    /// On ME the rows aren't under a day's heading, so they say the day too.
    let showsDay: Bool
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let s = sighting
        let model = Fleet.catalog.model(id: s.modelId)
        Button(action: onOpen) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    let title = type.isHuge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                    title {
                        Mono(time(s.date), size: 11, weight: 600, color: Palette.sub)
                        Text(model?.name(of: s.number) ?? s.modelId)
                            .font(TaborFont.grotesk(14.5, 600))
                            .lineLimit(type.isHuge ? 2 : 1)
                    }
                    // In big text the tag goes under the place instead of cutting it off.
                    let row = type.isBig ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 6))
                    row {
                        Mono(details(s), size: 10.5, spacing: 0.05, color: Palette.dim)
                            .lineLimit(type.isBig ? 2 : 1)
                        // The tag stays whole; the place before it gives way.
                        if let wrap = s.wrap.flatMap(Fleet.catalog.wrap(id:)) {
                            WrapTag(wrap: wrap, size: 9)
                        }
                        switch mark {
                        case .newModel:
                            CatchMarkPill(text: String(localized: "NEW MODEL").sentenceCased,
                                          color: model?.tier.bar ?? Palette.yellow, tier: model?.tier)
                        case .newVehicle:
                            CatchMarkPill(text: String(localized: "NEW VEHICLE").sentenceCased,
                                          color: Palette.sub)
                        case .newForm:
                            CatchMarkPill(text: String(localized: "NEW EDITION").sentenceCased,
                                          color: Palette.foilInk)
                        case .again:
                            EmptyView()
                        }
                    }
                }
                Spacer(minLength: 0)
                picture(s)
                    .frame(width: 58, height: 40)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    @ViewBuilder
    private func picture(_ s: Sighting) -> some View {
        if let sticker = s.stickerFile, let img = PhotoStore.thumbnail(sticker, maxPixel: ThumbStore.logRow) {
            Image(uiImage: img).resizable().scaledToFit()
                .modifier(FoilIf(on: s.wrap != nil, image: Image(uiImage: img), width: 2))
        } else if s.photoFile != nil {
            CatchPhoto(file: s.photoFile, maxPixel: ThumbStore.logRow)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .modifier(FoilFrameIf(on: s.wrap != nil, cornerRadius: 6))
        }
    }

    private func time(_ date: Date) -> String {
        let t = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(.app))
        guard showsDay else { return t }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return t }
        return date.formatted(Date.FormatStyle().day().month(.abbreviated).locale(.app)).uppercased()
    }

    private func details(_ s: Sighting) -> String {
        var parts = ["#\(FleetNumber.label(s.number))"]
        if let p = s.pairedWith { parts.append(String(localized: "COUPLED WITH #\(String(p))")) }
        if let line = s.line { parts.append(String(localized: "LINE \(line)")) }
        if let place = s.district ?? s.street { parts.append(place.uppercased()) }
        return parts.joined(separator: " · ")
    }
}
