import Foundation
import SwiftData

// CloudKit sync needs every property optional or defaulted, and no unique constraints.
@Model
final class Sighting {
    var id: UUID = UUID()
    var number: Int = 0
    var modelId: String = ""
    var date: Date = Date.now
    var latitude: Double?
    var longitude: Double?
    /// Street name from reverse geocoding, e.g. "Rakowiecka".
    var street: String?
    /// District, e.g. "Mokotów".
    var district: String?
    var line: String?
    var photoFile: String?
    /// Die-cut PNG (vehicle lifted off the background with a white border).
    var stickerFile: String?
    /// WMO weather code and °C at the catch, filled in from Open-Meteo for the weather badges.
    var weatherCode: Int?
    var temperature: Double?
    /// A coupled tram's second car, added with the car you shot: that car's number. Only a
    /// link for display and badges; each car keeps its own files and can go on its own.
    var pairedWith: Int?
    /// Picked on the vehicle page as the picture the book shows for this vehicle, instead of
    /// the newest. Only one per vehicle is set; if two ever are, the newest wins.
    var cover: Bool?
    /// The event wrap it wore in the photo (`Wrap.id`): awarded on the photo's evidence or
    /// confirmed by hand on the reveal, and kept after the wrap comes off.
    var wrap: String?

    init(id: UUID = UUID(), number: Int, modelId: String, date: Date = .now, line: String? = nil,
         photoFile: String? = nil, stickerFile: String? = nil) {
        self.id = id
        self.number = number
        self.modelId = modelId
        self.date = date
        self.line = line
        self.photoFile = photoFile
        self.stickerFile = stickerFile
    }

    var hasPicture: Bool { stickerFile != nil || photoFile != nil }

    var record: SightingRecord {
        SightingRecord(number: number, modelId: modelId, date: date, line: line, district: district, street: street,
                       latitude: latitude, longitude: longitude, weatherCode: weatherCode, temperature: temperature,
                       hasSticker: stickerFile != nil, pairedWith: pairedWith, wrap: wrap)
    }
}

/// Numbers the user tied to a model by hand — they override the prefix table.
/// Not `.unique` (CloudKit can't enforce it): writers update an existing row instead, and
/// `map` tolerates the duplicates two synced phones can still produce.
@Model
final class ManualAssignment {
    var number: Int = 0
    var modelId: String = ""

    init(number: Int, modelId: String) {
        self.number = number
        self.modelId = modelId
    }
}

enum Fleet {
    /// The bundled snapshot, or a newer one downloaded from GitHub (see `FleetUpdater`).
    /// Picked once per launch; if neither loads, the app opens with an empty catalog.
    static let catalog: FleetCatalog = {
        let bundled = Bundle.main.url(forResource: "fleet", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap(FleetCatalog.validated)
        var downloaded: FleetCatalog?
        if let data = try? Data(contentsOf: FleetUpdater.downloadedURL) {
            downloaded = FleetCatalog.validated(json: data)
            // Unreadable: drop it so the next check downloads a fresh copy.
            if downloaded == nil { try? FileManager.default.removeItem(at: FleetUpdater.downloadedURL) }
        }
        return FleetCatalog.preferred(bundled: bundled, downloaded: downloaded) ?? .empty
    }()
}

enum TaborStore {
    static let models: [any PersistentModel.Type] = [Sighting.self, ManualAssignment.self]

    static var container: ModelContainer { opened.container }
    /// The book wouldn't open, and `container` is an empty one kept in memory: `LaunchGate`
    /// says so instead of showing the app, and the files stay as they are for the next launch.
    static var failed: Bool { opened.failed }

    /// Syncs through iCloud when the app has the CloudKit entitlement and the user is signed
    /// in; otherwise (or if the CloudKit store can't open) the same store stays local.
    private static let opened: (container: ModelContainer, failed: Bool) = {
        let schema = Schema(models)
        // `groupContainer: .none` keeps the store where it has always been: the default,
        // `.automatic`, would move it into the widget's App Group and strand existing catches.
        func open(_ cloud: ModelConfiguration.CloudKitDatabase) throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, groupContainer: .none,
                                                                               cloudKitDatabase: cloud))
        }
        guard let container = (try? open(.automatic)) ?? (try? open(.none)) else {
            let empty = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return (try! ModelContainer(for: schema, configurations: empty), true)
        }
        // Before any screen reads the book, so nothing shows a catch under a model it left.
        followSplits(in: ModelContext(container), catalog: Fleet.catalog)
        return (container, false)
    }()

    static let splitsSeenKey = "huntSplitsSeen"

    /// When a model has been split (the 120N family into Tramicus, Swing and Swing Duo),
    /// moves catches and hand-picked numbers to the part that has their number, and adds the
    /// new parts to a HUNT filter that had the old model picked. That last step happens once
    /// per part, so taking one out of the filter afterwards sticks.
    static func followSplits(in context: ModelContext, catalog: FleetCatalog, defaults: UserDefaults = .standard) {
        var changed = false
        for s in (try? context.fetch(FetchDescriptor<Sighting>())) ?? [] {
            if let to = catalog.moved(modelId: s.modelId, number: s.number) { s.modelId = to; changed = true }
        }
        for a in (try? context.fetch(FetchDescriptor<ManualAssignment>())) ?? [] {
            if let to = catalog.moved(modelId: a.modelId, number: a.number) { a.modelId = to; changed = true }
        }
        if changed { try? context.save() }

        let parts = catalog.models.filter { !$0.formerly.isEmpty }
        var seen = Set(defaults.stringArray(forKey: splitsSeenKey) ?? [])
        guard !parts.allSatisfy({ seen.contains($0.id) }) else { return }
        if let raw = defaults.string(forKey: "huntTargets") {
            var targets = HuntTargets(rawValue: raw)
            for m in parts where !seen.contains(m.id) && !targets.models.isDisjoint(with: m.formerly) {
                targets.models.insert(m.id)
            }
            defaults.set(targets.rawValue, forKey: "huntTargets")
        }
        if let raw = defaults.string(forKey: "starredModels") {
            var starred = StarredModels(rawValue: raw)
            starred.follow(parts.filter { !seen.contains($0.id) })
            defaults.set(starred.rawValue, forKey: "starredModels")
        }
        seen.formUnion(parts.map(\.id))
        defaults.set(Array(seen).sorted(), forKey: splitsSeenKey)
    }

    /// Stickers still kept as cut (PNG), from older catches and restored backups, swapped for a
    /// HEIC copy off the main thread at launch (a new catch is saved as HEIC from the start). Each sighting gets its own copy, so deleting one leaves the others whole; a PNG
    /// goes once nothing points at it. The files are all written first and the book saved once:
    /// every save redraws whatever shows the book, and a first launch converting a few hundred
    /// stickers 25 at a time made ME lag for a minute.
    @MainActor static func compactStickers(_ sightings: [Sighting], in context: ModelContext) async {
        guard let copies = await StickerCopies(of: sightings) else { return }
        let replaced = copies.swap()
        guard !replaced.isEmpty else { return }
        // The book still names the PNGs until this save goes through: keep them if it doesn't.
        guard (try? context.save()) != nil else { return }
        replaced.forEach(PhotoStore.delete)
    }

    /// Stickers' HEIC copies, written and waiting to take the PNGs' place.
    @MainActor struct StickerCopies {
        private let due: [String: [Sighting]]
        private let made: [String: [String]]

        /// Nil when none of them is still a PNG.
        init?(of sightings: [Sighting]) async {
            due = Dictionary(grouping: sightings.filter { $0.stickerFile?.hasSuffix(".png") == true }) { $0.stickerFile! }
            guard !due.isEmpty else { return nil }
            let counts = due.mapValues(\.count)
            made = await Task.detached(priority: .utility) {
                var made: [String: [String]] = [:]
                for (file, count) in counts {
                    guard let png = try? Data(contentsOf: PhotoStore.url(file)),
                          let small = PhotoStore.compactSticker(png) else { continue }
                    made[file] = (0..<count).compactMap { _ in PhotoStore.save(small, ext: "heic") }
                }
                return made
            }.value
        }

        /// Points each sighting at its copy. Hands back the PNGs nothing uses any more, to
        /// delete once the book is saved.
        func swap() -> [String] {
            var replaced: [String] = []
            for (file, names) in made {
                // Deleted, or given another cut meanwhile: leave it be.
                let still = due[file, default: []].filter { !$0.isDeleted && $0.modelContext != nil && $0.stickerFile == file }
                for (s, name) in zip(still, names) { s.stickerFile = name }
                names.dropFirst(still.count).forEach(PhotoStore.delete)
                if !still.isEmpty, names.count >= still.count { replaced.append(file) }
            }
            return replaced
        }
    }
}

/// Rapid fire's cards come one after another, and whatever a catch still has to add to the
/// book after it's stuck in (a late sticker, the place) redraws every screen
/// that shows the book, right as the next card flies in. While a burst is being dealt those
/// additions wait here, and land together when it reaches its summary.
@MainActor enum BookQuiet {
    private static var on = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    static func begin() { on = true }

    static func end() {
        on = false
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }

    /// Straight through, or once the burst is done.
    static func pass() async {
        guard on else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}

extension Array where Element == Sighting {
    var stats: CollectionStats { CollectionStats(sightings: map(\.record)) }
}

/// A catch as the book's pictures see it: a `Sighting`, or a copy of one that can leave the
/// main thread (`BookRow`).
protocol PicturedCatch {
    var number: Int { get }
    var modelId: String { get }
    var date: Date { get }
    var photoFile: String? { get }
    var stickerFile: String? { get }
    var cover: Bool? { get }
}

extension PicturedCatch {
    var hasPicture: Bool { stickerFile != nil || photoFile != nil }
}

extension Sighting: PicturedCatch {}

/// A catch copied out of the book as plain values: every read of a `Sighting` goes through
/// SwiftData, and these can leave the main thread. See `BookState.rows`.
struct BookRow: PicturedCatch, Sendable {
    let id: UUID
    let record: SightingRecord
    let photoFile: String?
    let stickerFile: String?
    let cover: Bool?

    init(_ s: Sighting) {
        id = s.id
        record = s.record
        photoFile = s.photoFile
        stickerFile = s.stickerFile
        cover = s.cover
    }

    var number: Int { record.number }
    var modelId: String { record.modelId }
    var date: Date { record.date }
}

extension Array where Element: PicturedCatch {
    func of(number: Int, modelId: String) -> [Element] {
        filter { $0.number == number && $0.modelId == modelId }.sorted { $0.date > $1.date }
    }

    /// The sighting picked for the book, if it still has a picture.
    func cover(number: Int, modelId: String) -> Element? {
        of(number: number, modelId: modelId).firstCover
    }

    /// The vehicle's photo: the picked sighting's, else the most recent one.
    func photo(number: Int, modelId: String) -> String? {
        of(number: number, modelId: modelId).vehiclePhoto
    }

    /// The sighting whose picture the book shows: the picked one, else the newest with a sticker,
    /// else the newest with a photo.
    func pictured(number: Int, modelId: String) -> Element? {
        of(number: number, modelId: modelId).vehiclePictured
    }

    /// The vehicle's die-cut sticker: the picked sighting's (none if it has only a photo, so
    /// that photo shows), else the newest.
    func sticker(number: Int, modelId: String) -> String? {
        of(number: number, modelId: modelId).vehicleSticker
    }

    // Shared rules once a vehicle's sightings are already grouped and sorted newest-first.
    fileprivate var firstCover: Element? { first { $0.cover == true && $0.hasPicture } }

    fileprivate var vehiclePhoto: String? {
        if let c = firstCover, let p = c.photoFile { return p }
        return lazy.compactMap(\.photoFile).first
    }

    fileprivate var vehiclePictured: Element? {
        firstCover ?? first { $0.stickerFile != nil } ?? first { $0.hasPicture }
    }

    fileprivate var vehicleSticker: String? {
        if let c = firstCover { return c.stickerFile }
        return lazy.compactMap(\.stickerFile).first
    }
}

/// The book's sightings sorted out by vehicle, for a screen that draws many stickers. Asking
/// the whole book for each sticker's picture (`sticker(number:modelId:)` and the rest go
/// through every catch) made a page of them cost a look through the book per sticker, several
/// times over: with a few hundred catches, a redraw of a model's page was long enough to see.
struct PicturesByVehicle<Catch: PicturedCatch> {
    private struct Key: Hashable {
        let number: Int
        let modelId: String
    }

    private let byVehicle: [Key: [Catch]]

    init(_ sightings: [Catch]) {
        byVehicle = Dictionary(grouping: sightings) { Key(number: $0.number, modelId: $0.modelId) }
            .mapValues { $0.sorted { $0.date > $1.date } }
    }

    /// The vehicle's own sightings, in the book's order (newest first).
    fileprivate func of(_ number: Int, _ modelId: String) -> [Catch] {
        byVehicle[Key(number: number, modelId: modelId)] ?? []
    }

    func latest(number: Int, modelId: String) -> Catch? { of(number, modelId).first }
    func sticker(number: Int, modelId: String) -> String? { of(number, modelId).vehicleSticker }
    func photo(number: Int, modelId: String) -> String? { of(number, modelId).vehiclePhoto }
    func pictured(number: Int, modelId: String) -> Catch? { of(number, modelId).vehiclePictured }

    func count(number: Int, modelId: String) -> Int { of(number, modelId).count }

    /// The pictures the book's lists draw and the sizes they draw them at, for `ThumbStore.fill`:
    /// each vehicle's sticker (its photo, without one) in the index and on its model's page,
    /// and each catch's own in the log.
    var smallCopies: [String: Set<Int>] {
        var wanted: [String: Set<Int>] = [:]
        // A sticker still as it was cut (PNG) is about to be swapped for its HEIC copy,
        // under a new name: not worth a copy of its own.
        func want(_ file: String?, _ sizes: Set<Int>) {
            guard let file, !file.hasSuffix(".png") else { return }
            wanted[file, default: []].formUnion(sizes)
        }
        for (_, list) in byVehicle {
            want(list.vehicleSticker ?? list.vehiclePhoto, [ThumbStore.indexRow, ThumbStore.page])
            for s in list { want(s.stickerFile ?? s.photoFile, [ThumbStore.logRow]) }
        }
        return wanted
    }
}

typealias VehicleSightings = PicturesByVehicle<Sighting>

extension VehicleSightings {
    /// Caught in an event wrap at least once.
    func inWrap(number: Int, modelId: String) -> Bool { of(number, modelId).contains { $0.wrap != nil } }
}

extension ModelContext {
    /// Records a hand-picked model for a number, updating the existing row if there is one.
    /// A model the database lists under the number needs no row: the old one just goes, or a
    /// number shared by a bus and a tram would only ever be the one picked last.
    func assign(number: Int, to modelId: String, existing: [ManualAssignment]) {
        let rows = existing.filter { $0.number == number }
        if Fleet.catalog.model(id: modelId)?.has(number) == true {
            rows.forEach { delete($0) }
        } else if let first = rows.first {
            first.modelId = modelId
            rows.dropFirst().forEach { delete($0) }
        } else {
            insert(ManualAssignment(number: number, modelId: modelId))
        }
    }

    /// Deletes sightings, then their photo and sticker files, once the book is saved without
    /// them. Throws with everything still in the book when it couldn't be (a full phone).
    func remove(_ sightings: [Sighting]) throws {
        let files = sightings.flatMap { [$0.photoFile, $0.stickerFile] }.compactMap { $0 }
        sightings.forEach { delete($0) }
        try saveOrRollBack()
        files.forEach(PhotoStore.delete)
    }

    func saveOrRollBack() throws {
        do {
            try save()
        } catch {
            rollback()
            throw error
        }
    }
}

extension Array where Element == ManualAssignment {
    var map: [Int: String] { Dictionary(map { ($0.number, $0.modelId) }, uniquingKeysWith: { _, b in b }) }
}
