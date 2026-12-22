import Foundation

/// One vehicle as a shared code writes it: its number, with room above it for the kind and for
/// works cars, so a bus and a tram that share a number stay two vehicles. It says nothing about
/// the model: the phone reading it looks that up in its own fleet data.
public struct VehicleKey: Hashable, Comparable, Sendable {
    public let raw: Int
    static let tram = 100_000, works = 200_000

    public init?(raw: Int) {
        guard (0..<400_000).contains(raw) else { return nil }
        self.raw = raw
    }

    /// Nil for a works car with a code instead of a number: those are kept from a billion up.
    public init?(number: Int, model: VehicleModel) {
        guard (0..<Self.tram).contains(number) else { return nil }
        raw = number + (model.kind == .tram ? Self.tram : 0) + (model.works ? Self.works : 0)
    }

    public var number: Int { raw % Self.tram }
    public static func < (a: VehicleKey, b: VehicleKey) -> Bool { a.raw < b.raw }
}

extension FleetCatalog {
    /// Every numbered vehicle in the fleet data, by the key a shared code uses.
    public func vehiclesByKey() -> [VehicleKey: VehicleModel] {
        var out: [VehicleKey: VehicleModel] = [:]
        for m in models { for n in m.numbers { if let k = VehicleKey(number: n, model: m) { out[k] = m } } }
        return out
    }
}

/// Someone's stats as they travel in a QR code: figures, no photos, places or times of catches.
/// Both sides of a comparison are one of these.
public struct SharedStats: Hashable, Sendable {
    public struct Ranked: Hashable, Sendable {
        public let name: String
        public let count: Int
        public init(name: String, count: Int) { self.name = name; self.count = count }
    }

    public struct Vehicle: Hashable, Sendable {
        public let key: VehicleKey
        /// Times seen, or the year built, or a model's catches, whatever the list is of.
        public let count: Int
        public init(key: VehicleKey, count: Int) { self.key = key; self.count = count }
    }

    public var name: String?
    /// The day it was made, "2026-12-22".
    public var day = ""
    public var period: StatsPeriod = .all
    public var catches = 0
    public var vehicles = 0
    public var models = 0
    public var daysOut = 0
    public var bestStreak = 0
    public var busiestDay = 0
    public var lines = 0
    public var depots = 0
    public var buses = 0
    public var trams = 0
    public var wraps = 0
    /// Share of the fleet, in ten-thousandths, to come out the same after a trip through text.
    public var fleetShare = 0
    public var hours = Array(repeating: 0, count: 24)
    /// Sunday first, as `PeriodStats` has them.
    public var weekdays = Array(repeating: 0, count: 7)
    /// A model is written as one of its vehicles.
    public var topModels: [Vehicle] = []
    public var topLines: [Ranked] = []
    public var topDepots: [Ranked] = []
    public var operators: [Ranked] = []
    public var rarest: VehicleKey?
    public var mostSeen: Vehicle?
    public var oldest: Vehicle?
    public var newest: Vehicle?
    /// Tenths of a degree, and of a year.
    public var coldest: Int?
    public var warmest: Int?
    public var averageAge: Int?
    /// Everything in the book, whatever the period. Only when whoever shares it says so.
    public var collection: Set<VehicleKey>?

    public static let topCount = 3

    public init() {}

    public init(_ s: PeriodStats, catalog: FleetCatalog, name: String? = nil, day: String = "",
                collection: Set<VehicleKey>? = nil) {
        func key(_ number: Int, _ modelId: String) -> VehicleKey? {
            catalog.model(id: modelId).flatMap { VehicleKey(number: number, model: $0) }
        }
        func ranked(_ items: [RankedItem]) -> [Ranked] {
            items.prefix(Self.topCount).map { Ranked(name: $0.name, count: $0.count) }
        }
        self.name = Self.clean(name)
        self.day = day
        self.period = s.period
        catches = s.catches
        vehicles = s.vehicles
        models = s.models
        daysOut = s.daysOut
        bestStreak = s.records.bestStreak?.days ?? 0
        busiestDay = s.records.busiestCount
        lines = s.lines
        depots = s.depots
        buses = s.buses
        trams = s.trams
        wraps = s.wraps
        fleetShare = Int((s.fleetShare * 10_000).rounded())
        hours = s.hours
        weekdays = s.weekdays
        topModels = s.topModels.compactMap { m in
            guard let n = catalog.model(id: m.modelId)?.numbers.first, let k = key(n, m.modelId) else { return nil }
            return Vehicle(key: k, count: m.catches)
        }.prefix(Self.topCount).map { $0 }
        topLines = ranked(s.topLines)
        topDepots = ranked(s.topDepots)
        operators = ranked(s.operators)
        let r = s.records
        rarest = r.rarest.flatMap { key($0.number, $0.modelId) }
        mostSeen = r.mostSeen.flatMap { v in key(v.number, v.modelId).map { Vehicle(key: $0, count: v.times) } }
        oldest = r.oldest.flatMap { v in key(v.record.number, v.record.modelId).map { Vehicle(key: $0, count: v.year) } }
        newest = r.newest.flatMap { v in key(v.record.number, v.record.modelId).map { Vehicle(key: $0, count: v.year) } }
        coldest = r.coldest?.temperature.map { Int(($0 * 10).rounded()) }
        warmest = r.warmest?.temperature.map { Int(($0 * 10).rounded()) }
        averageAge = r.averageAge.map { Int(($0 * 10).rounded()) }
        self.collection = collection
    }

    /// Everything caught, for `collection`.
    public static func collection(of records: [SightingRecord], catalog: FleetCatalog) -> Set<VehicleKey> {
        Set(records.compactMap { r in catalog.model(id: r.modelId).flatMap { VehicleKey(number: r.number, model: $0) } })
    }

    /// What fits of a name: 20 letters. Counted in bytes too, as one emoji can weigh as much as
    /// a whole name and the code would grow with it.
    public static func clipped(_ name: String) -> String {
        var out = name.prefix(20)
        while out.utf8.count > 48 { out.removeLast() }
        return String(out)
    }

    static func clean(_ name: String?) -> String? {
        let line = (name ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : clipped(line)
    }

    /// The same figures, whoever's name is on them: your own code, scanned back.
    public func sameFigures(as other: SharedStats) -> Bool {
        func bare(_ s: SharedStats) -> SharedStats {
            var s = s
            s.name = nil
            s.day = ""
            s.collection = nil
            return s
        }
        return bare(self) == bare(other)
    }
}

/// Writes `SharedStats` as `tabor://stats/1/c_412/v_366/…` and reads it back. The iPhone's own
/// Camera opens the link in TABOR, and it needs no network.
public enum StatsCode {
    /// Goes up only when an older TABOR would read a code wrongly. A new figure is a new key,
    /// which an older one skips.
    public static let version = 1
    static let host = "stats"
    static let maxLength = 6000
    /// The longest one shown. A QR code holds 2953, but near that its squares are too small to
    /// read off a phone. Half of today's fleet in the list comes to about 1600, and half of one
    /// twice the size to 2400.
    public static let maxShown = 2300

    public enum Problem: Error, Hashable, Sendable { case notTabor, newer, broken }

    // MARK: Writing

    public static func encode(_ s: SharedStats) -> String {
        var parts = ["\(version)"]
        func add(_ key: String, _ value: String) { parts.append("\(key)_\(value)") }
        func add(_ key: String, _ value: Int?) { if let value { add(key, String(value)) } }
        func ranked(_ key: String, _ items: [SharedStats.Ranked]) {
            if !items.isEmpty { add(key, items.map { "\(escape($0.name))-\($0.count)" }.joined(separator: ".")) }
        }
        func vehicles(_ key: String, _ items: [SharedStats.Vehicle]) {
            if !items.isEmpty { add(key, items.map { "\($0.key.raw)-\($0.count)" }.joined(separator: ".")) }
        }
        if let name = SharedStats.clean(s.name) { add("n", escape(name)) }
        add("t", s.day.filter(\.isNumber))
        switch s.period {
        case .all: add("p", "all")
        case .year(let y): add("p", y)
        case .month(let y, let m): add("p", "\(y).\(m)")
        }
        add("c", s.catches)
        add("v", s.vehicles)
        add("m", s.models)
        add("d", s.daysOut)
        add("s", s.bestStreak)
        add("nd", s.busiestDay)
        add("l", s.lines)
        add("z", s.depots)
        add("b", s.buses)
        add("r", s.trams)
        add("w", s.wraps)
        add("q", s.fleetShare)
        add("g", s.hours.map(String.init).joined(separator: "."))
        add("u", s.weekdays.map(String.init).joined(separator: "."))
        vehicles("tm", s.topModels)
        ranked("tl", s.topLines)
        ranked("td", s.topDepots)
        ranked("op", s.operators)
        add("rz", s.rarest?.raw)
        vehicles("tp", s.mostSeen.map { [$0] } ?? [])
        vehicles("st", s.oldest.map { [$0] } ?? [])
        vehicles("no", s.newest.map { [$0] } ?? [])
        add("tz", s.coldest)
        add("tc", s.warmest)
        add("wi", s.averageAge)
        if let packed = s.collection.flatMap(pack) { add("x", packed) }
        return "\(scheme)://\(host)/" + parts.joined(separator: "/")
    }

    static let scheme = "tabor"

    /// Only letters and digits, so a name can't be taken for the marks between the figures.
    private static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z"))
            .union(CharacterSet(charactersIn: "0"..."9"))) ?? ""
    }

    /// One bit per vehicle, deflated: smaller than any list of numbers past the first hundred
    /// catches, and it never grows with a big book. Works between phones with different fleet data.
    private static func pack(_ keys: Set<VehicleKey>) -> String? {
        var bits = [UInt8](repeating: 0, count: (keys.max()?.raw ?? 0) / 8 + 1)
        for k in keys { bits[k.raw / 8] |= 1 << (k.raw % 8) }
        return (try? (Data(bits) as NSData).compressed(using: .zlib)).map {
            ($0 as Data).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "~").replacingOccurrences(of: "=", with: "")
        }
    }

    // MARK: Reading

    /// Whether a link is one of these at all, for the app to tell it from a widget's.
    public static func isStats(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme && url.host == host }

    public static func decode(_ text: String) -> Result<SharedStats, Problem> {
        let prefix = "\(scheme)://\(host)/"
        guard text.lowercased().hasPrefix(prefix) else { return .failure(.notTabor) }
        guard text.utf8.count <= maxLength else { return .failure(.broken) }
        let parts = text.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard let v = parts.first.flatMap({ Int($0) }), v > 0 else { return .failure(.broken) }
        guard v <= version else { return .failure(.newer) }

        var fields: [String: String] = [:]
        for p in parts.dropFirst() {
            guard let cut = p.firstIndex(of: "_") else { continue }
            fields[String(p[..<cut])] = String(p[p.index(after: cut)...])
        }
        /// Someone else's text: a figure is only taken when it could be one.
        func count(_ key: String) -> Int { fields[key].flatMap { Int($0) }.map { min(max($0, 0), 9_999_999) } ?? 0 }
        func counts(_ key: String, _ n: Int) -> [Int] {
            let all = (fields[key] ?? "").split(separator: ".").compactMap { Int($0) }
            return all.count == n ? all.map { min(max($0, 0), 9_999_999) } : Array(repeating: 0, count: n)
        }
        func small(_ key: String, _ range: ClosedRange<Int>) -> Int? { fields[key].flatMap { Int($0) }.flatMap { range.contains($0) ? $0 : nil } }
        func pairs(_ key: String) -> [(String, Int)] {
            (fields[key] ?? "").split(separator: ".").prefix(SharedStats.topCount).compactMap { item in
                let bits = item.split(separator: "-")
                guard bits.count == 2, let n = Int(bits[1]), (0...9_999_999).contains(n) else { return nil }
                return (String(bits[0]), n)
            }
        }
        func ranked(_ key: String) -> [SharedStats.Ranked] {
            pairs(key).compactMap { p in
                p.0.removingPercentEncoding.map { SharedStats.Ranked(name: String($0.prefix(40)), count: p.1) }
            }
        }
        func vehicles(_ key: String) -> [SharedStats.Vehicle] {
            pairs(key).compactMap { p in
                Int(p.0).flatMap { VehicleKey(raw: $0) }.map { SharedStats.Vehicle(key: $0, count: p.1) }
            }
        }
        guard fields["c"].flatMap({ Int($0) }) != nil, let period = period(fields["p"] ?? "all") else { return .failure(.broken) }

        var s = SharedStats()
        s.name = SharedStats.clean(fields["n"]?.removingPercentEncoding)
        s.day = day(fields["t"] ?? "")
        s.period = period
        s.catches = count("c")
        s.vehicles = count("v")
        s.models = count("m")
        s.daysOut = count("d")
        s.bestStreak = count("s")
        s.busiestDay = count("nd")
        s.lines = count("l")
        s.depots = count("z")
        s.buses = count("b")
        s.trams = count("r")
        s.wraps = count("w")
        s.fleetShare = min(count("q"), 10_000)
        s.hours = counts("g", 24)
        s.weekdays = counts("u", 7)
        s.topModels = vehicles("tm")
        s.topLines = ranked("tl")
        s.topDepots = ranked("td")
        s.operators = ranked("op")
        s.rarest = fields["rz"].flatMap { Int($0) }.flatMap { VehicleKey(raw: $0) }
        s.mostSeen = vehicles("tp").first
        s.oldest = vehicles("st").first
        s.newest = vehicles("no").first
        s.coldest = small("tz", -900...900)
        s.warmest = small("tc", -900...900)
        s.averageAge = small("wi", 0...3000)
        if let x = fields["x"] {
            // Half a list would tell you to go and catch the wrong things.
            guard let keys = unpack(x) else { return .failure(.broken) }
            s.collection = keys
        }
        return .success(s)
    }

    private static func period(_ text: String) -> StatsPeriod? {
        if text == "all" { return .all }
        let n = text.split(separator: ".").compactMap { Int($0) }
        guard let y = n.first, (2000...2200).contains(y) else { return nil }
        if n.count == 1 { return .year(y) }
        return n.count == 2 && (1...12).contains(n[1]) ? .month(year: y, month: n[1]) : nil
    }

    private static func day(_ digits: String) -> String {
        guard digits.count == 8, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "" }
        let d = Array(digits)
        return "\(String(d[0..<4]))-\(String(d[4..<6]))-\(String(d[6..<8]))"
    }

    private static func unpack(_ text: String) -> Set<VehicleKey>? {
        var b64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "~", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let packed = Data(base64Encoded: b64), let bits = try? (packed as NSData).decompressed(using: .zlib) as Data,
              bits.count <= 50_000 else { return nil }
        var out = Set<VehicleKey>()
        for (i, byte) in bits.enumerated() where byte != 0 {
            for bit in 0..<8 where byte & (1 << bit) != 0 { if let k = VehicleKey(raw: i * 8 + bit) { out.insert(k) } }
        }
        return out
    }
}
