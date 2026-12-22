import Foundation

/// Search in the catch log and in BOOK: type any of a catch's number, model, street, district,
/// line, date, livery or event wrap, in any order. Every word has to fit the same catch, so
/// "Puławska Swing" is the Swings caught on Puławska.
///
/// Words fit from their start ("puł" finds Puławska), and Polish letters, capitals and
/// punctuation don't matter ("pulawska", "L4" for "L-4").
public struct CatchSearch: Sendable {
    /// One catch as the words it can be found by, and its day.
    private struct Entry: Sendable {
        let words: [String]
        let line: String?
        let number: String
        let day: Int, month: Int, year: Int
    }

    private let entries: [Entry]
    private let today: DateParts, yesterday: DateParts

    /// `records` in any order: `matches` answers with their indices, in the same order.
    public init(_ records: [SightingRecord], catalog: FleetCatalog, calendar: Calendar = .current, now: Date = .now) {
        // A vehicle's own words, once each: most books see the same ones again and again.
        var vehicles: [String: [String]] = [:]
        var wraps: [String: [String]] = [:]
        // The same few streets and districts too.
        var places: [String: [String]] = [:]
        entries = records.map { r in
            let key = "\(r.modelId)#\(r.number)"
            var words = vehicles[key] ?? {
                let made = Self.vehicleWords(number: r.number, model: catalog.model(id: r.modelId))
                vehicles[key] = made
                return made
            }()
            for case let text? in [r.street, r.district] {
                words += places[text] ?? {
                    let made = Self.words(text)
                    places[text] = made
                    return made
                }()
            }
            if let id = r.wrap {
                words += wraps[id] ?? {
                    let made = catalog.wrap(id: id).map { w in
                        [w.name, w.namePl ?? "", Wrap.eventName(w.event)].flatMap(Self.words)
                    } ?? []
                    wraps[id] = made
                    return made
                }()
            }
            let date = DateParts(r.date, calendar)
            return Entry(words: words, line: r.line.map(Self.key), number: Self.key(FleetNumber.label(r.number)),
                         day: date.day, month: date.month, year: date.year)
        }
        today = DateParts(now, calendar)
        yesterday = DateParts(calendar.date(byAdding: .day, value: -1, to: now) ?? now, calendar)
    }

    /// Which catches fit all of `query`; nil when it's empty, so there's nothing to search for.
    public func matches(_ query: String) -> [Int]? {
        let terms = Self.terms(query, today: today, yesterday: yesterday)
        guard !terms.isEmpty else { return nil }
        return entries.indices.filter { i in terms.allSatisfy { Self.fits($0, entries[i]) } }
    }

    // MARK: BOOK

    /// Models whose name, kind or rarity fits all of `query`: caught or not.
    public static func models(_ query: String, catalog: FleetCatalog) -> [VehicleModel] {
        let typed = tokens(query)
        guard !typed.isEmpty else { return [] }
        return catalog.models.filter { m in
            let words = modelWords(m)
            return typed.allSatisfy { t in words.contains { $0.hasPrefix(t) } }
        }
    }

    /// Every vehicle with exactly the number (or works car's code) typed, caught or not.
    public static func vehicles(_ query: String, catalog: FleetCatalog) -> [(number: Int, model: VehicleModel)] {
        let typed = key(query)
        guard !typed.isEmpty, query.split(whereSeparator: \.isWhitespace).count == 1 else { return [] }
        if let n = Int(typed) { return catalog.match(number: n).candidates.map { (n, $0) } }
        return catalog.models.filter(\.works).flatMap { m in
            m.numbers.filter { FleetNumber.isCoded($0) && key(FleetNumber.label($0)) == typed }.map { ($0, m) }
        }
    }

    // MARK: What was typed

    enum Term: Equatable {
        case word(String)
        /// "line 17": the line only, not a number that starts with 17.
        case line(String)
        case number(String)
        /// Any part that's nil fits any day. `words` are what was typed: streets are named after
        /// dates too ("11 Listopada", "3 Maja"), so those fit as well.
        case date(day: Int?, month: Int?, year: Int?, words: [String])
    }

    struct DateParts: Sendable {
        let day: Int, month: Int, year: Int
        init(_ date: Date, _ calendar: Calendar) {
            let c = calendar.dateComponents([.day, .month, .year], from: date)
            (day, month, year) = (c.day ?? 0, c.month ?? 0, c.year ?? 0)
        }
    }

    static func terms(_ query: String, today: DateParts, yesterday: DateParts) -> [Term] {
        let typed = query.split { $0.isWhitespace || $0 == "," }.map(String.init)
        var out: [Term] = []
        var i = 0
        func word(_ at: Int) -> String? { typed.indices.contains(at) ? key(typed[at]) : nil }
        while i < typed.count {
            let raw = typed[i], w = key(raw)
            defer { i += 1 }
            guard !w.isEmpty else { continue }
            if raw.hasPrefix("#") {
                out.append(.number(w))
            } else if ["line", "linia", "linii", "linie"].contains(w), let next = word(i + 1), !next.isEmpty {
                out.append(.line(next))
                i += 1
            } else if ["today", "dzis", "dzisiaj"].contains(w) {
                out.append(.date(day: today.day, month: today.month, year: today.year, words: [w]))
            } else if ["yesterday", "wczoraj"].contains(w) {
                out.append(.date(day: yesterday.day, month: yesterday.month, year: yesterday.year, words: [w]))
            } else if let date = digits(raw) {
                out.append(.date(day: date.day, month: date.month, year: date.year, words: [w]))
            } else if let day = Int(w), (1...31).contains(day), let month = word(i + 1).flatMap(Self.month) {
                // "12 marca", "12 marca 2026"
                let year = word(i + 2).flatMap(Self.year)
                out.append(.date(day: day, month: month, year: year, words: (i...(i + (year == nil ? 1 : 2))).compactMap(word)))
                i += year == nil ? 1 : 2
            } else if let month = month(w) {
                // "March 12", "March 2026", "marzec"
                let next = word(i + 1).flatMap { Int($0) }.flatMap { (1...31).contains($0) ? $0 : nil }
                let year = word(i + (next == nil ? 1 : 2)).flatMap(Self.year)
                let last = i + (next == nil ? 0 : 1) + (year == nil ? 0 : 1)
                out.append(.date(day: next, month: month, year: year, words: (i...last).compactMap(word)))
                i = last
            } else if let year = year(w) {
                // Also a fleet number: #2026 is a bus.
                out.append(.date(day: nil, month: nil, year: year, words: [w]))
            } else {
                out.append(.word(w))
            }
        }
        return out
    }

    private static func fits(_ term: Term, _ e: Entry) -> Bool {
        switch term {
        case .word(let w): return fits(w, e)
        case .line(let l): return e.line == l
        case .number(let n): return e.number.hasPrefix(n)
        case .date(let day, let month, let year, let words):
            if day ?? e.day == e.day, month ?? e.month == e.month, year ?? e.year == e.year { return true }
            return words.allSatisfy { fits($0, e) }
        }
    }

    private static func fits(_ word: String, _ e: Entry) -> Bool {
        e.number.hasPrefix(word) || e.line?.hasPrefix(word) == true || e.words.contains { $0.hasPrefix(word) }
    }

    /// "12.03", "12.03.2026", "12/3", "03.2026", "2026-03-12". Not "12.": still being typed.
    private static func digits(_ raw: String) -> (day: Int?, month: Int, year: Int?)? {
        let parts = raw.split(omittingEmptySubsequences: false) { ".-/".contains($0) }.map(String.init)
        let n = parts.compactMap { Int($0) }
        guard n.count == parts.count, (2...3).contains(n.count) else { return nil }
        func ok(_ d: Int?, _ m: Int, _ y: Int?) -> (day: Int?, month: Int, year: Int?)? {
            (1...12).contains(m) && d.map((1...31).contains) ?? true ? (d, m, y) : nil
        }
        let isYear = { (i: Int) in parts[i].count == 4 }
        if n.count == 3 { return isYear(0) ? ok(n[2], n[1], n[0]) : isYear(2) ? ok(n[0], n[1], n[2]) : nil }
        if isYear(0) { return ok(nil, n[1], n[0]) }
        if isYear(1) { return ok(nil, n[0], n[1]) }
        // With a dash it's a pair of coupled cars or a works car, not a day.
        return raw.contains("-") ? nil : ok(n[0], n[1], nil)
    }

    private static func year(_ w: String) -> Int? {
        w.count == 4 ? Int(w).flatMap { (2000...2099).contains($0) ? $0 : nil } : nil
    }

    private static func month(_ w: String) -> Int? { months[w] }

    /// Whole names only, in both languages whichever the app is in: "mar" is as likely
    /// Marszałkowska. In Polish both "marzec" and "12 marca".
    private static let months: [String: Int] = {
        let names = [
            ["january", "styczen", "stycznia"], ["february", "luty", "lutego"], ["march", "marzec", "marca"],
            ["april", "kwiecien", "kwietnia"], ["may", "maj", "maja"], ["june", "czerwiec", "czerwca"],
            ["july", "lipiec", "lipca"], ["august", "sierpien", "sierpnia"], ["september", "wrzesien", "wrzesnia"],
            ["october", "pazdziernik", "pazdziernika"], ["november", "listopad", "listopada"],
            ["december", "grudzien", "grudnia"],
        ]
        return Dictionary(names.enumerated().flatMap { i, all in all.map { ($0, i + 1) } }, uniquingKeysWith: { a, _ in a })
    }()

    // MARK: Words

    private static func vehicleWords(number: Int, model: VehicleModel?) -> [String] {
        guard let model else { return [] }
        return modelWords(model) + words(model.name(of: number)) + (model.livery(of: number).map { words($0.name) } ?? [])
    }

    private static func modelWords(_ m: VehicleModel) -> [String] {
        words(m.name) + words(m.tier.name) + (m.kind == .bus ? ["bus", "autobus"] : ["tram", "tramwaj"])
    }

    private static func tokens(_ query: String) -> [String] {
        query.split { $0.isWhitespace || $0 == "," }.map { key(String($0)) }.filter { !$0.isEmpty }
    }

    /// Each word whole and, with punctuation in it, its pieces: "Praga-Północ" is found by
    /// "praga-pol", "pragapol" and "polnoc".
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).flatMap { w -> [String] in
            let pieces = w.split { !$0.isLetter && !$0.isNumber }.map { key(String($0)) }
            return pieces.count > 1 ? [key(String(w))] + pieces : pieces
        }
    }

    /// Lower case, no accents, letters and digits only. Folding leaves "ł", which isn't an
    /// accented "l" to Unicode.
    static func key(_ text: String) -> String {
        String(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ł", with: "l").replacingOccurrences(of: "Ł", with: "l")
            .filter { $0.isLetter || $0.isNumber })
    }
}
