import Foundation

/// Shared book change keys and pre-computed summaries fed by `BookChores` (which already
/// observes the whole book once). Lets tabs tell in O(1) whether the book changed while they
/// were hidden, instead of running their own `@Query` fetch or re-hashing every catch on each
/// tab switch, and lets ME reuse the badges `BookChores` already evaluates off the main thread.
@Observable @MainActor
final class BookState {
    static let shared = BookState()

    /// Changes when any field HUNT uses (`number`, `modelId`, `date`, `wrap`) changes.
    private(set) var huntKey: Int = 0
    /// Changes when any field BOOK's index uses changes.
    private(set) var bookKey: Int = 0
    /// Changes when any field ME uses changes.
    private(set) var meKey: Int = 0
    /// True once `BookChores` has seen the store at least once.
    private(set) var ready = false

    /// Latest badges evaluated off the main thread by `BookChores`, keyed by order-independent
    /// `recordsDigest` (since `BookChores` is unsorted while `MeView` sorts by date).
    @ObservationIgnored private var badgesCache: (digest: Int, count: Int, badges: [Achievement])?
    /// Latest `CollectionStats` computed for HUNT, keyed by `huntKey`.
    @ObservationIgnored private var huntStatsCache: (huntKey: Int, stats: CollectionStats)?

    private init() {}

    func update(huntKey: Int, bookKey: Int, meKey: Int) {
        if self.huntKey != huntKey { self.huntKey = huntKey }
        if self.bookKey != bookKey { self.bookKey = bookKey }
        if self.meKey != meKey { self.meKey = meKey }
        if !ready { ready = true }
    }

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
