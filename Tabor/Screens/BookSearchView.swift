import SwiftUI

/// BOOK's search results: models by name, then the vehicles whose catches fit, then vehicles
/// with exactly the number typed that aren't in the book yet.
struct BookSearchResults: View {
    let query: String
    @Environment(\.tall) private var tall
    @State private var cache = BookSearchCache()
    private let catalog = Fleet.catalog

    var body: some View {
        let found = cache.results(for: query, catalog: catalog)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if found.isEmpty {
                    NothingFound(query: query)
                } else {
                    if !found.models.isEmpty {
                        heading("Models", count: found.models.count)
                        ForEach(found.models) { m in
                            BookLink(route: .model(m.id)) {
                                DexRow(model: m, owned: found.stats.progress(model: m))
                            }
                            .buttonStyle(RowPressStyle())
                            .padding(.bottom, 9)
                        }
                    }
                    if !found.caught.isEmpty {
                        heading("Caught", count: found.caught.count)
                        ForEach(found.caught) { v in
                            BookLink(route: .vehicle(modelId: v.model.id, number: v.number)) { row(v) }
                                .buttonStyle(RowPressStyle())
                        }
                    }
                    if !found.missing.isEmpty {
                        heading("Not caught yet", count: found.missing.count)
                        ForEach(found.missing) { v in
                            BookLink(route: .vehicle(modelId: v.model.id, number: v.number)) { row(v) }
                                .buttonStyle(RowPressStyle())
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
            .padding(.horizontal, 22)
            .wideColumn(tall, width: 560)
            .fitScrollWidth()
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .softTopEdge()
    }

    private func heading(_ title: LocalizedStringKey, count: Int) -> some View {
        SectionHeading(title) {
            Mono("\(count)" as String, size: 13, weight: 600, spacing: 0, color: Palette.sub)
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ v: BookSearchCache.Vehicle) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TierNumber(number: v.number, tier: v.model.tier, size: 12)
                        .fixedSize()
                    Text(v.model.name(of: v.number))
                        .font(TaborFont.grotesk(14.5, 600))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                }
                if let detail = v.detail {
                    Mono(detail, size: 10.5, spacing: 0.05, color: Palette.sub)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
            if v.sticker != nil || v.photo != nil {
                DieCut(number: v.number, sticker: v.sticker, photo: v.photo, height: 44, tagSize: 0, maxPixel: ThumbStore.logRow)
                    .frame(width: 62, height: 44)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.faint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}

/// The searchable book and the last answer: typing a letter searches, it doesn't rebuild.
@MainActor
final class BookSearchCache {
    struct Vehicle: Identifiable {
        let number: Int
        let model: VehicleModel
        /// The newest catch that fits: "12 MAR 2026 · LINE 17 · PUŁAWSKA · 3×".
        var detail: String? = nil
        var sticker: String? = nil
        var photo: String? = nil
        var id: String { "\(model.id)#\(number)" }
    }

    struct Results {
        var models: [VehicleModel] = []
        var caught: [Vehicle] = []
        var missing: [Vehicle] = []
        var stats = CollectionStats(sightings: [])
        var isEmpty: Bool { models.isEmpty && caught.isEmpty && missing.isEmpty }
    }

    private var builtFrom: Int?
    private var rows: [BookRow] = []
    private var search: CatchSearch?
    private var stats = CollectionStats(sightings: [])
    private var asked: String?
    private var last = Results()

    func results(for query: String, catalog: FleetCatalog) -> Results {
        let state = BookState.shared
        // `meKey`: unlike `bookKey`, it changes with a catch's line and street too.
        let key = state.meKey
        if builtFrom != key || search == nil {
            builtFrom = key
            rows = state.rows.sorted { $0.date > $1.date }
            search = CatchSearch(rows.map(\.record), catalog: catalog)
            stats = CollectionStats(sightings: rows.map(\.record))
            asked = nil
        }
        if asked == query { return last }
        asked = query
        var order: [String] = [], hits: [String: [BookRow]] = [:]
        for i in search?.matches(query) ?? [] {
            let r = rows[i], id = "\(r.modelId)#\(r.number)"
            if hits[id] == nil { order.append(id) }
            hits[id, default: []].append(r)
        }
        let caught = order.compactMap { id -> Vehicle? in
            guard let fits = hits[id], let newest = fits.first, let model = catalog.model(id: newest.modelId) else { return nil }
            let pictured = fits.first { $0.stickerFile != nil } ?? fits.first { $0.photoFile != nil }
            return Vehicle(number: newest.number, model: model, detail: Self.detail(newest.record, times: fits.count),
                           sticker: pictured?.stickerFile, photo: pictured?.photoFile)
        }
        let missing = CatchSearch.vehicles(query, catalog: catalog)
            .filter { stats.vehicle(number: $0.number, modelId: $0.model.id) == nil }
            .map { Vehicle(number: $0.number, model: $0.model) }
        let models = BookOrder.rarity.sort(CatchSearch.models(query, catalog: catalog), stats: stats)
            .filter { !$0.retiredOut || stats.ownedCount(modelId: $0.id) > 0 }
        last = Results(models: models, caught: caught, missing: missing, stats: stats)
        return last
    }

    private static func detail(_ r: SightingRecord, times: Int) -> String {
        var parts = [r.date.formatted(Date.FormatStyle().day().month(.abbreviated).year().locale(.app)).uppercased(with: .app)]
        if let line = r.line { parts.append(String(localized: "LINE \(line)")) }
        if let place = r.street ?? r.district { parts.append(place.uppercased(with: .app)) }
        if times > 1 { parts.append("\(times)×") }
        return parts.joined(separator: " · ")
    }
}
