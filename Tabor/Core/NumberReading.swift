import CoreGraphics
import Foundation

/// One piece of recognised text from the camera, with the height of its box
/// relative to the frame (larger text is more likely the fleet number).
public struct TextObservation: Sendable {
    public let text: String
    public let confidence: Float
    public let height: Double
    /// Where it is, normalised to the whole photo with a top-left origin: the sticker
    /// cutter keeps the object the number is on. Live frames don't fill it in.
    public let box: CGRect?
    /// Whether it runs up or down the photo: its box is taller than wide, in pixels.
    public let sideways: Bool

    public init(text: String, confidence: Float, height: Double, box: CGRect? = nil, sideways: Bool = false) {
        self.text = text
        self.confidence = confidence
        self.height = height
        self.box = box
        self.sideways = sideways
    }
}

public enum CatchMode: String, CaseIterable, Sendable {
    case auto = "AUTO"
    case bus = "BUS"
    case tram = "TRAM"

    public var kind: VehicleKind? {
        switch self {
        case .auto: nil
        case .bus: .bus
        case .tram: .tram
        }
    }

    /// The camera's mode picker: short words, it shares a row with the screen title.
    public var name: String {
        switch self {
        case .auto: String(localized: "AUTO", comment: "Camera mode: bus or tram, whichever it reads")
        case .bus: String(localized: "mode.bus", defaultValue: "BUS", comment: "Camera mode, keep short")
        case .tram: String(localized: "mode.tram", defaultValue: "TRAM", comment: "Camera mode, keep short")
        }
    }
}

public enum NumberExtractor {
    /// Picks the most plausible fleet number out of one frame's text.
    /// Warsaw numbers run 1–5 digits; only 4-digit strangers are trusted without a
    /// database hit, since short/long digit runs are usually line numbers or plates.
    public static func best(in observations: [TextObservation], mode: CatchMode,
                            catalog: FleetCatalog) -> Int? {
        candidates(in: observations, mode: mode, catalog: catalog).max { $0.score < $1.score }?.number
    }

    /// Every plausible number in the frame with its score; `best` picks the top one.
    public static func candidates(in observations: [TextObservation], mode: CatchMode,
                                  catalog: FleetCatalog) -> [(number: Int, score: Double)] {
        var scored: [(number: Int, score: Double, digits: Int, height: Double, known: Bool, sideways: Bool)] = []
        for obs in observations {
            let tokens = digitTokens(obs.text).map { (value: $0.value, digits: $0.digits, lookalike: false) }
                + lookalikeTokens(obs.text).map { (value: $0.value, digits: $0.digits, lookalike: true) }
                + splitTokens(obs.text).map { (value: $0.value, digits: $0.digits, lookalike: true) }
            for (value, digits, lookalike) in tokens {
                // A letter read as a digit, or a number read in two halves, only counts when it
                // makes a real fleet number.
                if lookalike, !catalog.isKnown(number: value) { continue }
                // The mode is a preference: a number from the other kind still counts,
                // it just ranks below one that fits the mode.
                let knownHere = catalog.isKnown(number: value, kind: mode.kind)
                let knownAnywhere = knownHere || (mode != .auto && catalog.isKnown(number: value))
                guard knownAnywhere || digits == 4 else { continue }
                var score = Double(obs.confidence) + obs.height * 4
                if knownHere { score += 2 } else if knownAnywhere { score += 1.5 }
                if digits < 3 { score -= 1 }
                if lookalike { score -= 0.5 }
                // On a bus and a tram alike (2022): its model is a guess, so a number of about
                // the same size whose model is certain leads.
                if knownHere, catalog.match(number: value, kind: mode.kind).candidates.count > 1 { score -= guessPenalty }
                scored.append((value, score, digits, obs.height, knownAnywhere, obs.sideways && digits >= 3))
            }
        }
        // A sign turned on its side isn't the fleet number: the parade trams' "160 lat" discs read
        // as bus #160 and beat 403 and 838 (2026-12-12). Only next to a real number the right way
        // up, though: in a photo that came in turned, every number is sideways.
        if scored.contains(where: { $0.known && $0.digits >= 3 && !$0.sideways }) { scored.removeAll(where: \.sideways) }
        // A display's line is big, and can be a fleet number too (the 503 is a 13N tram's): next
        // to a known 4-digit number, a 3-digit one is the line.
        let longKnown = scored.contains { $0.digits >= 4 && catalog.isKnown(number: $0.number) }
        // Between real numbers, the one you pointed at is the big one: a tram waiting behind
        // #2028 had its small number read just as surely, and led the catch (#118).
        let tallest = scored.filter { $0.digits >= 4 && $0.known }.map(\.height).max() ?? 0
        return scored.map {
            var score = longKnown && $0.digits == 3 ? $0.score - 1.5 : $0.score
            if tallest > 0, $0.digits >= 4, $0.known { score += sizeLead * $0.height / tallest }
            return ($0.number, score)
        }
    }

    /// What a number on both a bus and a tram loses in AUTO mode, its model being a guess.
    /// `LiveHints.adjust` gives it back when the feed says which one is here.
    public static let guessPenalty = 0.3
    /// What the tallest real number gains; smaller ones gain their share of its height.
    static let sizeLead = 0.5

    /// Whether a whole-photo read should be followed by a closer one (tiles). Yes when it found
    /// nothing, and also when it found only short numbers: a display's big line number ("716"
    /// to Cm. Wolski) is read at once, while the small fleet number on the bumper (7205) needs
    /// the closer look, and only then does `candidates` take the line for what it is.
    public static func wantsCloserLook(_ candidates: [(number: Int, score: Double)]) -> Bool {
        !candidates.contains { $0.number >= 1000 }
    }

    /// The closer look's tiles, in Vision's terms (y runs up from the bottom). The middle row
    /// comes first: on a whole-vehicle shot that's where the number nearly always is (on 67 of
    /// the 72 test photos the tiles find one on), then the bottom row, then the sky.
    public static let tiles: [CGRect] = [0.3, 0.0, 0.6].flatMap { y in
        [0.3, 0.0, 0.6].map { x in CGRect(x: x, y: y, width: 0.4, height: 0.4) }
    }

    /// Whether the closer look can stop after `read` tiles: the middle row is done and a real
    /// 4-digit number has turned up. Stopping after the first tile to show one picked the wrong
    /// vehicle on two test photos (#3018 for #3019), and after the whole row on none, so the
    /// other six tiles are only read when the row comes up empty.
    public static func closerLookDone(_ candidates: [(number: Int, score: Double)], read: Int,
                                      catalog: FleetCatalog) -> Bool {
        read >= 3 && candidates.contains { $0.number >= 1000 && catalog.isKnown(number: $0.number) }
    }

    /// Boxes of the text that reads as `number`, by the same rules `candidates` uses.
    public static func boxes(of number: Int, in observations: [TextObservation]) -> [CGRect] {
        observations.compactMap { obs in
            guard let box = obs.box else { return nil }
            let values = digitTokens(obs.text).map(\.value) + lookalikeTokens(obs.text).map(\.value)
                + splitTokens(obs.text).map(\.value)
            return values.contains(number) ? box : nil
        }
    }

    /// Vision's box (bottom-left origin, relative to the region read) on the whole photo,
    /// top-left origin.
    public static func ocrBox(_ b: CGRect, roi: CGRect?) -> CGRect {
        let r = roi ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let x = r.minX + b.minX * r.width, y = r.minY + b.minY * r.height
        let w = b.width * r.width, h = b.height * r.height
        return CGRect(x: x, y: 1 - y - h, width: w, height: h)
    }

    /// Standalone 2–5 digit runs with their length: "8465", "Nr 1974", but not
    /// "123456", "20:15", "3.14" or plates like "WI 5814N" / "WX 2021" (OCR often drops the
    /// trailing letter), or a plate's digits read apart from its county code ("02115" from
    /// "WGM 02115": no fleet number is painted with a leading zero).
    public static func digitTokens(_ text: String) -> [(value: Int, digits: Int)] {
        var out: [(Int, Int)] = []
        let chars = Array(text)
        let glue: Set<Character> = [":", ".", ",", "/"]
        var i = 0
        while i < chars.count {
            guard chars[i].isASCII, chars[i].isNumber else { i += 1; continue }
            var j = i
            while j < chars.count, chars[j].isASCII, chars[j].isNumber { j += 1 }
            let before: Character = i > 0 ? chars[i - 1] : " "
            let after: Character = j < chars.count ? chars[j] : " "
            let len = j - i
            // Digits glued to letters are plates ("WX 2043F") or codes, not fleet numbers.
            let lettered = before.isLetter || after.isLetter
            // A slash after 4-5 digits isn't a line's brigade ("180/6": lines have 3 at most);
            // it's paint read as text, like the stripe and lamp after #2022.
            // A full stop that ends the text is a speck or a bolt, as after #4234 (2026-12-12).
            let gluedAfter = glue.contains(after) && !(after == "/" && len >= 4)
                && !(after == "." && len == 4 && j == chars.count - 1)
            if (2...5).contains(len), chars[i] != "0", !lettered, !platePrefix(chars, before: i),
               !glue.contains(before), !gluedAfter,
               let n = Int(String(chars[i..<j])) {
                out.append((n, len))
            }
            i = j
        }
        return out
    }

    /// Letters Vision reads in place of the digits they look like.
    static let lookalikes: [Character: Character] = [
        "O": "0", "o": "0", "D": "0", "Q": "0",
        "I": "1", "l": "1", "|": "1",
        "Z": "2", "S": "5", "B": "8",
    ]

    /// 3–5 character runs of digits with one letter that looks like a digit, read as the
    /// digit: "1O23" → 1023, "I974" → 1974. Only one: two or more is a word or a code more
    /// often than a misread. The same boundaries as `digitTokens`, so "WX 2O43" (a plate)
    /// and "SOLARIS" stay out. Runs with no letter are left to `digitTokens`.
    public static func lookalikeTokens(_ text: String) -> [(value: Int, digits: Int)] {
        var out: [(Int, Int)] = []
        let chars = Array(text)
        let glue: Set<Character> = [":", ".", ",", "/"]
        let isDigit = { (c: Character) in c.isASCII && c.isNumber }
        var i = 0
        while i < chars.count {
            guard isDigit(chars[i]) || lookalikes[chars[i]] != nil else { i += 1; continue }
            var j = i
            while j < chars.count, isDigit(chars[j]) || lookalikes[chars[j]] != nil { j += 1 }
            let run = chars[i..<j]
            let letters = run.filter { !isDigit($0) }.count
            let before: Character = i > 0 ? chars[i - 1] : " "
            let after: Character = j < chars.count ? chars[j] : " "
            if (3...5).contains(run.count), letters == 1, (lookalikes[run.first!] ?? run.first!) != "0",
               !before.isLetter, !after.isLetter, !platePrefix(chars, before: i),
               !glue.contains(before), !glue.contains(after),
               let n = Int(String(run.map { lookalikes[$0] ?? $0 })) {
                out.append((n, run.count))
            }
            i = j
        }
        return out
    }

    /// A 4-digit number read in two halves, "31 67" → 3167: on a Swing's nose the number is
    /// painted across a seam, and Vision puts a space where the seam is (#103). Only two
    /// halves of two digits, with the same outer boundaries as `digitTokens`.
    public static func splitTokens(_ text: String) -> [(value: Int, digits: Int)] {
        var out: [(Int, Int)] = []
        let chars = Array(text)
        let glue: Set<Character> = [":", ".", ",", "/"]
        let isDigit = { (i: Int) in i >= 0 && i < chars.count && chars[i].isASCII && chars[i].isNumber }
        var i = 0
        while i + 4 < chars.count {
            let before: Character = i > 0 ? chars[i - 1] : " "
            let after: Character = i + 5 < chars.count ? chars[i + 5] : " "
            if isDigit(i), isDigit(i + 1), chars[i + 2] == " ", isDigit(i + 3), isDigit(i + 4),
               !isDigit(i - 1), !isDigit(i + 5), chars[i] != "0",
               // Not two pairs out of a longer run, like a phone number's "22 55 44 00".
               !(before == " " && isDigit(i - 2)), !(after == " " && isDigit(i + 6)),
               !before.isLetter, !after.isLetter, !platePrefix(chars, before: i),
               !glue.contains(before), !glue.contains(after),
               let n = Int(String([chars[i], chars[i + 1], chars[i + 3], chars[i + 4]])) {
                out.append((n, 4))
            }
            i += 1
        }
        return out
    }

    /// Polish plates start with a 2–3 capital-letter county code ("WX", "WPI", "IX" when
    /// OCR drops the W), then a space or dash. "Nr"/"NR" before a number is a label, not a plate.
    static func platePrefix(_ chars: [Character], before i: Int) -> Bool {
        var j = i - 1
        guard j >= 0, chars[j] == " " || chars[j] == "-" else { return false }
        j -= 1
        var letters = ""
        while j >= 0, chars[j].isLetter { letters.insert(chars[j], at: letters.startIndex); j -= 1 }
        guard (2...3).contains(letters.count), letters.allSatisfy({ $0.isUppercase }), letters != "NR" else { return false }
        // The code must be a word of its own, not the tail of "LINIA 119".
        return j < 0 || !chars[j].isLetter
    }
}
