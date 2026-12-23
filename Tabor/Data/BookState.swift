import CryptoKit
import Foundation
import SwiftData

/// The book as plain values, and keys that say what about it changed, read once after each save
/// and shared: BOOK's index, HUNT's counts, the badges, the widgets and the lists' small
/// pictures all work from here. Each used to fetch the whole book and go through it on the
/// main thread, and a catch saves several times in its first seconds, right as the book opens
/// and the new sticker bounces: with 900 catches, a third of a second of work in all.
@Observable @MainActor
final class BookState {
    static let shared = BookState()

    struct Keys: Equatable, Sendable {
        /// Changes when any field HUNT uses (`number`, `modelId`, `date`, `wrap`) changes.
        var hunt = 0
        /// Changes when any field BOOK's index uses changes.
        var book = 0
        /// Changes when any field ME uses changes.
        var me = 0
        /// Changes when the pictures the lists show do.
        var pictures = 0
        /// Changes when what the badges are worked out from does.
        var records = 0
        /// The same from one launch to the next, unlike the rest (see `WidgetBridge.publish`).
        var widget = ""
    }

    private(set) var huntKey = 0
    private(set) var bookKey = 0
    private(set) var meKey = 0
    /// All of them, for `BookChores`.
    private(set) var keys: Keys?
    /// True once the book has been read at least once.
    private(set) var ready = false
    /// Every catch, in no particular order, as of the keys.
    @ObservationIgnored private(set) var rows: [BookRow] = []

    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var stale = false

    /// The book was saved: reads it again, off the main thread. A save during a read has it read
    /// once more after, however many there were.
    func bookChanged() {
        stale = true
        guard reading == nil else { return }
        reading = Task {
            while stale {
                stale = false
                guard let (rows, keys) = await Task.detached(priority: .userInitiated, operation: { Self.read() }).value else { continue }
                self.rows = rows
                if huntKey != keys.hunt { huntKey = keys.hunt }
                if bookKey != keys.book { bookKey = keys.book }
                if meKey != keys.me { meKey = keys.me }
                if self.keys != keys { self.keys = keys }
                if !ready { ready = true }
            }
            reading = nil
        }
    }

    /// The book with everything saved so far in it, once a read under way is done.
    func current() async -> [BookRow] {
        if !ready { bookChanged() }
        await reading?.value
        return rows
    }

    nonisolated private static func read() -> ([BookRow], Keys)? {
        // A context of its own: the screens' one belongs to the main thread.
        guard let book = try? ModelContext(TaborStore.container).fetch(FetchDescriptor<Sighting>()) else { return nil }
        let rows = book.map(BookRow.init)
        var pictures = Hasher(), records = Hasher(), hunt = Hasher(), index = Hasher(), me = Hasher()
        for r in rows {
            pictures.combine(r.stickerFile)
            pictures.combine(r.photoFile)
            pictures.combine(r.cover)

            records.combine(r.record)

            hunt.combine(r.number)
            hunt.combine(r.modelId)
            hunt.combine(r.date)
            hunt.combine(r.record.wrap)

            index.combine(r.id)
            index.combine(r.number)
            index.combine(r.modelId)
            index.combine(r.date)
            index.combine(r.photoFile)
            index.combine(r.stickerFile)
            index.combine(r.cover)
            index.combine(r.record.wrap)

            me.combine(r.id)
            me.combine(r.record)
            me.combine(r.photoFile)
            me.combine(r.stickerFile)
            me.combine(r.cover)
        }
        // Everything a widget can say about a catch, for all of them: any may be on a card, and
        // an edited one kept its old line until the next catch. A digest that's the same next
        // launch, unlike the hashes above: `WidgetBridge` keeps it.
        var widgets = SHA256()
        for line in rows.map({ r in
            [r.id.uuidString, r.modelId, String(r.number), String(r.date.timeIntervalSinceReferenceDate), r.record.line,
             r.record.street, r.record.district, r.record.wrap, r.stickerFile, r.photoFile, r.cover == true ? "cover" : nil,
             r.record.weatherCode.map { String($0) }, r.record.temperature.map { String($0) }]
                .map { $0 ?? "-" }.joined(separator: "|")
        }).sorted() {
            widgets.update(data: Data(line.utf8))
        }
        let widget = widgets.finalize().map { String(format: "%02x", $0) }.joined()
        return (rows, Keys(hunt: hunt.finalize(), book: index.finalize(), me: me.finalize(),
                           pictures: pictures.finalize(), records: records.finalize(), widget: widget))
    }

    /// Latest badges evaluated off the main thread by `BookChores`, keyed by order-independent
    /// `recordsDigest` (since `BookChores` is unsorted while `MeView` sorts by date).
    @ObservationIgnored private var badgesCache: (digest: Int, count: Int, badges: [Achievement])?
    /// Latest `CollectionStats` computed for HUNT, keyed by `huntKey`.
    @ObservationIgnored private var huntStatsCache: (huntKey: Int, stats: CollectionStats)?

    private init() {}

    func storeBadges(_ badges: [Achievement], for records: [SightingRecord]) {
        badgesCache = (Self.recordsDigest(for: records), records.count, badges)
    }

    func cachedBadges(for records: [SightingRecord]) -> [Achievement]? {
        guard let cached = badgesCache,
              cached.count == records.count,
              cached.digest == Self.recordsDigest(for: records) else { return nil }
        return cached.badges
    }

    /// Order-independent digest over `[SightingRecord]` so `BookChores` (unsorted) and `MeView`
    /// (date-sorted) hit the same badge cache without sorting.
    static func recordsDigest(for records: [SightingRecord]) -> Int {
        var xor = 0
        var sum = 0
        for r in records {
            let h = r.hashValue
            xor ^= h
            sum &+= h
        }
        var hasher = Hasher()
        hasher.combine(records.count)
        hasher.combine(xor)
        hasher.combine(sum)
        return hasher.finalize()
    }

    func storeHuntStats(_ stats: CollectionStats, for key: Int) {
        huntStatsCache = (key, stats)
    }

    func cachedHuntStats(for key: Int) -> CollectionStats? {
        guard let cached = huntStatsCache, cached.huntKey == key else { return nil }
        return cached.stats
    }
}
