import Foundation

public enum VehicleKind: String, Codable, Sendable, CaseIterable {
    case bus = "BUS"
    case tram = "TRAM"

    /// The caps label shown on tags. `rawValue` is stored and parsed, so it never changes.
    public var name: String {
        switch self {
        case .bus: String(localized: "BUS", comment: "Vehicle kind tag")
        case .tram: String(localized: "TRAM", comment: "Vehicle kind tag")
        }
    }
}

/// One operator's vehicles of one model from the same production year — the design's
/// "2024 BATCH · R-1 WORONICZA · 1970—1987" section.
public struct Batch: Codable, Hashable, Sendable {
    public let year: Int?
    public let depotCode: String
    public let depotName: String
    /// Short name, e.g. "MZA", "KMKM". Fleet files before 2026-10-03 have none.
    public let `operator`: String?
    public let numbers: [Int]

    public init(year: Int?, depotCode: String, depotName: String, operator: String? = nil, numbers: [Int]) {
        self.year = year
        self.depotCode = depotCode
        self.depotName = depotName
        self.operator = `operator`
        self.numbers = numbers
    }

    public var rangeDisplay: String { NumberSpan.display(numbers) }

    /// "R-1 WORONICZA", or just the depot name when it has no R-code.
    public var depotDisplay: String {
        (depotCode.isEmpty ? depotName : "\(depotCode) \(depotName)").uppercased()
    }

    /// The depot, or the owner when there's none (KMKM's preserved buses): "KMKM".
    public var placeDisplay: String {
        depotName.isEmpty ? (self.operator ?? "").uppercased() : depotDisplay
    }
}

/// Vehicles whose time in Warsaw ends on a known day (a contract ending, a sale), from a
/// hand-kept, sourced list in fetch_fleet.py: HUNT tags them LEAVING, then LAST RUNS.
public struct Leaving: Codable, Hashable, Sendable {
    /// Their last day (ISO date), e.g. "2026-11-30".
    public let until: String
    public let numbers: [Int]
    /// Whose batch it is, e.g. "ReloBus": what retired vehicles of the same batch go by.
    public let `operator`: String?
    /// Why they're leaving, as a source says it, in English and Polish, and the source.
    public let about: String?
    public let aboutPl: String?
    public let source: String?

    public init(until: String, numbers: [Int], operator: String? = nil, about: String? = nil,
                aboutPl: String? = nil, source: String? = nil) {
        self.until = until
        self.numbers = numbers
        self.operator = `operator`
        self.about = about
        self.aboutPl = aboutPl
        self.source = source
    }

    /// `about` in the app's language.
    public var aboutDisplay: String? { AppLanguage.polish ? aboutPl ?? about : about }

    /// The last day has gone by (in Warsaw): what's still running is on its LAST RUNS.
    public static func isPast(_ until: String, now: Date = Date()) -> Bool { Wrap.day(now) > until }

    /// The last day as a date (noon in Warsaw), for showing.
    public static func date(_ until: String) -> Date? { Wrap.parse(until) }
}

/// Something worth knowing about one vehicle ("spent two weeks in Berlin in 2016"), written by
/// TABOR from a source it links. Not czynaczas.pl's remarks: those are theirs and come from the proxy.
public struct VehicleNote: Codable, Hashable, Sendable {
    public let pl: String
    public let en: String
    /// Where the facts come from, e.g. "htp.org.pl", and its page. A note about TABOR itself has none.
    public let source: String?
    public let url: String?
    /// Set when this note already says what czynaczas.pl's remark does, so the page shows only ours.
    public let coversRemark: Bool?

    public init(pl: String, en: String, source: String? = nil, url: String? = nil, coversRemark: Bool? = nil) {
        self.pl = pl
        self.en = en
        self.source = source
        self.url = url
        self.coversRemark = coversRemark
    }

    /// In the app's language.
    public var text: String { AppLanguage.polish ? pl : en }
}

/// A heritage car another city has lent Warsaw (Gdańsk's Bergmann #266), from a hand-kept, sourced
/// list in fetch_fleet.py. Its owner is its batch's operator ("GAiT").
public struct Guest: Codable, Hashable, Sendable {
    /// Where it's from: "Gdańsk", and in Polish as "z …" and "do …" need it, "Gdańska".
    public let home: String
    public let homePl: String
    /// The day it went back home (ISO date), once it has. It stays in the book for the people
    /// who caught it.
    public let gone: String?

    public init(home: String, homePl: String, gone: String? = nil) {
        self.home = home
        self.homePl = homePl
        self.gone = gone
    }

    /// `home` in the app's language, in caps for tags: "GDAŃSK", or "GDAŃSKA" after "Z".
    public var homeTag: String { (AppLanguage.polish ? homePl : home).uppercased() }

    /// "ON LOAN FROM GDAŃSK", or "BACK TO GDAŃSK" once it has gone home.
    public var tag: String {
        gone == nil ? String(localized: "ON LOAN FROM \(homeTag)") : String(localized: "BACK TO \(homeTag)")
    }
}

public struct VehicleModel: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    /// In the app's language: works cars are named for their type and job ("Gdańsk type K
    /// welding car"), so they come with a Polish name (`namePl` in fleet.json). Every other
    /// name is the same in both.
    public let name: String
    public let namePl: String?
    public let make: String
    /// ZTM's own "make type" string, e.g. "MAN A23" for the Lion's City G.
    public let code: String?
    public let kind: VehicleKind
    public let operators: [String]
    /// Every vehicle of this model the book has had, retired ones included: the tier goes by it,
    /// so stickers keep their colour as a model dwindles. Today's fleet is `inService`.
    public let fleet: Int
    public let firstYear: Int?
    public let lastYear: Int?
    public let batches: [Batch]
    /// Tourist-line / museum stock: only out on summer weekends or special events.
    public let vintage: Bool
    /// On loan for a trial run: out for a few weeks, then gone.
    public let onTest: Bool
    /// Tramwaje Warszawskie's own works cars (measurement, transport, welding): never carry
    /// passengers, out on no timetable. Never `vintage` as well: `works` wins.
    public let works: Bool
    /// Where a test vehicle runs, e.g. "LINE 106 · ALSO 122, 123 · TRIAL UNTIL 30 SEP 2026".
    public let runs: String?
    /// When a test vehicle is here, e.g. "ON TRIAL SEP 2026": shown where the build year
    /// would be, which for a demo bus is neither known nor the point.
    public let trial: String?
    /// `runs` and `trial` in Polish. Hand-written in fetch_fleet.py; older fleet files lack them.
    public let runsPl: String?
    public let trialPl: String?
    /// The day a test vehicle's trial ended (ISO date), once it has: the vehicle is no longer running,
    /// but stays in the book for the people who caught it. Older fleet files lack it.
    public let trialEnded: String?
    /// From the city's open data; older fleet files and vehicles it doesn't list have none.
    public let specs: ModelSpecs?
    /// Vehicles the city lists under another type with other specs (the 2019–20 Lion's City Gs
    /// are CNG, the 2010 ones diesel); everything else has `specs`.
    public let variants: [SpecVariant]
    /// Vehicles not in ZTM's usual paint, by fleet number (JSON keys are strings), from a
    /// hand-checked list in fetch_fleet.py; see `Livery`.
    public let liveries: [String: String]?
    /// Solaris Urbino generations, buses by generation ("3": [8300, …]), from a hand-checked
    /// list in fetch_fleet.py. Older fleet files lack it; a bus missing from it has none.
    public let generations: [String: [Int]]
    /// TABOR's own notes on single vehicles, by fleet number (JSON keys are strings), from a
    /// hand-kept, sourced list in fetch_fleet.py. Older fleet files lack it.
    public let notes: [String: VehicleNote]
    /// Its trams run as two coupled cars, each with its own fleet number.
    public let coupled: Bool
    /// Cars that always run together, e.g. [[1000, 1001]]. In a model that isn't `coupled`,
    /// only these cars are.
    public let sets: [[Int]]
    /// The sets its cars usually run in, per tramwar.pl, e.g. [[1282, 1281]]. Unlike `sets`
    /// they can change (after a crash, a works visit), so they're only ever a suggestion.
    public let pairs: [[Int]]
    /// Its cars with no motor of their own, e.g. the vintage ND #1620: they run hitched behind a
    /// car of a model that `tows`, any one of them, so they're paired across models.
    public let trailers: [Int]
    /// Its cars (other than its own `trailers`) can pull a trailer.
    public let tows: Bool
    /// Ids its numbers had before a model was split, e.g. the 120N Tramicus was part of
    /// `tram-pesa-120n`: catches filed under one of them move here (`FleetCatalog.moved`).
    public let formerly: [String]
    /// Vehicles that have left (gone from the city's list): in `batches`, `numbers` and `fleet`
    /// here, so the people who caught them keep them, but no longer part of today's fleet.
    /// fleet.json carries them apart, under "retiredBatches", so apps from before them never see
    /// them; decoding puts them back into their batches.
    public let retired: Set<Int>
    /// Batches with a known last day in Warsaw. Older fleet files lack it.
    public let leaving: [Leaving]
    /// Heritage cars lent by other cities, by fleet number (JSON keys are strings). Always
    /// `vintage` too. Older fleet files lack it.
    public let guests: [String: Guest]

    public init(id: String, name: String, namePl: String? = nil, make: String, code: String? = nil, kind: VehicleKind,
                operators: [String], fleet: Int, firstYear: Int?, lastYear: Int?, batches: [Batch],
                vintage: Bool = false, onTest: Bool = false, works: Bool = false, runs: String? = nil,
                trial: String? = nil, runsPl: String? = nil, trialPl: String? = nil, trialEnded: String? = nil,
                specs: ModelSpecs? = nil,
                variants: [SpecVariant] = [],
                liveries: [String: String]? = nil, generations: [String: [Int]] = [:], notes: [String: VehicleNote] = [:],
                coupled: Bool = false, sets: [[Int]] = [], pairs: [[Int]] = [],
                trailers: [Int] = [], tows: Bool = false, formerly: [String] = [],
                retired: Set<Int> = [], leaving: [Leaving] = [], guests: [String: Guest] = [:]) {
        self.id = id
        self.name = name
        self.namePl = namePl
        self.make = make
        self.code = code
        self.kind = kind
        self.operators = operators
        self.fleet = fleet
        self.firstYear = firstYear
        self.lastYear = lastYear
        self.batches = batches
        self.vintage = vintage && !works
        self.onTest = onTest
        self.works = works
        self.runs = runs
        self.trial = trial
        self.runsPl = runsPl
        self.trialPl = trialPl
        self.trialEnded = trialEnded
        self.specs = specs
        self.variants = variants
        self.liveries = liveries
        self.generations = generations
        self.notes = notes
        self.coupled = coupled
        self.sets = sets
        self.pairs = pairs
        self.trailers = trailers
        self.tows = tows
        self.formerly = formerly
        self.retired = retired
        self.leaving = leaving
        self.guests = guests
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, namePl, make, code, kind, operators, fleet, firstYear, lastYear, batches, vintage, onTest, works, runs, trial,
             runsPl, trialPl, trialEnded, specs, variants, liveries, generations, notes, coupled, sets, pairs, trailers, tows, formerly,
             retired, leaving, guests
    }

    private enum RetiredKeys: String, CodingKey { case retiredBatches }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let english = try c.decode(String.self, forKey: .name)
        namePl = try? c.decodeIfPresent(String.self, forKey: .namePl)
        name = AppLanguage.polish ? namePl ?? english : english
        make = try c.decode(String.self, forKey: .make)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        kind = try c.decode(VehicleKind.self, forKey: .kind)
        operators = try c.decode([String].self, forKey: .operators)
        let inService = try c.decode(Int.self, forKey: .fleet)
        firstYear = try c.decodeIfPresent(Int.self, forKey: .firstYear)
        lastYear = try c.decodeIfPresent(Int.self, forKey: .lastYear)
        // Retired vehicles back into their batches (one of the same year, depot and operator),
        // or batches of their own.
        var batches = try c.decode([Batch].self, forKey: .batches)
        let gone = (try? decoder.container(keyedBy: RetiredKeys.self)
            .decodeIfPresent([Batch].self, forKey: .retiredBatches)) ?? []
        for g in gone {
            if let i = batches.firstIndex(where: { $0.year == g.year && $0.depotCode == g.depotCode
                                                   && $0.depotName == g.depotName && $0.operator == g.operator }) {
                let b = batches[i]
                batches[i] = Batch(year: b.year, depotCode: b.depotCode, depotName: b.depotName, operator: b.operator,
                                   numbers: (b.numbers + g.numbers).sorted())
            } else {
                batches.append(g)
            }
        }
        self.batches = batches
        retired = Set(gone.flatMap(\.numbers))
        fleet = inService + retired.count
        works = (try? c.decodeIfPresent(Bool.self, forKey: .works)) ?? false
        vintage = try (c.decodeIfPresent(Bool.self, forKey: .vintage) ?? false) && !works
        onTest = try c.decodeIfPresent(Bool.self, forKey: .onTest) ?? false
        runs = try c.decodeIfPresent(String.self, forKey: .runs)
        trial = try c.decodeIfPresent(String.self, forKey: .trial)
        runsPl = try c.decodeIfPresent(String.self, forKey: .runsPl)
        trialPl = try c.decodeIfPresent(String.self, forKey: .trialPl)
        trialEnded = try c.decodeIfPresent(String.self, forKey: .trialEnded)
        // Optional extras: a malformed one is dropped rather than failing the whole file.
        specs = try? c.decodeIfPresent(ModelSpecs.self, forKey: .specs)
        variants = (try? c.decodeIfPresent([SpecVariant].self, forKey: .variants)) ?? []
        liveries = try? c.decodeIfPresent([String: String].self, forKey: .liveries)
        generations = (try? c.decodeIfPresent([String: [Int]].self, forKey: .generations)) ?? [:]
        notes = (try? c.decodeIfPresent([String: VehicleNote].self, forKey: .notes)) ?? [:]
        coupled = try c.decodeIfPresent(Bool.self, forKey: .coupled) ?? false
        sets = (try? c.decodeIfPresent([[Int]].self, forKey: .sets)) ?? []
        pairs = (try? c.decodeIfPresent([[Int]].self, forKey: .pairs)) ?? []
        trailers = (try? c.decodeIfPresent([Int].self, forKey: .trailers)) ?? []
        tows = (try? c.decodeIfPresent(Bool.self, forKey: .tows)) ?? false
        formerly = (try? c.decodeIfPresent([String].self, forKey: .formerly)) ?? []
        leaving = (try? c.decodeIfPresent([Leaving].self, forKey: .leaving)) ?? []
        guests = (try? c.decodeIfPresent([String: Guest].self, forKey: .guests)) ?? [:]
    }

    /// A special paint job, if this vehicle has one.
    public func livery(of number: Int) -> Livery? { liveries?[String(number)].flatMap { Livery(rawValue: $0) } }

    /// TABOR's own note on this vehicle, if it has one.
    public func note(of number: Int) -> VehicleNote? { notes[String(number)] }

    /// Where this car is from, if another city lent it.
    public func guest(of number: Int) -> Guest? { guests[String(number)] }

    /// Every car of it is a guest from another city (the Gdańsk Bergmann), so it's where they're
    /// from that says where to find it, not Warsaw's tourist lines.
    public var allGuests: Bool { !numbers.isEmpty && numbers.allSatisfy { guest(of: $0) != nil } }

    /// Which Solaris Urbino generation this bus is, if the fleet file knows.
    public func generation(of number: Int) -> UrbinoGeneration? {
        generations.first { $0.value.contains(number) }.flatMap { Int($0.key).flatMap(UrbinoGeneration.init) }
    }

    /// The name with this vehicle's generation in it, spotter-style, right after the length:
    /// "Solaris Urbino 18 IV electric", "Solaris Urbino 8.9 LE III". Just `name` without one.
    public func name(of number: Int) -> String {
        guard let g = generation(of: number) else { return name }
        guard let r = name.range(of: #"Urbino \d+(?:[.,]\d+)?(?: LE)?"#, options: .regularExpression) else {
            return "\(name) \(g.roman)"
        }
        return name.replacingCharacters(in: r, with: "\(name[r]) \(g.roman)")
    }

    /// `trial` in the app's language.
    public var trialDisplay: String? { AppLanguage.polish ? trialPl ?? trial : trial }

    public var numbers: [Int] { batches.flatMap(\.numbers).sorted() }

    /// This model with `more` of it: coded works cars come as a model of their own under
    /// fleet.json's `codedWorksModels`, so builds that can't show a code never see them, and
    /// join the works model of their type and job here.
    public func adding(_ more: VehicleModel) -> VehicleModel {
        VehicleModel(id: id, name: name, namePl: namePl, make: make, code: code, kind: kind,
                     operators: operators + more.operators.filter { !operators.contains($0) },
                     fleet: fleet + more.fleet,
                     firstYear: [firstYear, more.firstYear].compactMap { $0 }.min(),
                     lastYear: [lastYear, more.lastYear].compactMap { $0 }.max(),
                     batches: batches + more.batches, vintage: vintage, onTest: onTest, works: works,
                     runs: runs, trial: trial, runsPl: runsPl, trialPl: trialPl, trialEnded: trialEnded,
                     specs: specs, variants: variants,
                     liveries: liveries, generations: generations, notes: notes.merging(more.notes) { a, _ in a },
                     coupled: coupled, sets: sets, pairs: pairs, trailers: trailers, tows: tows, formerly: formerly,
                     retired: retired.union(more.retired), leaving: leaving + more.leaving,
                     guests: guests.merging(more.guests) { a, _ in a })
    }

    public var yearsDisplay: String? {
        guard let a = firstYear else { return nil }
        guard let b = lastYear, b != a else { return String(a) }
        return "\(a)—\(b)"
    }

    public var rangeDisplay: String { NumberSpan.display(numbers) }

    /// A test vehicle whose trial is over: no longer running.
    public var trialOver: Bool { onTest && trialEnded != nil }

    /// Regular service stock: what the fleet %, the set badges and the rarity tiers are
    /// about. Vintage, test and works vehicles are extras on the side, and so is a model
    /// that has left Warsaw altogether.
    public var regular: Bool { serviceStock && !retiredOut }

    /// Built for passenger service: not vintage, test or works stock, whether or not it has
    /// left Warsaw since (a retired Urbino still counts as a veteran).
    public var serviceStock: Bool { !vintage && !onTest && !works }

    // MARK: Retired vehicles

    /// This vehicle has left: gone from the city's list.
    public func isRetired(_ number: Int) -> Bool { retired.contains(number) }

    /// Today's fleet: the vehicles still in service.
    public var inService: Int { fleet - retired.count }

    /// Every vehicle of it has left Warsaw: BOOK puts it on the RETIRED shelf.
    public var retiredOut: Bool { !retired.isEmpty && inService <= 0 }

    public var numbersInService: [Int] { numbers.filter { !retired.contains($0) } }

    /// A batch's vehicles still in service.
    public func inService(_ batch: Batch) -> [Int] { batch.numbers.filter { !retired.contains($0) } }

    /// What "you have n of …" counts against: today's fleet, or, for a model that has left
    /// altogether, every vehicle it had.
    public var progressFleet: Int { retiredOut ? fleet : inService }

    /// What completing these vehicles (a model's, a batch's) takes: the ones still in service,
    /// plus the retired ones you caught, so a retirement never undoes a set you had. Once all
    /// of them have left, every one of them: two catches on the last day aren't the whole set.
    public func needed(_ numbers: [Int], mine: Set<Int>) -> [Int] {
        guard numbers.contains(where: { !retired.contains($0) }) else { return numbers }
        return numbers.filter { !retired.contains($0) || mine.contains($0) }
    }

    /// A retired vehicle of a model still in service: counted on its own, not against today's fleet.
    public func countsApart(_ number: Int) -> Bool { !retiredOut && retired.contains(number) }

    /// Whether a catch of this vehicle counts toward `progressFleet`. One the city's list hasn't
    /// got, put on this model by hand, isn't one of those, as in the fleet %.
    public func counts(_ number: Int) -> Bool { has(number) && !countsApart(number) }

    /// The last day in Warsaw (ISO date) of a vehicle whose batch is leaving, if it is.
    public func leaving(of number: Int) -> String? { departure(of: number)?.until }

    /// Why this vehicle's batch is leaving or has left: its own entry, or, for one already
    /// retired, the entry of its batch's operator ("ReloBus's contract ended…").
    public func departure(of number: Int) -> Leaving? {
        if let own = leaving.first(where: { $0.numbers.contains(number) }) { return own }
        guard isRetired(number), let op = batch(containing: number)?.operator else { return nil }
        return leaving.first { $0.operator == op }
    }

    /// Vintage, test and works stock get their own tier whatever their size: they aren't rare,
    /// they're seasonal, passing through, or not for passengers.
    public var tier: Tier { works ? .works : vintage ? .vintage : onTest ? .onTest : Tier.of(fleet: fleet) }

    /// Where to find a vintage, test or works vehicle, e.g. "TOURIST LINES T & 36 · SUMMER WEEKENDS".
    public var whereToFind: String? {
        if retiredOut { return String(localized: "ALL RETIRED · NO LONGER RUNNING") }
        if works { return String(localized: "TRACK AND WIRE WORK · NO TIMETABLE") }
        if vintage, allGuests {
            let all = numbers.compactMap { guest(of: $0) }
            let homes = all.map(\.homeTag).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: ", ")
            return all.allSatisfy { $0.gone != nil }
                ? String(localized: "BACK TO \(homes) · NO LONGER IN WARSAW")
                : String(localized: "ON LOAN FROM \(homes) · TOURIST LINES & EVENTS")
        }
        if vintage {
            return kind == .tram ? String(localized: "TOURIST LINES T & 36 · SUMMER WEEKENDS")
                : String(localized: "TOURIST LINE 100 & EVENTS · SUMMER WEEKENDS")
        }
        return onTest ? (AppLanguage.polish ? runsPl ?? runs : runs) : nil
    }

    /// `whereToFind` without the lines a test vehicle was meant to run on, for while the live
    /// feed shows the one it's really on: ZTM put #956 on 118 and 171, and it ran 251 and 519.
    /// Nil if nothing's left.
    public var whereToFindBesidesLines: String? {
        let kept = (whereToFind ?? "").components(separatedBy: " · ").filter {
            !$0.isEmpty && $0.range(of: #"\bLINE|\bLINI"#, options: .regularExpression) == nil
        }
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }

    public func batch(containing number: Int) -> Batch? {
        batches.first { $0.numbers.contains(number) }
    }

    public func has(_ number: Int) -> Bool { batch(containing: number) != nil }

    /// This car runs coupled to another, so a catch can add its partner.
    public func isCoupled(_ number: Int) -> Bool {
        has(number) && (coupled || sets.contains { $0.contains(number) })
    }

    /// A car with no motor, pulled by a car of a model that `tows`.
    public func isTrailer(_ number: Int) -> Bool { has(number) && trailers.contains(number) }

    /// A car that can pull a trailer.
    public func pullsTrailers(_ number: Int) -> Bool { tows && has(number) && !trailers.contains(number) }

    /// A catch of this car can add a second car: a coupled tram's other car, a trailer's
    /// motor car, or a motor car's trailer.
    public func takesSecondCar(_ number: Int) -> Bool {
        isCoupled(number) || isTrailer(number) || pullsTrailers(number)
    }

    /// The car it always runs with, if it's in a fixed set.
    public func fixedPartner(of number: Int) -> Int? {
        sets.first { $0.contains(number) }?.first { $0 != number }
    }

    /// The cars it usually runs with (one, or two in a three-car set), if tramwar.pl knows.
    public func usualPartners(of number: Int) -> [Int] {
        pairs.first { $0.contains(number) }?.filter { $0 != number } ?? []
    }

    /// This vehicle's own specs.
    public func specs(of number: Int) -> ModelSpecs? {
        variants.first { $0.numbers.contains(number) }?.specs ?? specs
    }

    /// The specs across the whole model, for its page.
    public var spread: SpecsSpread? {
        guard let specs else { return nil }
        let odd = variants.reduce(0) { $0 + $1.numbers.count }
        return SpecsSpread([(specs, max(fleet - odd, 0))] + variants.map { ($0.specs, $0.numbers.count) })
    }

    /// The one drive all of a batch shares, when the model has more than one (else nil).
    public func drive(of batch: Batch) -> ModelSpecs.Drive? {
        guard !variants.isEmpty, (spread?.drives.count ?? 0) > 1 else { return nil }
        let drives = Set(batch.numbers.map { specs(of: $0)?.drive })
        return drives.count == 1 ? drives.first ?? nil : nil
    }
}

public struct SpecVariant: Codable, Hashable, Sendable {
    public let specs: ModelSpecs
    public let numbers: [Int]

    public init(specs: ModelSpecs, numbers: [Int]) {
        self.specs = specs
        self.numbers = numbers
    }
}

/// A model's specs over all its vehicles: one value where they agree, the range where they don't.
public struct SpecsSpread: Equatable, Sendable {
    public let metres: ClosedRange<Double>?
    /// Most vehicles first.
    public let drives: [ModelSpecs.Drive]
    public let seats: ClosedRange<Int>?
    public let places: ClosedRange<Int>?
    public let airCon: AirCon?
    /// The main type's: a low-floor model with one odd tram is still low floor.
    public let floor: ModelSpecs.Floor?

    public enum AirCon: Sendable { case all, none, some }

    /// The model's main specs first, then the variants, each with how many vehicles have it.
    init(_ groups: [(specs: ModelSpecs, count: Int)]) {
        func span<T: Comparable>(_ values: [T?]) -> ClosedRange<T>? {
            let known = values.compactMap { $0 }
            guard let lo = known.min(), let hi = known.max() else { return nil }
            return lo...hi
        }
        let all = groups.map(\.specs)
        metres = span(all.map(\.metres))
        seats = span(all.map(\.seats))
        places = span(all.map(\.places))
        var byDrive: [ModelSpecs.Drive: Int] = [:]
        for g in groups { if let d = g.specs.drive { byDrive[d, default: 0] += g.count } }
        drives = byDrive.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }.map(\.key)
        let cooled = Set(all.compactMap(\.airCon))
        airCon = cooled.count > 1 ? .some : cooled.first.map { $0 ? .all : .none }
        floor = groups.first?.specs.floor
    }
}

/// What the city's open data says about a model (from the type most of its vehicles are), or a
/// `SpecVariant` of it.
public struct ModelSpecs: Codable, Hashable, Sendable {
    /// Millimetres.
    public let length: Int?
    public let drive: Drive?
    public let seats: Int?
    /// Seated and standing.
    public let places: Int?
    public let airCon: Bool?
    public let floor: Floor?

    public init(length: Int? = nil, drive: Drive? = nil, seats: Int? = nil, places: Int? = nil,
                airCon: Bool? = nil, floor: Floor? = nil) {
        self.length = length
        self.drive = drive
        self.seats = seats
        self.places = places
        self.airCon = airCon
        self.floor = floor
    }

    private enum CodingKeys: String, CodingKey { case length, drive, seats, places, airCon, floor }

    /// A drive or floor added in a later version is skipped, not fatal.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        length = try c.decodeIfPresent(Int.self, forKey: .length)
        drive = (try? c.decodeIfPresent(String.self, forKey: .drive))?.flatMap { Drive(rawValue: $0) }
        seats = try c.decodeIfPresent(Int.self, forKey: .seats)
        places = try c.decodeIfPresent(Int.self, forKey: .places)
        airCon = try c.decodeIfPresent(Bool.self, forKey: .airCon)
        floor = (try? c.decodeIfPresent(String.self, forKey: .floor))?.flatMap { Floor(rawValue: $0) }
    }

    /// 11947 mm is "11.9", 18000 mm "18": metres, to a tenth.
    public var metres: Double? { length.map { (Double($0) / 100).rounded() / 10 } }

    public enum Drive: String, Codable, Sendable, CaseIterable {
        case diesel, electric, hydrogen, cng, lng, hybrid

        public var name: String {
            switch self {
            case .diesel: String(localized: "DIESEL", comment: "Drive")
            case .electric: String(localized: "ELECTRIC", comment: "Drive")
            case .hydrogen: String(localized: "HYDROGEN", comment: "Drive")
            case .cng: String(localized: "CNG", comment: "Drive: compressed natural gas")
            case .lng: String(localized: "LNG", comment: "Drive: liquefied natural gas")
            case .hybrid: String(localized: "HYBRID", comment: "Drive")
            }
        }
    }

    public enum Floor: String, Codable, Sendable, CaseIterable {
        case low = "LF", lowEntry = "LE", high = "HF"

        public var name: String {
            switch self {
            case .low: String(localized: "Low floor")
            case .lowEntry: String(localized: "Low entry")
            case .high: String(localized: "High floor")
            }
        }
    }
}

/// A paint job other than ZTM's red and yellow. Only what photos confirm: the city's own paint
/// data is years out of date.
public enum Livery: String, Sendable, CaseIterable {
    /// The Urbino 18 hybrids' grey with a red skirt.
    case greyRed
    /// The blue of the suburban (L) lines: whole models wear it, so it's no badge.
    case suburbanBlue
    /// The old yellow and red with a red band over the windows, on the oldest Urbinos (#95).
    /// Fifty-odd still wear it, too many for a badge.
    case oldYellowRed
    /// Autosan's own prototype Sancity 18LF LNG (#7890), in its maker's stickers over the
    /// Warsaw colours.
    case autosanPrototype
    /// The last 105N set in regular service still in the old red and yellow (#1388+1389).
    /// Not the buses' old yellow and red, which has a red band over the windows.
    case lastRedYellow

    public var name: String {
        switch self {
        case .greyRed: String(localized: "GREY & RED")
        case .suburbanBlue: String(localized: "SUBURBAN BLUE")
        case .oldYellowRed: String(localized: "OLD YELLOW & RED")
        case .autosanPrototype: String(localized: "AUTOSAN PROTOTYPE")
        case .lastRedYellow: String(localized: "LAST RED & YELLOW")
        }
    }

    /// One vehicle standing out from its fleet, rather than a whole model's colours.
    public var special: Bool { self == .greyRed || self == .autosanPrototype || self == .lastRedYellow }
}

/// A Solaris Urbino's generation, from the body phototrans.eu gives each batch. III and IV
/// were built side by side for years, so it's never worked out from the build year.
public enum UrbinoGeneration: Int, CaseIterable, Sendable, Comparable {
    case first = 1, second, third, fourth

    public var roman: String { ["I", "II", "III", "IV"][rawValue - 1] }
    /// "URBINO IV": the same in Polish.
    public var name: String { "URBINO \(roman)" }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct Depot: Codable, Hashable, Sendable {
    public let code: String
    public let name: String
    public let kind: VehicleKind

    public init(code: String, name: String, kind: VehicleKind) {
        self.code = code
        self.name = name
        self.kind = kind
    }
}

/// Which of the app's languages it's running in: the string catalog iOS picked, not the
/// region, so a Polish phone set to English gets the English fleet notes.
public enum AppLanguage {
    public static var polish: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("pl") == true }
}

public enum NumberSpan {
    /// "1940—1987", "#14" for a single vehicle, "" for none; coded cars by their codes
    /// ("2112—2113 · S-11").
    public static func display(_ numbers: [Int]) -> String {
        let codes = numbers.sorted().compactMap(FleetNumber.code(of:))
        let plain = numbers.filter { !FleetNumber.isCoded($0) }
        guard let lo = plain.min(), let hi = plain.max() else {
            return codes.count == 1 ? "#\(codes[0])" : codes.joined(separator: ", ")
        }
        let span = lo == hi ? "#\(lo)" : "\(lo)—\(hi)"
        return ([span] + codes).joined(separator: " · ")
    }
}

public enum Tier: String, Sendable, CaseIterable {
    case legendary = "LEGENDARY"
    case gold = "GOLD"
    case rare = "RARE"
    case common = "COMMON"
    case vintage = "VINTAGE"
    case onTest = "ON TEST"
    case works = "WORKS"

    /// Thresholds from the design prototype's `tierOf`.
    public static func of(fleet: Int) -> Tier {
        [.legendary, .gold, .rare].first { fleet <= $0.maxFleet! } ?? .common
    }

    /// The most vehicles a model can have and still be this tier. Nil for COMMON, which has
    /// no ceiling, and for the tiers that don't go by size.
    public var maxFleet: Int? {
        switch self {
        case .legendary: 12
        case .gold: 48
        case .rare: 80
        case .common, .vintage, .onTest, .works: nil
        }
    }

    /// The caps label. `rawValue` is stored (the HUNT filter), so it stays English.
    public var name: String {
        switch self {
        case .legendary: String(localized: "LEGENDARY", comment: "Rarity tier")
        case .gold: String(localized: "GOLD", comment: "Rarity tier")
        case .rare: String(localized: "RARE", comment: "Rarity tier")
        case .common: String(localized: "COMMON", comment: "Rarity tier")
        case .vintage: String(localized: "VINTAGE", comment: "Rarity tier: tourist/museum vehicles")
        case .onTest: String(localized: "ON TEST", comment: "Rarity tier: vehicles on a trial run")
        case .works: String(localized: "WORKS", comment: "Rarity tier: the tram company's own works cars")
        }
    }

    /// Lower sorts rarer.
    public var rank: Int {
        switch self {
        case .legendary: 0
        case .gold: 1
        case .rare: 2
        case .common: 3
        case .vintage: 4
        case .onTest: 5
        case .works: 6
        }
    }
}

public struct FleetData: Codable, Sendable {
    public let source: String
    public var sourcePl: String? = nil
    public let fetched: String?
    public let models: [VehicleModel]
    /// Tramwaje Warszawskie's works cars, kept out of `models` so app builds from before them
    /// don't see them at all. The catalog puts them back in with the rest.
    public var worksModels: [VehicleModel]? = nil
    /// Works cars with a code for a number (`FleetNumber`), apart again for builds that can't
    /// show one. A model here with a `worksModels` id adds to that model.
    public var codedWorksModels: [VehicleModel]? = nil
    /// Event wraps (`Wrap`). Older builds ignore the key.
    public var wraps: [Wrap]? = nil
    /// Models that have all left Warsaw, kept for the people who caught them. Apart so older
    /// builds, which don't know retired vehicles, see them gone.
    public var retiredModels: [VehicleModel]? = nil
    public let depots: [Depot]

    public init(source: String, sourcePl: String? = nil, fetched: String?, models: [VehicleModel],
                worksModels: [VehicleModel]? = nil, codedWorksModels: [VehicleModel]? = nil, wraps: [Wrap]? = nil,
                depots: [Depot]) {
        self.source = source
        self.sourcePl = sourcePl
        self.fetched = fetched
        self.models = models
        self.worksModels = worksModels
        self.codedWorksModels = codedWorksModels
        self.wraps = wraps
        self.depots = depots
    }
}
