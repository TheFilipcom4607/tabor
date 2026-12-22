import SwiftUI
import UIKit
import WidgetKit

// The widgets' faces. Compiled into the app too, so the widget tip can show them with your
// own book in them; each takes its family instead of reading it from the widget environment.

enum WidgetPalette {
    static let bg = Color(red: 0.043, green: 0.047, blue: 0.055)
    static let ink = Color(red: 0.969, green: 0.961, blue: 0.941)
    static let sub = Color(red: 0.541, green: 0.561, blue: 0.596)
    static let dim = Color(red: 0.443, green: 0.463, blue: 0.494)
    static let track = Color(red: 0.137, green: 0.149, blue: 0.169)
    static let yellow = Color(red: 1, green: 0.808, blue: 0)
    static let red = Color(red: 0.894, green: 0, blue: 0.169)
    static let green = Color(red: 0.137, green: 0.898, blue: 0.627)
    static let brass = Color(red: 0.824, green: 0.627, blue: 0.392)
    static let violet = Color(red: 0.718, green: 0.608, blue: 1)
    static let hiVis = Color(red: 1, green: 0.541, blue: 0.239)
    /// Lighter than the app's `Palette.card`: iOS lightens the widget's background behind it.
    static let card = Color(red: 0.106, green: 0.118, blue: 0.137)
    static let thumb = Color(red: 0.106, green: 0.118, blue: 0.137)
    static let routeInk = Color(red: 0.788, green: 0.804, blue: 0.827)
    /// An event wrap's holographic foil, as in the app (`Palette.foil`).
    static let foil: [Color] = [0xFF7AD9, 0xB98CFF, 0x7FD4FF, 0x8CF5CF, 0xFFE58A, 0xFF7AD9].map {
        Color(red: Double($0 >> 16 & 0xFF) / 255, green: Double($0 >> 8 & 0xFF) / 255, blue: Double($0 & 0xFF) / 255)
    }

    /// The number tag's colour for a tier; white for COMMON, like the stickers in the app.
    static func tag(_ name: String?) -> Color {
        switch name {
        case "LEGENDARY": red
        case "GOLD": yellow
        case "RARE": green
        case "VINTAGE": brass
        case "ON TEST": violet
        case "WORKS": hiVis
        default: .white
        }
    }

    /// Tier labels and bars; COMMON goes grey, as in the book.
    static func tier(_ name: String) -> Color { name == "COMMON" ? sub : tag(name) }

    static func tierName(_ raw: String) -> String {
        switch raw {
        case "LEGENDARY": String(localized: "LEGENDARY", comment: "Rarity tier")
        case "GOLD": String(localized: "GOLD", comment: "Rarity tier")
        case "RARE": String(localized: "RARE", comment: "Rarity tier")
        case "COMMON": String(localized: "COMMON", comment: "Rarity tier")
        case "VINTAGE": String(localized: "VINTAGE", comment: "Rarity tier: tourist/museum vehicles")
        case "ON TEST": String(localized: "ON TEST", comment: "Rarity tier: vehicles on a trial run")
        case "WORKS": String(localized: "WORKS", comment: "Rarity tier: the tram company's own works cars")
        default: raw
        }
    }
}

/// "12%", or one decimal while it's small enough that whole percents would read as zero.
func fleetPercent(_ caught: Int, of fleet: Int) -> String {
    guard fleet > 0, caught > 0 else { return 0.0.formatted(.percent.precision(.fractionLength(0))) }
    let v = Double(caught) / Double(fleet)
    return v.formatted(.percent.precision(.fractionLength(v < 0.1 ? 1 : 0)))
}

// MARK: - Pictures

/// A card's sticker, or its photo in a rounded frame, with the number tag in the corner.
struct CardPicture: View {
    let card: WidgetSnapshot.Card
    /// The number tag's size; 0 leaves it off.
    var tag: CGFloat = 10
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        if let url = WidgetSnapshot.imageURL(card.image), let image = UIImage(contentsOfFile: url.path) {
            let pic = Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated)
            // Caught in an event wrap: a foil rim, in full colour only.
            let foil = card.wrap != nil && mode == .fullColor
            if card.cutout {
                pic.scaledToFit()
                    .background {
                        if foil {
                            AngularGradient(colors: WidgetPalette.foil, center: .center, angle: .degrees(30))
                                .mask { Image(uiImage: image).resizable().scaledToFit().padding(-2.5) }
                        }
                    }
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
                    .overlay(alignment: .bottomLeading) { if tag > 0 { WidgetNumberTag(number: card.number, tier: card.tier, size: tag) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear
                    .overlay { pic.scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(foil ? 2.5 : 0)
                    .background {
                        if foil {
                            AngularGradient(colors: WidgetPalette.foil, center: .center, angle: .degrees(30))
                                .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
                        }
                    }
                    .overlay(alignment: .bottomLeading) { if tag > 0 { WidgetNumberTag(number: card.number, tier: card.tier, size: tag).padding(4) } }
            }
        } else {
            WidgetEmptySlot()
        }
    }
}

struct WidgetNumberTag: View {
    let number: Int
    let tier: String?
    var size: CGFloat = 11
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let text = Text(FleetNumber.label(number)).font(TaborFont.mono(size, 700).fixed)
            .padding(.horizontal, size * 0.45)
            .padding(.vertical, size * 0.18)
        // Clear and tinted Home Screens paint everything one colour, so dark text on a filled
        // tag would vanish into it: an outlined tag there instead.
        if mode == .accented {
            text.overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1))
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
        } else {
            HStack(spacing: 0) {
                text.foregroundStyle(WidgetPalette.bg)
                if let tier, tier != "COMMON" {
                    Circle().fill(WidgetPalette.tag(tier))
                        .frame(width: size * 0.55, height: size * 0.55)
                        .padding(.trailing, size * 0.45)
                }
            }
            .background(.white, in: RoundedRectangle(cornerRadius: size * 0.4))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .rotationEffect(.degrees(-3))
        }
    }
}

/// A dashed slot, like an empty page in the book.
struct WidgetEmptySlot: View {
    var text: String?

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .foregroundStyle(WidgetPalette.sub.opacity(0.5))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "bus.fill")
                    if let text {
                        Text(text).font(TaborFont.mono(9.5, 600).fixed).multilineTextAlignment(.center).padding(.horizontal, 8)
                    }
                }
                .foregroundStyle(WidgetPalette.sub)
            }
    }
}

// MARK: - Your book (streak and progress)

struct ProgressEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let image: UIImage?

    var streak: Int { snapshot.streak(at: date) }
    var atRisk: Bool { snapshot.streakAtRisk(at: date) }
}

struct ProgressWidgetView: View {
    let entry: ProgressEntry
    let family: WidgetFamily

    private var s: WidgetSnapshot { entry.snapshot }
    private var progress: String { "\(s.caught.formatted()) / \(s.fleet.formatted())" }
    private var share: Double { s.fleet > 0 ? Double(s.caught) / Double(s.fleet) : 0 }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("\(entry.streak)-day streak · \(progress)", systemImage: "flame.fill")
        case .accessoryCircular:
            Gauge(value: Double(s.caught), in: 0...Double(max(s.fleet, 1))) {
                Image(systemName: "flame.fill")
            } currentValueLabel: {
                Text("\(entry.streak)").font(.system(.title3, design: .monospaced, weight: .bold))
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(String(localized: "\(entry.streak) DAYS"), systemImage: "flame.fill")
                    .font(.system(.headline, design: .monospaced, weight: .bold))
                    .widgetAccentable()
                Text("\(progress) caught").font(.system(.caption, design: .monospaced))
                if let number = s.latestNumber {
                    Text("Last: \(FleetNumber.label(number)) \(s.latestModel ?? "")").font(.caption2).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            medium
        default:
            if entry.atRisk { atRisk } else { small }
        }
    }

    /// The share of the fleet up top, the counts underneath.
    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetKey(text: String(localized: "YOUR BOOK"))
            Text(sharePercent(share)).font(TaborFont.grotesk(42, 700).fixed).tracking(-1.5)
                .foregroundStyle(WidgetPalette.yellow).minimumScaleFactor(0.6).lineLimit(1)
                .padding(.top, 4)
            WidgetMeter(share: share).padding(.top, 6)
            Spacer(minLength: 6)
            row(String(localized: "CAUGHT"), caughtText)
            row(String(localized: "MODELS"), modelsText)
            row(String(localized: "STREAK"), streakText, last: true)
        }
    }

    /// Yesterday kept the streak alive; today hasn't yet. The clock runs to midnight.
    private var atRisk: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: entry.date)
        let midnight = cal.date(byAdding: .day, value: 1, to: today) ?? entry.date
        return VStack(alignment: .leading, spacing: 0) {
            WidgetKey(text: String(localized: "STREAK AT RISK"), color: WidgetPalette.red)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "flame.fill").font(.system(size: 18)).foregroundStyle(WidgetPalette.yellow)
                Text("\(entry.streak)").font(TaborFont.grotesk(38, 700).fixed).tracking(-1.5).foregroundStyle(WidgetPalette.ink)
                WidgetKey(text: String(localized: "DAYS"), color: WidgetPalette.ink)
            }
            .padding(.top, 4)
            Spacer(minLength: 2)
            WeekStrip(today: today, streak: entry.streak)
            Spacer(minLength: 2)
            HStack(alignment: .firstTextBaseline) {
                Text(timerInterval: entry.date...midnight, countsDown: true)
                    .font(TaborFont.mono(17, 700).fixed)
                    .foregroundStyle(WidgetPalette.ink)
                Spacer(minLength: 2)
                WidgetKey(text: String(localized: "LEFT"))
            }
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                WidgetKey(text: String(localized: "LAST STICKER"))
                sticker.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let last = s.lastCatch {
                    WidgetKey(text: [last.formatted(.dateTime.day().month(.abbreviated)).uppercased(), latestLine]
                        .compactMap { $0 }.joined(separator: " · "))
                }
            }
            .frame(width: 136)
            VStack(spacing: 0) {
                row(String(localized: "CAUGHT"), caughtText, size: 15)
                row(String(localized: "FLEET"), Text(sharePercent(share)).foregroundStyle(WidgetPalette.yellow), size: 15)
                row(String(localized: "MODELS"), modelsText, size: 15)
                row(String(localized: "STREAK"), streakText, size: 15, last: true)
            }
        }
    }

    private var caughtText: Text {
        Text(s.caught.formatted()).foregroundStyle(WidgetPalette.ink) + Text("/\(s.fleet.formatted())").foregroundStyle(WidgetPalette.sub)
    }

    private var modelsText: Text {
        Text("\(s.models ?? 0)").foregroundStyle(WidgetPalette.ink) + Text("/\(s.modelsTotal ?? 0)").foregroundStyle(WidgetPalette.sub)
    }

    private var streakText: Text {
        if entry.atRisk {
            return Text("\(entry.streak) · ").foregroundStyle(WidgetPalette.ink) + Text("TODAY!").foregroundStyle(WidgetPalette.red)
        }
        let best = s.bestStreak ?? 0
        return Text("\(entry.streak)").foregroundStyle(entry.streak > 0 ? WidgetPalette.yellow : WidgetPalette.sub)
            + Text(best > entry.streak ? " · BEST \(best)" : "").foregroundStyle(WidgetPalette.sub)
    }

    /// The latest catch's line, when the newest card is that catch.
    private var latestLine: String? {
        guard let card = s.recent?.first, card.number == s.latestNumber, let line = card.line else { return nil }
        return String(localized: "LINE \(line)")
    }

    private func row(_ label: String, _ value: Text, size: CGFloat = 12.5, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                WidgetKey(text: label)
                Spacer(minLength: 4)
                value.font(TaborFont.mono(size, 700).fixed).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.vertical, size > 13 ? 7 : 3)
            if !last { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
        }
    }

    /// The die-cut sticker, the photo in a rounded frame, or an empty dashed slot.
    @ViewBuilder private var sticker: some View {
        if let image = entry.image {
            let pic = Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated)
            if s.imageIsCutout {
                pic.scaledToFit()
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
                    .overlay(alignment: .bottomLeading) { numberTag }
            } else {
                Color.clear
                    .overlay { pic.scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .bottomLeading) { numberTag.padding(4) }
            }
        } else {
            WidgetEmptySlot()
        }
    }

    @ViewBuilder private var numberTag: some View {
        if let number = s.latestNumber {
            WidgetNumberTag(number: number, tier: s.latestTier, size: 10)
        }
    }
}

/// A thin progress track, with a sliver for anything caught at all.
struct WidgetMeter: View {
    let share: Double
    var color: Color = WidgetPalette.yellow

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // See-through, so it still shows on a box as well as on the background.
                Capsule().fill(.white.opacity(0.1))
                Capsule().fill(color).frame(width: share > 0 ? max(4, geo.size.width * min(share, 1)) : 0)
            }
        }
        .frame(height: 4)
    }
}

/// The last seven days: the streak's in yellow, today a dashed red box waiting for a catch.
private struct WeekStrip: View {
    let today: Date
    let streak: Int

    var body: some View {
        var cal = Calendar.current
        cal.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        return HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { i in
                let back = 6 - i
                let day = cal.date(byAdding: .day, value: -back, to: today) ?? today
                VStack(spacing: 3) {
                    Group {
                        if back == 0 {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(WidgetPalette.red, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                        } else {
                            RoundedRectangle(cornerRadius: 4).fill(back <= streak ? WidgetPalette.yellow : WidgetPalette.track)
                        }
                    }
                    .frame(height: 14)
                    Text(symbols[cal.component(.weekday, from: day) - 1].uppercased())
                        .font(TaborFont.mono(9, 500).fixed)
                        .foregroundStyle(WidgetPalette.sub)
                }
            }
        }
    }
}

// MARK: - Latest catches

struct RecentWidgetView: View {
    let snapshot: WidgetSnapshot
    let family: WidgetFamily

    private var cards: [WidgetSnapshot.Card] { snapshot.recent ?? [] }
    private var large: Bool { family == .systemLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 6 : 8) {
            HStack(alignment: .firstTextBaseline) {
                WidgetKey(text: String(localized: "LATEST CATCHES"))
                Spacer()
                Text("\(snapshot.caught.formatted()) / \(snapshot.fleet.formatted())")
                    .font(TaborFont.mono(11, 700).fixed).foregroundStyle(WidgetPalette.ink)
            }
            if cards.isEmpty {
                WidgetEmptySlot(text: String(localized: "Your catches land here"))
            } else if large {
                // Rows share the height, so a short log doesn't leave a hole at the bottom.
                VStack(spacing: 0) {
                    ForEach(Array(cards.prefix(5).enumerated()), id: \.offset) { i, card in
                        Link(destination: card.url) { logRow(card).frame(maxHeight: .infinity) }
                        if i < min(cards.count, 5) - 1 { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
                    }
                }
                .frame(maxHeight: cards.count >= 4 ? .infinity : nil)
                if cards.count < 4 { Spacer(minLength: 0) }
            } else {
                HStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { i in
                        if i < cards.count {
                            Link(destination: cards[i].url) { column(cards[i]) }
                        } else {
                            Color.clear
                        }
                    }
                }
            }
        }
    }

    private func column(_ card: WidgetSnapshot.Card) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            CardPicture(card: card, tag: 10)
            Text(card.model).font(TaborFont.grotesk(12, 700).fixed).foregroundStyle(WidgetPalette.ink).lineLimit(1).minimumScaleFactor(0.8)
            WidgetKey(text: when(card), size: 9.5)
        }
    }

    private func logRow(_ card: WidgetSnapshot.Card) -> some View {
        HStack(spacing: 12) {
            CardPicture(card: card, tag: 0).frame(width: 72, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    WidgetNumberTag(number: card.number, tier: card.tier, size: 10)
                    Text(card.model).font(TaborFont.grotesk(14, 700).fixed).foregroundStyle(WidgetPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                WidgetKey(text: [card.place?.uppercased(), card.line.map { String(localized: "LINE \($0)") }]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            Spacer(minLength: 4)
            if let seen = card.lastSeen {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(seen.formatted(.dateTime.hour().minute())).font(TaborFont.mono(13, 700).fixed)
                        .foregroundStyle(WidgetPalette.ink)
                    WidgetKey(text: seen.formatted(.dateTime.day().month(.abbreviated)).uppercased())
                }
            }
        }
        .padding(.vertical, 5)
    }

    private func when(_ card: WidgetSnapshot.Card) -> String {
        guard let seen = card.lastSeen else { return "" }
        return "\(seen.formatted(.dateTime.day().month(.abbreviated)).uppercased()) · \(seen.formatted(.dateTime.hour().minute()))"
    }
}

// MARK: - Rarity sets

struct RarityWidgetView: View {
    let snapshot: WidgetSnapshot
    let family: WidgetFamily

    private var tiers: [WidgetSnapshot.TierCount] { snapshot.tiers ?? [] }

    var body: some View {
        if family == .systemMedium {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    WidgetKey(text: String(localized: "RARITY SETS"))
                    Spacer()
                    Text(fleetPercent(snapshot.caught, of: snapshot.fleet))
                        .font(TaborFont.mono(11, 700).fixed).foregroundStyle(WidgetPalette.yellow)
                }
                HStack(spacing: 1) {
                    ForEach(tiers, id: \.tier) { column($0) }
                }
                .background(Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    WidgetKey(text: String(localized: "SETS"))
                    Spacer()
                    Text(fleetPercent(snapshot.caught, of: snapshot.fleet))
                        .font(TaborFont.mono(11, 700).fixed).foregroundStyle(WidgetPalette.yellow)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tiers, id: \.tier) { t in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(WidgetPalette.tierName(t.tier)).font(TaborFont.mono(10.5, 700).fixed)
                                    .foregroundStyle(WidgetPalette.tier(t.tier))
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength: 4)
                                Text("\(t.caught.formatted())/\(t.fleet.formatted())").font(TaborFont.mono(10.5, 600).fixed)
                                    .foregroundStyle(t.caught > 0 ? WidgetPalette.ink : WidgetPalette.dim)
                                    .lineLimit(1)
                            }
                            WidgetMeter(share: t.fleet > 0 ? Double(t.caught) / Double(t.fleet) : 0, color: WidgetPalette.tier(t.tier))
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One tier as a scoreboard: caught, out of what, and progress through the set.
    private func column(_ t: WidgetSnapshot.TierCount) -> some View {
        let share = t.fleet > 0 ? Double(t.caught) / Double(t.fleet) : 0
        return VStack(alignment: .leading, spacing: 3) {
            Text(WidgetPalette.tierName(t.tier)).font(TaborFont.mono(10, 700).fixed).foregroundStyle(WidgetPalette.tier(t.tier))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(t.caught.formatted()).font(TaborFont.grotesk(21, 700).fixed).foregroundStyle(t.caught > 0 ? WidgetPalette.ink : WidgetPalette.dim)
                .lineLimit(1).minimumScaleFactor(0.6)
            WidgetKey(text: String(localized: "OF \(t.fleet.formatted())"), size: 9.5)
            Spacer(minLength: 2)
            WidgetMeter(share: share, color: WidgetPalette.tier(t.tier))
            WidgetKey(text: sharePercent(share), size: 9.5)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WidgetPalette.card)
    }
}

// MARK: - Sticker shuffle

struct ShuffleEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let card: WidgetSnapshot.Card?
}

struct ShuffleWidgetView: View {
    let entry: ShuffleEntry
    let family: WidgetFamily

    var body: some View {
        if let card = entry.card {
            if family == .systemMedium {
                HStack(spacing: 14) {
                    CardPicture(card: card, tag: 11).frame(width: 146)
                    VStack(alignment: .leading, spacing: 0) {
                        tierLabel(card)
                        Text(card.model).font(TaborFont.grotesk(16, 700).fixed).foregroundStyle(WidgetPalette.ink)
                            .lineLimit(2).minimumScaleFactor(0.85).padding(.top, 3)
                        Spacer(minLength: 2)
                        row(String(localized: "FIRST"), card.firstSeen.formatted(.dateTime.day().month(.abbreviated)).uppercased())
                        row(String(localized: "SEEN"), "\(card.times)×", last: card.line == nil)
                        if let line = card.line { row(String(localized: "LINE"), line, last: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    tierLabel(card)
                    CardPicture(card: card, tag: 10)
                    Text(card.model).font(TaborFont.grotesk(13.5, 700).fixed).foregroundStyle(WidgetPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    WidgetKey(text: [card.times == 1 ? String(localized: "SEEN ONCE") : String(localized: "SEEN \(card.times)×"),
                                     card.line.map { String(localized: "LINE \($0)") }].compactMap { $0 }.joined(separator: " · "))
                }
            }
        } else {
            WidgetEmptySlot(text: String(localized: "Your stickers get shuffled here"))
        }
    }

    /// "GOLD · 1/34": its rarity and how many of its model you have.
    private func tierLabel(_ card: WidgetSnapshot.Card) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(WidgetPalette.tierName(card.tier)).font(TaborFont.mono(10.5, 700).fixed).foregroundStyle(WidgetPalette.tier(card.tier))
            Spacer(minLength: 4)
            if let owned = card.owned, let fleet = card.fleet { WidgetKey(text: "\(owned)/\(fleet)") }
        }
    }

    private func row(_ label: String, _ value: String, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                WidgetKey(text: label)
                Spacer(minLength: 4)
                Text(value).font(TaborFont.mono(12, 700).fixed).foregroundStyle(WidgetPalette.ink).lineLimit(1)
            }
            .padding(.vertical, 3)
            if !last { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension WidgetSnapshot {
    /// The shuffle's card for an hour: it walks the pile one card an hour, so the same card
    /// comes back only once the whole pile has had its turn.
    func shuffleCard(at date: Date) -> Card? {
        guard let pile, !pile.isEmpty else { return nil }
        let hour = Int(date.timeIntervalSince1970 / 3600)
        return pile[hour % pile.count]
    }
}
