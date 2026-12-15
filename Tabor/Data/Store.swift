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
    /// Picks which copy stays when two phones hold the same sighting (see `SyncDedupe`).
    /// Nil only on catches from before iCloud sync, until `TaborStore.tagOwnRows` runs.
    var syncTag: UUID?

    init(id: UUID = UUID(), number: Int, modelId: String, date: Date = .now, line: String? = nil,
         photoFile: String? = nil, stickerFile: String? = nil) {
        self.syncTag = UUID()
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
    var syncTag: UUID?

    init(number: Int, modelId: String) {
        self.syncTag = UUID()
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

    /// False when the store couldn't open with CloudKit and stays on this phone.
    private(set) static var syncs = false

    /// Syncs through iCloud when the app has the CloudKit entitlement and the user is signed
    /// in; otherwise (or if the CloudKit store can't open) the same store stays local.
    static let container: ModelContainer = {
        let schema = Schema(models)
        // `groupContainer: .none` keeps the store where it has always been: the default,
        // `.automatic`, would move it into the widget's App Group and strand existing catches.
        func open(_ cloud: ModelConfiguration.CloudKitDatabase) throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, groupContainer: .none,
                                                                               cloudKitDatabase: cloud))
        }
        let container: ModelContainer
        if let synced = try? open(.automatic) {
            container = synced
            syncs = true
        } else {
            do {
                container = try open(.none)
            } catch {
                fatalError("Can't open the catch store: \(error)")
            }
        }
        // Before any screen reads the book, so nothing shows a catch under a model it left.
        let context = ModelContext(container)
        followSplits(in: context, catalog: Fleet.catalog)
        tagOwnRows(in: context)
        return container
    }()

    private static let taggedKey = "syncTagged"

    /// Once, on the first launch with iCloud sync: tags the rows made before it. They can
    /// only be this phone's own, so no other phone tags them too.
    static func tagOwnRows(in context: ModelContext, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: taggedKey) else { return }
        do {
            for s in try context.fetch(FetchDescriptor<Sighting>(predicate: #Predicate { $0.syncTag == nil })) {
                s.syncTag = UUID()
            }
            for a in try context.fetch(FetchDescriptor<ManualAssignment>(predicate: #Predicate { $0.syncTag == nil })) {
                a.syncTag = UUID()
            }
            try context.save()
            defaults.set(true, forKey: taggedKey)
        } catch {}
    }

    /// Drops the second copy of a sighting or assignment that two phones both had (one backup
    /// imported on each). Duplicate rows share their files with the surviving copy unless both
    /// compacted independently, so only files no longer referenced anywhere are cleaned up.
    @MainActor
    static func removeDuplicates(in context: ModelContext) {
        let sightings = (try? context.fetch(FetchDescriptor<Sighting>())) ?? []
        let manual = (try? context.fetch(FetchDescriptor<ManualAssignment>())) ?? []
        let extraSightings = SyncDedupe.extras(sightings, key: \.id.uuidString, tag: \.syncTag)
        let extraManual = SyncDedupe.extras(manual, key: { String($0.number) }, tag: \.syncTag)
        guard !extraSightings.isEmpty || !extraManual.isEmpty else { return }
        let candidateFiles = extraSightings.flatMap { [$0.photoFile, $0.stickerFile] }.compactMap { $0 }
        extraSightings.forEach(context.delete)
        extraManual.forEach(context.delete)
        do {
            try context.save()
            context.deleteUnreferencedFiles(candidateFiles)
        } catch {}
    }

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

    /// Stickers are saved as cut (PNG), then swapped for a HEIC copy off the main thread, the
    /// way photos are compacted: after each catch, and at launch for older catches and restored
    /// backups. Each sighting gets its own copy, so deleting one leaves the others whole; a PNG
    /// goes once nothing points at it. The files are all written first and the book saved once:
    /// every save redraws whatever shows the book, and a first launch converting a few hundred
    /// stickers 25 at a time made ME lag for a minute.
    @MainActor static func compactStickers(_ sightings: [Sighting], in context: ModelContext) async {
        let pngFiles = Array(Set(sightings.compactMap(\.stickerFile).filter {
            $0.lowercased().hasSuffix(".png") && !MediaSync.shared.uncompactable.contains($0)
        }))
        guard !pngFiles.isEmpty else { return }
        MediaSync.shared.beginCompaction(pngFiles)
        defer { MediaSync.shared.endCompaction(pngFiles) }
        guard let copies = await StickerCopies(of: sightings) else { return }
        copies.skipped.forEach(MediaSync.shared.markUncompactable)
        let replaced = copies.swap()
        guard !replaced.isEmpty else { return }
        do {
            try context.save()
            replaced.forEach(PhotoStore.delete)
        } catch {}
    }

    /// Stickers' HEIC copies, written and waiting to take the PNGs' place.
    @MainActor struct StickerCopies {
        private let due: [String: [Sighting]]
        private let made: [String: [String]]
        let skipped: [String]

        /// Nil when none of them is still a PNG.
        init?(of sightings: [Sighting]) async {
            let uncompactable = MediaSync.shared.uncompactable
            due = Dictionary(grouping: sightings.filter {
                guard let file = $0.stickerFile else { return false }
                return file.lowercased().hasSuffix(".png") && !uncompactable.contains(file)
            }) { $0.stickerFile! }
            guard !due.isEmpty else { return nil }
            let counts = due.mapValues(\.count)
            (made, skipped) = await Task.detached(priority: .utility) {
                var made: [String: [String]] = [:]
                var skipped: [String] = []
                for (file, count) in counts {
                    guard let png = try? Data(contentsOf: PhotoStore.url(file)) else { continue }
                    guard let small = PhotoStore.compactSticker(png) else {
                        skipped.append(file)
                        continue
                    }
                    made[file] = (0..<count).compactMap { _ in PhotoStore.save(small, ext: "heic") }
                }
                return (made, skipped)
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

    /// Retroactively shrinks older uncompacted photos (e.g. .jpg imports or oversized .heic) to
    /// 1600 px HEIC in batches of 20 before `MediaSync` uploads them.
    @MainActor static func compactPhotos(_ sightings: [Sighting], in context: ModelContext) async {
        let uploaded = MediaSync.shared.uploaded
        let uncompactable = MediaSync.shared.uncompactable
        let inFlight = MediaSync.shared.inFlightCompaction
        let candidates = Dictionary(grouping: sightings.filter {
            guard let file = $0.photoFile,
                  !uploaded.contains(file),
                  !uncompactable.contains(file),
                  !inFlight.contains(file)
            else { return false }
            return true
        }) { $0.photoFile! }
        guard !candidates.isEmpty else { return }

        let candidateKeys = Array(candidates.keys)
        let keys = await Task.detached(priority: .utility) {
            candidateKeys.filter { PhotoStore.exists($0) && PhotoStore.needsPhotoCompaction($0) }
        }.value
        guard !keys.isEmpty else { return }

        var offset = 0
        while offset < keys.count {
            let chunk = Array(keys[offset..<min(offset + 20, keys.count)])
            offset += 20
            let counts = Dictionary(uniqueKeysWithValues: chunk.map { ($0, candidates[$0, default: []].count) })
            MediaSync.shared.beginCompaction(chunk)
            defer { MediaSync.shared.endCompaction(chunk) }
            let (made, skipped) = await Task.detached(priority: .utility) {
                var made: [String: [String]] = [:]
                var skipped: [String] = []
                for (file, count) in counts {
                    guard let data = try? Data(contentsOf: PhotoStore.url(file)) else { continue }
                    guard let small = PhotoStore.compact(data) else {
                        skipped.append(file)
                        continue
                    }
                    made[file] = (0..<count).compactMap { _ in PhotoStore.save(small, ext: "heic") }
                }
                return (made, skipped)
            }.value

            for file in skipped { MediaSync.shared.markUncompactable(file) }
            await BookQuiet.pass()

            var replaced: [String] = []
            for (file, names) in made {
                let still = candidates[file, default: []].filter { !$0.isDeleted && $0.modelContext != nil && $0.photoFile == file }
                for (s, name) in zip(still, names) { s.photoFile = name }
                names.dropFirst(still.count).forEach(PhotoStore.delete)
                if !still.isEmpty, names.count >= still.count { replaced.append(file) }
            }
            if !replaced.isEmpty {
                do {
                    try context.save()
                    replaced.forEach(PhotoStore.delete)
                } catch {}
            }
        }
    }
}

/// Rapid fire's cards come one after another, and whatever a catch still has to add to the
/// book after it's stuck in (smaller pictures, a late sticker, the place) redraws every screen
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
/// main thread (the widgets' counting).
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

extension Array where Element: PicturedCatch {
    func of(number: Int, modelId: String) -> [Element] {
        filter { $0.number == number && $0.modelId == modelId }.sorted { $0.date > $1.date }
    }

    /// The sighting picked for the book, if it still has a picture.
    func cover(number: Int, modelId: String) -> Element? {
        of(number: number, modelId: modelId).first { $0.cover == true && $0.hasPicture }
    }

    /// The vehicle's photo: the picked sighting's, else the most recent one.
    func photo(number: Int, modelId: String) -> String? {
        let list = of(number: number, modelId: modelId)
        if let c = list.first(where: { $0.cover == true && $0.hasPicture }), let p = c.photoFile { return p }
        return list.lazy.compactMap(\.photoFile).first
    }

    /// The sighting whose picture the book shows: the picked one, else the newest with a sticker,
    /// else the newest with a photo.
    func pictured(number: Int, modelId: String) -> Element? {
        let list = of(number: number, modelId: modelId)
        return list.first { $0.cover == true && $0.hasPicture } ?? list.first { $0.stickerFile != nil } ?? list.first { $0.hasPicture }
    }

    /// The vehicle's die-cut sticker: the picked sighting's (none if it has only a photo, so
    /// that photo shows), else the newest.
    func sticker(number: Int, modelId: String) -> String? {
        let list = of(number: number, modelId: modelId)
        if let c = list.first(where: { $0.cover == true && $0.hasPicture }) { return c.stickerFile }
        return list.lazy.compactMap(\.stickerFile).first
    }
}

/// The book's sightings sorted out by vehicle, for a screen that draws many stickers. Asking
/// the whole book for each sticker's picture (`sticker(number:modelId:)` and the rest go
/// through every catch) made a page of them cost a look through the book per sticker, several
/// times over: with a few hundred catches, a redraw of a model's page was long enough to see.
struct VehicleSightings {
    private struct Key: Hashable {
        let number: Int
        let modelId: String
    }

    private let byVehicle: [Key: [Sighting]]

    init(_ sightings: [Sighting]) {
        byVehicle = Dictionary(grouping: sightings) { Key(number: $0.number, modelId: $0.modelId) }
    }

    /// The vehicle's own sightings, in the book's order.
    private func of(_ number: Int, _ modelId: String) -> [Sighting] {
        byVehicle[Key(number: number, modelId: modelId)] ?? []
    }

    func sticker(number: Int, modelId: String) -> String? { of(number, modelId).sticker(number: number, modelId: modelId) }
    func photo(number: Int, modelId: String) -> String? { of(number, modelId).photo(number: number, modelId: modelId) }
    func pictured(number: Int, modelId: String) -> Sighting? { of(number, modelId).pictured(number: number, modelId: modelId) }

    /// Caught in an event wrap at least once.
    func inWrap(number: Int, modelId: String) -> Bool { of(number, modelId).contains { $0.wrap != nil } }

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
        for (key, list) in byVehicle {
            want(list.sticker(number: key.number, modelId: key.modelId) ?? list.photo(number: key.number, modelId: key.modelId),
                 [ThumbStore.indexRow, ThumbStore.page])
            for s in list { want(s.stickerFile ?? s.photoFile, [ThumbStore.logRow]) }
        }
        return wanted
    }
}

extension ModelContext {
    /// Records a hand-picked model for a number, updating the existing row if there is one.
    func assign(number: Int, to modelId: String, existing: [ManualAssignment]) {
        let rows = existing.filter { $0.number == number }
        if let first = rows.first {
            first.modelId = modelId
            rows.dropFirst().forEach { delete($0) }
        } else {
            insert(ManualAssignment(number: number, modelId: modelId))
        }
    }

    /// True if any sighting other than `excluding` points at `file`.
    func isFileReferenced(_ file: String, excluding excludedId: UUID? = nil) -> Bool {
        let target: String? = file
        let rows = (try? fetch(FetchDescriptor<Sighting>(predicate: #Predicate {
            $0.photoFile == target || $0.stickerFile == target
        }))) ?? []
        return rows.contains { !$0.isDeleted && $0.id != excludedId }
    }

    /// Removes files locally and queues remote deletion only when no surviving sighting points at them.
    @MainActor
    func deleteUnreferencedFiles(_ files: [String], excluding excludedId: UUID? = nil) {
        var unique: [String] = []
        var seen = Set<String>()
        for file in files where !file.isEmpty && seen.insert(file).inserted {
            if !isFileReferenced(file, excluding: excludedId) { unique.append(file) }
        }
        guard !unique.isEmpty else { return }
        unique.forEach(PhotoStore.delete)
        MediaSync.shared.deleteRemote(unique)
    }

    /// Deletes a sighting with its photo and sticker files if no other sighting shares them.
    @MainActor
    func deleteSighting(_ s: Sighting) {
        let files = [s.photoFile, s.stickerFile].compactMap { $0 }
        let id = s.id
        delete(s)
        deleteUnreferencedFiles(files, excluding: id)
    }
}

extension Array where Element == ManualAssignment {
    var map: [Int: String] { Dictionary(map { ($0.number, $0.modelId) }, uniquingKeysWith: { _, b in b }) }
}
