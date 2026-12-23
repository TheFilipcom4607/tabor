import Foundation

/// A storage-agnostic view of one sighting, so the stats can be computed and tested
/// without SwiftData.
public struct SightingRecord: Hashable, Sendable {
    public let number: Int
    public let modelId: String
    public let date: Date
    public let line: String?
    /// Reverse-geocoded district, e.g. "Mokotów" (or a finer area like "Stary Mokotów").
    public let district: String?
    public let street: String?
    public let latitude: Double?
    public let longitude: Double?
    /// WMO weather code at the time of the catch (see `Weather`).
    public let weatherCode: Int?
    /// °C at the time of the catch.
    public let temperature: Double?
    public let hasSticker: Bool
    /// The second car of a coupled tram: the number of the car it was added alongside.
    public let pairedWith: Int?
    /// The event wrap it wore (`Wrap.id`).
    public let wrap: String?

    public init(number: Int, modelId: String, date: Date, line: String? = nil, district: String? = nil,
                street: String? = nil, latitude: Double? = nil, longitude: Double? = nil,
                weatherCode: Int? = nil, temperature: Double? = nil, hasSticker: Bool = false,
                pairedWith: Int? = nil, wrap: String? = nil) {
        self.number = number
        self.modelId = modelId
        self.date = date
        self.line = line
        self.district = district
        self.street = street
        self.latitude = latitude
        self.longitude = longitude
        self.weatherCode = weatherCode
        self.temperature = temperature
        self.hasSticker = hasSticker
        self.pairedWith = pairedWith
        self.wrap = wrap
    }

    /// The line however it was typed: "n14" and "N14" are one.
    public var lineName: String? {
        let name = line?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        return name.isEmpty ? nil : name
    }
}

public struct OwnedVehicle: Hashable, Sendable {
    public let number: Int
    public let modelId: String
    public let timesSeen: Int
    public let firstSeen: Date
    public let lastSeen: Date
    /// The event wraps it was caught in (`Wrap.id`): each one a form of its own.
    public var wraps: Set<String> = []
}

public struct CollectionStats: Sendable {
    public let vehicles: [OwnedVehicle]
    private let byModel: [String: [OwnedVehicle]]

    public init(sightings: [SightingRecord]) {
        let groups = Dictionary(grouping: sightings) { "\($0.modelId)#\($0.number)" }
        vehicles = groups.values.map { g in
            let dates = g.map(\.date)
            return OwnedVehicle(number: g[0].number, modelId: g[0].modelId, timesSeen: g.count,
                                firstSeen: dates.min()!, lastSeen: dates.max()!, wraps: Set(g.compactMap(\.wrap)))
        }.sorted { $0.number < $1.number }
        byModel = Dictionary(grouping: vehicles, by: \.modelId)
    }

    public var caught: Int { vehicles.count }

    /// Every (vehicle, wrap) caught: a vehicle in two wraps is two forms.
    public var wrapForms: Int { vehicles.reduce(0) { $0 + $1.wraps.count } }

    public func owned(modelId: String) -> [OwnedVehicle] { byModel[modelId] ?? [] }
    public func ownedCount(modelId: String) -> Int { byModel[modelId]?.count ?? 0 }

    /// What "you have n of `progressFleet`" counts: catches of this model's vehicles in service
    /// (or of any, once the whole model has left). Retired catches stay in the book on the side.
    public func progress(model: VehicleModel) -> Int {
        (byModel[model.id] ?? []).filter { model.counts($0.number) }.count
    }
    public var modelsTouched: Int { byModel.count }

    public func vehicle(number: Int, modelId: String) -> OwnedVehicle? {
        byModel[modelId]?.first { $0.number == number }
    }

    /// Owned vehicles ordered rarest model first, then by earliest catch. One caught in an event
    /// wrap beats them all: it was out like that for a few weeks.
    public func rarest(catalog: FleetCatalog, limit: Int) -> [OwnedVehicle] {
        vehicles.sorted { a, b in
            if a.wraps.isEmpty != b.wraps.isEmpty { return !a.wraps.isEmpty }
            let fa = catalog.model(id: a.modelId)?.fleet ?? .max
            let fb = catalog.model(id: b.modelId)?.fleet ?? .max
            if fa != fb { return fa < fb }
            return a.firstSeen < b.firstSeen
        }.prefix(limit).map { $0 }
    }

    /// Caught vehicles that count toward the fleet total: today's regular fleet. Vintage, test,
    /// works and unknown models don't, nor retired vehicles or numbers the fleet data hasn't got.
    public func fleetCaught(catalog: FleetCatalog) -> Int {
        vehicles.filter { v in
            catalog.model(id: v.modelId).map { $0.regular && $0.has(v.number) && !$0.isRetired(v.number) } ?? false
        }.count
    }

    /// Share of all known-size fleets that has been caught, 0...1.
    public func fleetShare(catalog: FleetCatalog) -> Double {
        let total = catalog.totalFleet
        guard total > 0 else { return 0 }
        return Double(fleetCaught(catalog: catalog)) / Double(total)
    }
}

public enum Streak {
    /// Consecutive calendar days with at least one sighting, ending today or yesterday.
    public static func days(_ dates: [Date], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = Set(dates.map { calendar.startOfDay(for: $0) })
        var cursor = calendar.startOfDay(for: now)
        if !days.contains(cursor) {
            guard let y = calendar.date(byAdding: .day, value: -1, to: cursor), days.contains(y) else { return 0 }
            cursor = y
        }
        var count = 0
        while days.contains(cursor) {
            count += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor)!
        }
        return count
    }
}

public enum Ordinal {
    /// "3rd" in English, "3." in Polish: the suffix is looked up, so a language without
    /// English's st/nd/rd just maps them all to one.
    public static func string(_ n: Int) -> String {
        let tens = (n / 10) % 10, ones = n % 10
        let suffix = tens == 1 ? String(localized: "ordinal.th", defaultValue: "th")
            : ones == 1 ? String(localized: "ordinal.st", defaultValue: "st")
            : ones == 2 ? String(localized: "ordinal.nd", defaultValue: "nd")
            : ones == 3 ? String(localized: "ordinal.rd", defaultValue: "rd")
            : String(localized: "ordinal.th", defaultValue: "th")
        return "\(n)\(suffix)"
    }
}

public enum RevealHint {
    /// The hint for a catch in an event wrap. `newForm`: the vehicle was in the book already,
    /// but never in this wrap.
    public static func wrapped(_ wrap: Wrap, isNewVehicle: Bool, newForm: Bool) -> String {
        let name = wrap.nameDisplay
        if isNewVehicle || newForm {
            return String(localized: "Caught in its \(name) wrap! It only wears it for a few weeks, so it goes in your book as an edition of its own.")
        }
        return String(localized: "In its \(name) wrap again. You already have this edition; it still counts toward your streak.")
    }

    /// The green hint line on the reveal screen. `owned` includes the new catch.
    /// `firstWorks`: no works car was in the book before this one.
    /// Model names are kept after the word "model" in the sentences, so languages that
    /// decline nouns never have to bend a name like "Solaris Urbino 18".
    public static func text(model: VehicleModel, number: Int, owned: Set<Int>,
                            isNewVehicle: Bool, timesSeen: Int, firstWorks: Bool = false) -> String {
        let name = model.name
        guard isNewVehicle else {
            return String(localized: "Seen it before — that's sighting #\(timesSeen) of \(String(number)). It still counts toward your streak.")
        }
        if model.vintage {
            let left = model.numbers.filter { !owned.contains($0) }.count
            if let guest = model.guest(of: number) {
                let home = AppLanguage.polish ? guest.homePl : guest.home
                return guest.gone == nil
                    ? String(localized: "A guest from \(home) — it's only visiting Warsaw. Nice timing.")
                    : String(localized: "A guest from \(home) that has gone back home. A keepsake now.")
            }
            let intro = model.kind == .tram
                ? String(localized: "A vintage tram — it only comes out on tourist lines. Nice timing.")
                : String(localized: "A vintage bus — it only comes out on tourist lines. Nice timing.")
            let more = left == 0 ? String(localized: "That's all of them.") : String(localized: "\(left) more to find.")
            return "\(intro) \(more)"
        }
        if model.trialOver {
            return String(localized: "Caught from its trial run — it was only in Warsaw for a few weeks. A keepsake now.")
        }
        if model.onTest {
            return String(localized: "Caught on its trial run — it's only in Warsaw for a few weeks. Nice timing.")
        }
        if model.works, firstWorks {
            return String(localized: "Your first works car! It carries no passengers and runs to no timetable.")
        }
        if model.works {
            return String(localized: "A works car — it carries no passengers and runs to no timetable. Good eye.")
        }
        if model.isRetired(number) || model.leaving(of: number).map({ Leaving.isPast($0) }) == true {
            return String(localized: "Caught on its last runs — it's leaving Warsaw. A keepsake now.")
        }
        if model.leaving(of: number) != nil {
            return String(localized: "Its days in Warsaw are numbered — this batch is leaving soon. Good timing.")
        }
        let modelLeft = model.numbersInService.filter { !owned.contains($0) }
        if modelLeft.isEmpty { return String(localized: "That's every \(name) in Warsaw. Model complete.") }
        if let batch = model.batch(containing: number), model.batches.count > 1, let year = batch.year {
            let left = model.inService(batch).filter { !owned.contains($0) }
            let y = String(year)
            switch left.count {
            case 0: return String(localized: "That completes the \(y) batch of \(name). \(modelLeft.count) left in other batches.")
            case 1: return String(localized: "One more — \(String(left[0])) — and the \(y) batch is done.")
            default: return String(localized: "\(left.count) left in the \(y) batch, \(modelLeft.count) \(name) to find overall.")
            }
        }
        if modelLeft.count == 1 { return String(localized: "One more — \(String(modelLeft[0])) — and every \(name) is yours.") }
        if owned.count == 1 { return String(localized: "Your first \(name). \(modelLeft.count) more of them are out there.") }
        let have = owned.filter(model.counts).count
        return String(localized: "\(have) of \(model.progressFleet) \(name) caught — \(modelLeft.count) still to find.")
    }
}
