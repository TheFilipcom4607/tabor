import SwiftData
import SwiftUI

struct VehicleView: View {
    let modelId: String
    let number: Int
    @Query private var sightings: [Sighting]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router
    @Namespace private var shareStylePill
    @State private var shares: [ShareCard.Style: CatchShare] = [:]
    @State private var renderedShareKey: SightingShareKey?
    /// Both a sticker and a photo to share: the switch shows with SHARE, not once both cards are drawn.
    @State private var canPickStyle = false
    @AppStorage("shareStyle") private var shareStyle: ShareCard.Style = .sticker
    @State private var editing: Sighting?
    @State private var deleteFailed = false
    @Environment(SightingUndo.self) private var undo
    /// czynaczas.pl's note on this vehicle, when it has one.
    @State private var remark: VehicleRemark?

    init(modelId: String, number: Int) {
        self.modelId = modelId
        self.number = number
        _sightings = Query(
            filter: #Predicate<Sighting> { $0.modelId == modelId || $0.pairedWith == number },
            sort: \.date,
            order: .reverse
        )
    }

    /// The depot, or the owner when there's none. A works car adds how rare it is: most are
    /// the only one of their kind, which a WORKS tier alone doesn't say.
    private func place(_ model: VehicleModel?, _ batch: Batch?) -> String {
        let base = batch?.placeDisplay.nonEmpty ?? model?.operators.first?.uppercased() ?? ""
        guard let model, model.works else { return base }
        let count = model.fleet == 1 ? String(localized: "ONE OF A KIND") : String(localized: "1 OF \(model.fleet)")
        return base.isEmpty ? count : "\(base) · \(count)"
    }

    /// How many of its model you have, and of how many: today's fleet, as the model page counts
    /// it, or, for a retired vehicle, all the model had.
    private func ownedOf(_ model: VehicleModel) -> (have: Int, of: Int) {
        let modelRows = sightings.filter { $0.modelId == model.id }
        if !model.countsApart(number) {
            let have = Set(modelRows.filter { model.counts($0.number) }.map(\.number)).count
            return (have, model.progressFleet)
        }
        return (Set(modelRows.map(\.number)).count, model.fleet)
    }

    var body: some View {
        let model = Fleet.catalog.model(id: modelId)
        let mine = sightings.filter { $0.number == number && $0.modelId == modelId }
        let first = mine.last
        let batch = model?.batch(containing: number)
        // The one the picture is from, so the card's date, line and wrap go with it.
        let shown = mine.pictured(number: number, modelId: modelId) ?? mine.first
        let shareSticker = mine.sticker(number: number, modelId: modelId)
        let sharePhoto = shown?.photoFile ?? mine.photo(number: number, modelId: modelId)
        let modelProgress = model.map(ownedOf)
        let shareOwned = modelProgress?.have ?? 0
        let sharePartner = shown.flatMap { s in
            s.pairedWith ?? sightings.first {
                isSecondCar($0) && abs($0.date.timeIntervalSince(s.date)) < 1
            }?.number
        }
        let sightingShareKey = SightingShareKey(
            modelId: modelId,
            number: number,
            sightingId: shown?.id,
            sticker: shareSticker,
            photo: sharePhoto,
            wrap: shown?.wrap,
            line: shown?.line,
            street: shown?.street,
            district: shown?.district,
            date: shown?.date,
            owned: shareOwned,
            partner: sharePartner
        )

        // A plain List rather than a ScrollView so sightings can be swiped to edit or delete.
        return List {
            VStack(alignment: .leading, spacing: 0) {
                TopBar {
                    BookBackButton(title: model?.name ?? String(localized: "BACK").sentenceCased)
                } trailing: {
                    if let share = shares[shareStyle] ?? shares.values.first {
                        HStack(spacing: 8) {
                            if canPickStyle { shareStylePicker }
                            ShareLink(item: Image(uiImage: share.image), subject: Text(share.title), message: Text(share.message),
                                      preview: SharePreview(share.title, image: Image(uiImage: share.image))) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                    .frame(width: 36, height: 36)
                                    .controlGlass(Circle(), interactive: true)
                                    .hitArea(top: 4, bottom: 4, sides: 4)
                            }
                            // Plain, or a List row fires every button in it on any tap.
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "SHARE").sentenceCased)
                        }
                    } else {
                        Color.clear.frame(width: 1, height: 36)
                            .accessibilityHidden(true)
                    }
                }

                HStack(alignment: .center, spacing: 12) {
                    Text(FleetNumber.label(number))
                        .font(TaborFont.mono(58, 700))
                        .em(0.01, size: 58)
                        .lineLimit(1)
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model?.name(of: number) ?? String(localized: "Unknown model"))
                            .font(TaborFont.grotesk(14, 600))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Mono(place(model, batch), size: 11, color: Palette.sub)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        VehicleTags(model: model, number: number)
                        // The wraps you caught it in, newest first.
                        let worn = wornWraps(mine)
                        if !worn.isEmpty {
                            FlowRow(spacing: 5) {
                                ForEach(worn) { WrapTag(wrap: $0, size: 9.5) }
                            }
                            .padding(.top, 6)
                        }
                        if let coupled = coupledWith {
                            Button {
                                router.openVehicle(modelId: coupled.modelId, number: coupled.number)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "link")
                                        .font(.system(size: 9, weight: .bold))
                                    Mono("COUPLED WITH #\(String(coupled.number))", size: 10, weight: 700, spacing: 0.1, color: Palette.ink)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(Palette.ink)
                                .padding(.top, 5)
                                .hitArea(top: 8, bottom: 8, sides: 4)
                            }
                            // Plain, or a List row fires every button in it on any tap.
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 16)
                .padding(.horizontal, 22)

                let photo = sharePhoto
                Group {
                    if photo == nil, let model {
                        WantedSlot(number: number, kind: model.kind, caught: !mine.isEmpty)
                    } else {
                        CatchPhoto(file: photo, maxPixel: 1200, placeholder: String(localized: "NO PHOTO YET"))
                    }
                }
                    // The photo's own shape, so a tall shot isn't cut to a strip (#27). Up to
                    // about half the screen for an upright one; panoramas no thinner than 150 pt.
                    .aspectRatio(min(max(photo.flatMap(PhotoStore.aspect) ?? 2.4, 0.85), 2.4), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
                    .padding(.top, 16)
                    .padding(.horizontal, 22)

                if let model {
                    // Wraps that came off before it was caught in them aren't missing forms.
                    let wraps = Wrap.shelf(Fleet.catalog.wraps(kind: model.kind, number: number),
                                           caught: Set(mine.compactMap(\.wrap)))
                    if !wraps.isEmpty {
                        WrapForms(kind: model.kind, wraps: wraps, mine: mine) { s in useInBook(s, of: mine) }
                            .padding(.top, 18)
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 9), GridItem(.flexible())], spacing: 9) {
                    StatTile(label: String(localized: "VEHICLE AGE"), value: age(batch?.year), valueSize: 20,
                             caption: batch?.year.map { String(localized: "built \(String($0))") } ?? String(localized: "year unknown"),
                             stretch: true)
                    StatTile(label: String(localized: "FIRST SEEN"), value: first.map { Self.dayMonth.string(from: $0.date).uppercased() } ?? "—",
                             valueSize: 20, caption: first.map(place) ?? String(localized: "not caught yet"),
                             stretch: true)
                }
                .padding(.top, 16)
                .padding(.horizontal, 22)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Mono("TIMES SEEN", size: 10, spacing: 0.12)
                        Text("\(mine.count)").font(TaborFont.mono(20, 700)).padding(.vertical, 3)
                    }
                    Spacer()
                    if let model, let modelProgress {
                        Text("\(modelProgress.have) of \(modelProgress.of) \(model.name)\nin your book")
                            .font(TaborFont.grotesk(11.5))
                            .foregroundStyle(Palette.sub)
                            .multilineTextAlignment(.trailing)
                            .lineSpacing(2)
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 13)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
                .padding(.top, 9)
                .padding(.horizontal, 22)

                let note = model?.note(of: number)
                if note != nil || remark != nil {
                    VStack(alignment: .leading, spacing: 9) {
                        SectionHeading("Note")
                        NotesCard(note: note, remark: VehicleRemark.shown(remark, beside: note)).id(number)
                    }
                    .padding(.top, 18)
                    .padding(.horizontal, 22)
                }

                let lines = orderedLines(mine)
                if !lines.isEmpty {
                    SectionHeading("Seen on lines")
                        .padding(.top, 18)
                        .padding(.bottom, 9)
                        .padding(.horizontal, 22)
                    FlowRow(spacing: 7) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            Text(line)
                                .font(TaborFont.mono(12, 600))
                                .padding(.vertical, 6)
                                .padding(.horizontal, 10)
                                .foregroundStyle(i == 0 ? Color.white : Palette.routeInk)
                                .background(i == 0 ? Palette.red : Palette.track, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(.horizontal, 22)
                }

                SectionHeading("Your sightings") {
                    if !mine.isEmpty {
                        Mono("SWIPE: EDIT / DELETE", size: 9.5, color: Palette.faint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .padding(.top, 18)
                .padding(.bottom, 10)
                .padding(.horizontal, 22)
            }
            .plainRow()

            // With more than one picture to choose from, each row shows its own, and the one the
            // book uses is tagged; another can be picked by swiping right or holding the row.
            let pictured = mine.filter(\.hasPicture)
            let inBook = mine.pictured(number: number, modelId: modelId)
            ForEach(Array(mine.enumerated()), id: \.element.id) { i, s in
                let choosable = pictured.count > 1 && s.hasPicture
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Self.stamp.string(from: s.date))
                            .font(TaborFont.grotesk(13.5, 600))
                        Mono(logLine(s, isFirst: i == mine.count - 1), size: 11, spacing: 0.05, color: Palette.sub)
                        if let wrap = s.wrap.flatMap(Fleet.catalog.wrap(id:)) {
                            WrapTag(wrap: wrap, size: 9).padding(.top, 5)
                        }
                        if choosable, s.id == inBook?.id {
                            Mono("IN THE BOOK", size: 9.5, weight: 700, spacing: 0.1, color: Palette.yellow)
                                .padding(.top, 5)
                        }
                    }
                    .padding(.bottom, 12)
                    Spacer(minLength: 0)
                    if choosable {
                        SightingPicture(sighting: s)
                            .frame(width: 64, height: 44)
                            .opacity(s.id == inBook?.id ? 1 : 0.55)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 21)
                .overlay(alignment: .topLeading) {
                    VStack(spacing: 3) {
                        Circle().fill(i == 0 ? Palette.yellow : Palette.dim).frame(width: 9, height: 9)
                        Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 1)
                }
                .padding(.horizontal, 22)
                .contentShape(Rectangle())
                .plainRow()
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) { delete(s, wasLast: mine.count == 1) } label: { Label("Delete", systemImage: "trash") }
                    Button { editing = s } label: { Label("Edit", systemImage: "pencil") }
                        .tint(Palette.dim)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if choosable, s.id != inBook?.id {
                        Button { useInBook(s, of: mine) } label: { Label("Show in book", systemImage: "book") }
                            .tint(Palette.yellow)
                    }
                }
                .contextMenu {
                    if choosable, s.id != inBook?.id {
                        Button { useInBook(s, of: mine) } label: { Label("Show this picture in the book", systemImage: "book") }
                    }
                    Button { editing = s } label: { Label("Fix number, model or line", systemImage: "pencil") }
                    if let wrap = s.wrap.flatMap(Fleet.catalog.wrap(id:)) {
                        Button { takeOff(s) } label: { Label("Not in its \(wrap.nameDisplay.lowercased()) wrap", systemImage: "sparkles") }
                    }
                    Button(role: .destructive) { delete(s, wasLast: mine.count == 1) } label: { Label("Delete sighting", systemImage: "trash") }
                }
            }

            HStack(alignment: .top, spacing: 12) {
                Circle().stroke(Color.white.opacity(0.25)).frame(width: 9, height: 9).padding(.top, 4)
                Mono(mine.isEmpty ? "NOT CAUGHT YET — GO FIND IT" : "NOTHING ELSE YET — GO FIND IT AGAIN",
                     size: 11.5, spacing: 0.05, color: Palette.faint)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 30)
            .plainRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollIndicators(.hidden)
        .taborScreen()
        .task(id: number) {
            // A link can swap this page to another vehicle: drop the last one's remark first.
            remark = nil
            guard let model = Fleet.catalog.model(id: modelId) else { return }
            remark = await RemarkService.remark(kind: model.kind, number: number, model: model)
        }
        .deleteFailedAlert($deleteFailed)
        .sheet(item: $editing) { s in
            EditSightingSheet(sighting: s) { moved in
                // The sighting now belongs to another vehicle: follow it there.
                if moved { router.openVehicle(modelId: s.modelId, number: s.number) }
            }
        }
        // Render only the active share style eagerly so SHARE opens instantly, and compute the
        // alternate style lazily only if the user toggles the picker.
        .task(id: ShareTaskKey(sighting: sightingShareKey, style: shareStyle)) {
            guard let shown, !shown.isDeleted, shown.modelContext != nil else {
                shares = [:]
                canPickStyle = false
                renderedShareKey = nil
                return
            }
            if renderedShareKey != sightingShareKey {
                shares = [:]
                renderedShareKey = sightingShareKey
            }
            let hasBoth = shareSticker != nil && sharePhoto != nil
            canPickStyle = hasBoth
            let active: ShareCard.Style = hasBoth ? shareStyle : .sticker
            guard shares[active] == nil else { return }
            await ShareCard.prepare(sticker: shareSticker, photo: sharePhoto, style: active)
            guard !Task.isCancelled, !shown.isDeleted, shown.modelContext != nil else { return }
            if let made = CatchShare.make(number: number, model: model, sighting: shown,
                                          sticker: shareSticker, photo: sharePhoto,
                                          owned: shareOwned, partner: sharePartner, style: active) {
                shares[active] = made
            }
        }
    }

    private struct SightingShareKey: Equatable {
        let modelId: String
        let number: Int
        let sightingId: UUID?
        let sticker: String?
        let photo: String?
        let wrap: String?
        let line: String?
        let street: String?
        let district: String?
        let date: Date?
        let owned: Int
        let partner: Int?
    }

    private struct ShareTaskKey: Equatable {
        let sighting: SightingShareKey
        let style: ShareCard.Style
    }

    /// What the share card shows: the sticker or the whole photo (#63). Icons, not words: the
    /// header is already tight on a narrow phone in Polish.
    private var shareStylePicker: some View {
        HStack(spacing: 0) {
            ForEach(ShareCard.Style.allCases, id: \.self) { style in
                let on = shareStyle == style
                Button {
                    guard !on else { return }
                    Haptics.shared.tick()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        shareStyle = style
                    }
                } label: {
                    Image(systemName: style == .sticker ? "scissors" : "photo")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(on ? Palette.bg : Palette.ink)
                        .frame(width: 32, height: 30)
                        .background {
                            if on {
                                Capsule()
                                    .fill(Palette.ink)
                                    .matchedGeometryEffect(id: "shareStyle", in: shareStylePill)
                            }
                        }
                        .hitArea(top: 4, bottom: 4, sides: 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(style == .sticker ? Text("Share the sticker") : Text("Share the photo"))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(height: 36)
        .controlGlass(Capsule())
    }

    /// The car this one was last caught coupled to: the car it was added with, or the second
    /// car added with it. A trailer's motor car is another model's.
    private var coupledWith: (number: Int, modelId: String)? {
        let catalog = Fleet.catalog
        guard let model = catalog.model(id: modelId) else { return nil }
        return sightings.lazy.compactMap { s in
            if s.modelId == modelId, s.number == number, let p = s.pairedWith {
                return catalog.secondCarModel(p, of: number, model: model).map { (p, $0.id) }
            }
            return isSecondCar(s) ? (s.number, s.modelId) : nil
        }.first
    }

    /// A catch added as this vehicle's second car: paired with its number, in a model that pairs
    /// with it (so not a second car of a bus or tram that only shares the number).
    private func isSecondCar(_ s: Sighting) -> Bool {
        let catalog = Fleet.catalog
        guard s.pairedWith == number, let model = catalog.model(id: modelId) else { return false }
        return catalog.secondCarModel(s.number, of: number, model: model)?.id == s.modelId
    }

    /// The book, the widgets and the share card show this sighting's picture from now on.
    private func useInBook(_ s: Sighting, of mine: [Sighting]) {
        for other in mine { other.cover = other.id == s.id ? true : nil }
        try? context.save()
        Haptics.shared.tick()
    }

    /// The wraps it was caught in, newest first, each once.
    private func wornWraps(_ mine: [Sighting]) -> [Wrap] {
        var seen = Set<String>()
        return mine.compactMap(\.wrap).filter { seen.insert($0).inserted }.compactMap(Fleet.catalog.wrap(id:))
    }

    /// A wrap claimed by mistake comes off; the catch stays.
    private func takeOff(_ s: Sighting) {
        s.wrap = nil
        try? context.save()
        Haptics.shared.tick()
    }

    /// No dialog: it goes at once, and the toast at the bottom can bring it back.
    private func delete(_ s: Sighting, wasLast: Bool) {
        Haptics.shared.nope()
        do {
            try withAnimation { try undo.delete(s, in: context, closingPage: wasLast) }
        } catch {
            return deleteFailed = true
        }
        // Its only sighting: the vehicle has left the book, so its page goes too.
        if wasLast { dismiss() }
    }

    private func age(_ year: Int?) -> String {
        guard let year else { return "—" }
        let y = Calendar.current.component(.year, from: .now) - year
        return y <= 0 ? String(localized: "NEW", comment: "Vehicle age: built this year") : String(localized: "\(y)y", comment: "Vehicle age in years, short")
    }

    private func place(_ s: Sighting) -> String {
        [s.street, s.line.map { String(localized: "line \($0)") }].compactMap { $0 }.joined(separator: ", ").nonEmpty
            ?? String(localized: "location off")
    }

    private func logLine(_ s: Sighting, isFirst: Bool) -> String {
        var parts = [String]()
        if let street = s.street { parts.append(street.uppercased()) }
        if let line = s.line { parts.append(String(localized: "LINE \(line)")) }
        parts.append(isFirst ? String(localized: "CAUGHT") : String(localized: "SEEN AGAIN"))
        return parts.joined(separator: " · ")
    }

    /// Most recent line first, no repeats.
    private func orderedLines(_ list: [Sighting]) -> [String] {
        var seen = Set<String>()
        return list.compactMap(\.record.lineName).filter { seen.insert($0).inserted }
    }

    static let dayMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMM")
        return f
    }()

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMMyyyyHHmm")
        return f
    }()
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// The empty photo slot of a vehicle with no picture: its number ghosted in the corner and,
/// while it's on the live feed, the line it's on and a way to HUNT's map.
private struct WantedSlot: View {
    let number: Int
    let kind: VehicleKind
    let caught: Bool
    @Environment(Router.self) private var router
    @Environment(\.tabActive) private var tabActive

    var body: some View {
        // The feed keeps only rows that reported in the last few minutes. A coupled tram's
        // second car has no row of its own, so it never shows as out. Off CATCH and HUNT the
        // feed stops after a minute, so an older snapshot says nothing about now.
        let live = tabActive ? LiveFleetService.shared.fresh(maxAge: 120)?.vehicle(number: number, kind: kind) : nil
        if let live {
            Button {
                Haptics.shared.detent()
                router.showOnHunt(vehicle: "\(kind.rawValue)#\(number)")
            } label: {
                card(live)
            }
            .buttonStyle(RowPressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        } else {
            card(nil)
                .accessibilityElement(children: .combine)
        }
    }

    private func card(_ live: LiveVehicle?) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Palette.card
            Text(FleetNumber.label(number))
                .font(TaborFont.mono(96, 700))
                .foregroundStyle(Palette.thumb)
                .lineLimit(1)
                .fixedSize()
                .offset(x: 4, y: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(caught ? String(localized: "No photo yet") : String(localized: "Not in your book"))
                    .font(TaborFont.grotesk(13, 600))
                    .foregroundStyle(Palette.sub)
                Spacer(minLength: 0)
                if let live {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 11, weight: .bold))
                        Text("On line \(live.line) now")
                            .font(TaborFont.grotesk(13.5, 650))
                    }
                    .foregroundStyle(Palette.radar)
                    HStack(spacing: 5) {
                        Text("Find it in HUNT")
                            .font(TaborFont.grotesk(13.5, 650))
                        Image(systemName: "arrow.right").font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundStyle(Palette.yellow)
                    .padding(.top, 6)
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .contentShape(Rectangle())
    }
}

/// The vehicle page's note: TABOR's own background, then czynaczas.pl's remark, read as one
/// text. The footer credits each source with a chip that opens it, and IN POLISH flips both.
/// The remark stays word for word czynaczas's, never blended into ours: that's the deal.
/// The reveal's note sheet shows the same card.
struct NotesCard: View {
    let note: VehicleNote?
    let remark: VehicleRemark?
    @State private var inPolish = false

    /// Both are in Polish already on a Polish phone; elsewhere there's something to flip once
    /// either has an English text.
    private var canFlip: Bool { !AppLanguage.polish && (note != nil || remark?.english != nil) }
    private var noteText: String? { note.map { inPolish ? $0.pl : $0.text } }
    private var remarkText: String? {
        remark.map { inPolish || AppLanguage.polish ? $0.text : $0.english ?? $0.text }
    }
    private var noteSource: (name: String, url: URL)? {
        guard let name = note?.source, let url = note?.url.flatMap(URL.init(string:)) else { return nil }
        return (name, url)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let noteText { paragraph(noteText) }
            if let remark, let remarkText {
                if let car = remark.fromCar {
                    Mono(String(localized: "ABOUT ITS SET WITH #\(String(car))"), size: 9.5, weight: 700, spacing: 0.1, color: Palette.faint)
                        .padding(.top, note == nil ? 0 : 14)
                        .padding(.bottom, 7)
                }
                paragraph(remarkText)
                    .padding(.top, note != nil && remark.fromCar == nil ? 10 : 0)
            }
            if noteSource != nil || remark != nil || canFlip {
                // Both chips and IN POLISH don't fit a 402 pt phone: the flip keeps just its icon.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { chips; Spacer(minLength: 12); flip(label: true) }
                    HStack(spacing: 8) { chips; Spacer(minLength: 8); flip(label: false) }
                    VStack(alignment: .leading, spacing: 10) { HStack(spacing: 8) { chips }; flip(label: true) }
                }
                .padding(.top, 12)
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(TaborFont.grotesk(15.5, 500))
            .foregroundStyle(Palette.ink)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .contentTransition(.opacity)
    }

    @ViewBuilder private var chips: some View {
        if let noteSource { SourceChip(name: noteSource.name, url: noteSource.url) }
        if remark != nil { SourceChip(name: "czynaczas.pl", url: URL(string: "https://czynaczas.pl")!) }
    }

    @ViewBuilder private func flip(label: Bool) -> some View {
        if canFlip {
            let text = inPolish ? String(localized: "English") : String(localized: "Polish")
            Button {
                Haptics.shared.tick()
                withAnimation(.easeOut(duration: 0.2)) { inPolish.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "translate").font(.system(size: label ? 11.5 : 13, weight: .semibold))
                    if label {
                        Text(text)
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .foregroundStyle(inPolish && !label ? Palette.ink : Palette.sub)
                .padding(.vertical, 5)
                .padding(.horizontal, 4)
                .hitArea(top: 10, bottom: 10, sides: 8)
            }
            .accessibilityLabel(text)
            // Plain, or a List row fires every button in it on any tap.
            .buttonStyle(.plain)
        }
    }
}

/// Where a note comes from, as a chip that opens it.
private struct SourceChip: View {
    let name: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 5) {
                Mono(name.uppercased(), size: 10, weight: 700, spacing: 0.1, color: Palette.routeInk)
                Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold))
            }
            .foregroundStyle(Palette.routeInk)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(Palette.track, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        // Plain, or a List row fires every button in it on any tap.
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Open \(name)"))
    }
}

/// One sighting's own sticker, or its photo, small: for choosing which the book shows.
private struct SightingPicture: View {
    let sighting: Sighting

    var body: some View {
        if let sticker = sighting.stickerFile, let img = PhotoStore.thumbnail(sticker, maxPixel: ThumbStore.logRow) {
            Image(uiImage: img)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            CatchPhoto(file: sighting.photoFile, maxPixel: ThumbStore.logRow)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

private extension View {
    /// A List row that looks like plain stacked content: no insets, separators or fill.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// Fix a saved sighting's number, model or line, reusing the catch correction sheet.
struct EditSightingSheet: View {
    let sighting: Sighting
    /// Called after saving; true when the sighting moved to another vehicle.
    let onSave: (Bool) -> Void
    @State private var draft: CatchDraft
    @Query private var manual: [ManualAssignment]
    @Query private var sightings: [Sighting]
    @Environment(\.modelContext) private var context

    init(sighting: Sighting, onSave: @escaping (Bool) -> Void) {
        self.sighting = sighting
        self.onSave = onSave
        var draft = CatchDraft(photo: Data(), number: sighting.number, modelId: sighting.modelId,
                               line: sighting.line, date: sighting.date, fromCamera: false)
        // A wrap it could have worn that day can be put on or taken off here.
        let catalog = Fleet.catalog
        if let model = catalog.model(id: sighting.modelId),
           let wrap = sighting.wrap.flatMap(catalog.wrap(id:)) ?? catalog.wraps(kind: model.kind, number: sighting.number, on: sighting.date).first {
            draft.wrapFinding = WrapFinding(wrap: wrap, verdict: .unsure)
            draft.wrap = sighting.wrap == nil ? nil : wrap
        }
        _draft = State(initialValue: draft)
    }

    var body: some View {
        // The sheet only writes the draft back when Done is tapped.
        CorrectionSheet(draft: $draft, title: String(localized: "Edit sighting"))
            .onDisappear(perform: apply)
    }

    private func apply() {
        guard let number = draft.number, let modelId = draft.modelId else { return }
        let line = draft.line?.trimmingCharacters(in: .whitespaces).nonEmpty
        let moved = number != sighting.number || modelId != sighting.modelId
        // Another vehicle doesn't wear this one's wrap.
        let wrap = moved ? nil : draft.wrap?.id
        // A wrong model saved for the number can be all there is to put right.
        guard moved || line != sighting.line || wrap != sighting.wrap || draft.modelPickedByHand else { return }
        if moved { relink(to: number, modelId: modelId) }
        sighting.number = number
        sighting.modelId = modelId
        sighting.line = line
        sighting.wrap = wrap
        if draft.modelPickedByHand { context.assign(number: number, to: modelId, existing: manual) }
        try? context.save()
        onSave(moved)
    }

    /// A coupled link only holds between cars that run together (coupled cars of one model, or
    /// a trailer and a car that pulls it): a second car added with this one follows its
    /// corrected number, and a link that no longer fits goes.
    private func relink(to number: Int, modelId: String) {
        let catalog = Fleet.catalog
        if let p = sighting.pairedWith, !catalog.match(number: p, kind: .tram).candidates.contains(where: {
            catalog.secondCarModel(number, of: p, model: $0)?.id == modelId
        }) {
            sighting.pairedWith = nil
        }
        let model = catalog.model(id: modelId)
        for second in sightings where second.pairedWith == sighting.number && second.id != sighting.id
            && abs(second.date.timeIntervalSince(sighting.date)) < 1 {
            let fits = model.flatMap { catalog.secondCarModel(second.number, of: number, model: $0) }?.id == second.modelId
            second.pairedWith = fits ? number : nil
        }
    }
}

/// A vehicle's forms: its everyday paint, then each wrap caught (its sticker on foil) or still
/// to find (a dashed slot with the dates it's due out).
private struct WrapForms: View {
    let kind: VehicleKind
    let wraps: [Wrap]
    let mine: [Sighting]
    /// Shows that form's catch in the book.
    let pick: (Sighting) -> Void

    /// The catch that shows the vehicle in `wrap` (nil: in its everyday paint), picked as the
    /// book picks one: yours, else the newest with a sticker.
    private func shown(in wrap: String?) -> Sighting? {
        let worn = mine.filter { $0.wrap == wrap }
        return worn.first.flatMap { worn.pictured(number: $0.number, modelId: $0.modelId) ?? $0 }
    }

    private static let span: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        return f
    }()

    var body: some View {
        let caughtIn = Set(mine.compactMap(\.wrap))
        let ownedCount = caughtIn.intersection(wraps.map(\.id)).count + (mine.contains { $0.wrap == nil } ? 1 : 0)
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Editions") {
                Mono("\(ownedCount)/\(wraps.count + 1)", size: 13, weight: 600, spacing: 0, color: Palette.foilInk)
                    .fixedSize()
            }
            .padding(.horizontal, 22)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    form(title: String(localized: "EVERYDAY"), symbol: kind == .bus ? "bus.fill" : "tram.fill",
                         caught: shown(in: nil), wrap: nil)
                    ForEach(wraps.reversed()) { w in
                        form(title: w.nameDisplay, symbol: w.symbol, caught: shown(in: w.id), wrap: w)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 22)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    private func form(title: String, symbol: String, caught: Sighting?, wrap: Wrap?) -> some View {
        Button {
            guard let caught else { return }
            pick(caught)
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    // No number tag: the page is this vehicle's already.
                    if let sticker = caught?.stickerFile, let img = PhotoStore.thumbnail(sticker, maxPixel: ThumbStore.indexRow) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 66)
                            .modifier(FoilIf(on: wrap != nil, image: Image(uiImage: img), width: 3))
                            .shadow(color: .black.opacity(0.55), radius: 66 * 0.06, y: 66 * 0.06)
                    } else if let caught {
                        CatchPhoto(file: caught.photoFile, maxPixel: ThumbStore.indexRow)
                            .frame(height: 66 * 0.78)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .padding(max(3, 66 * 0.05))
                            .background(wrap != nil ? AnyShapeStyle(LinearGradient(colors: Palette.foil, startPoint: .topLeading, endPoint: .bottomTrailing))
                                                    : AnyShapeStyle(Palette.paper),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: .black.opacity(0.5), radius: 8, y: 6)
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(wrap == nil ? Color.white.opacity(0.14) : Palette.foilInk.opacity(0.45),
                                          style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                            .background(Palette.slot.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(Image(systemName: symbol).font(.system(size: 17, weight: .bold))
                                .foregroundStyle(wrap == nil ? Palette.dim : Palette.foilInk.opacity(0.75)))
                    }
                }
                .frame(height: 76)
                VStack(spacing: 3) {
                    Mono(title, size: 11, weight: 600, spacing: 0,
                         color: wrap == nil ? (caught == nil ? Palette.dim : Palette.routeInk)
                                            : (caught == nil ? Palette.routeInk : Palette.foilInk))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if let wrap, caught == nil, let from = Wrap.parse(wrap.from), let to = wrap.until {
                        Mono("\(Self.span.string(from: from)) – \(Self.span.string(from: to))".uppercased(), size: 9, color: Palette.faint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .multilineTextAlignment(.center)
                    } else {
                        Mono(caught == nil ? String(localized: "NOT CAUGHT YET") : String(localized: "CAUGHT"), size: 9,
                             color: caught == nil ? Palette.faint : Palette.sub)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .frame(width: 136)
            .contentShape(Rectangle())
        }
        .buttonStyle(StickerPressStyle())
        .disabled(caught == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caught == nil ? Text("\(title): not caught yet") : Text("\(title): caught. Show it in the book"))
    }
}

/// Wrapping row of chips.
struct FlowRow: Layout {
    var spacing: CGFloat = 7

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var cur: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            let needed = cur.items.isEmpty ? s.width : cur.width + spacing + s.width
            if needed > width, !cur.items.isEmpty {
                rows.append(cur)
                cur = ([i], s.width, s.height)
            } else {
                cur = (cur.items + [i], needed, max(cur.height, s.height))
            }
        }
        if !cur.items.isEmpty { rows.append(cur) }
        return rows
    }
}

/// Under the vehicle's name: a special livery, and whether it has left Warsaw or is about to.
/// Their own view, which also keeps the page's body within what the compiler will check.
private struct VehicleTags: View {
    let model: VehicleModel?
    let number: Int

    var body: some View {
        if let livery = model?.livery(of: number) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "paintbrush.fill")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.top, 2)
                Mono(livery.name, size: 10, weight: 700, spacing: 0.1, color: Palette.yellow)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Palette.yellow)
            .padding(.top, 5)
            .accessibilityLabel(Text("Special livery: \(livery.name.lowercased())"))
        }
        // Lent by another city: ON LOAN FROM GDAŃSK, then BACK TO GDAŃSK.
        if let guest = model?.guest(of: number) {
            HStack(spacing: 5) {
                Image(systemName: "suitcase.fill")
                    .font(.system(size: 9, weight: .bold))
                Mono(guest.tag, size: 10, weight: 700, spacing: 0.1, color: guest.gone == nil ? Palette.yellow : Palette.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(guest.gone == nil ? Palette.yellow : Palette.dim)
            .padding(.top, 5)
        }
        DepartureTag(model: model, number: number)
    }
}

/// RETIRED, LEAVING 30 NOV or LAST RUNS, in the words HUNT's card uses; nothing for one that
/// isn't going anywhere. One short line: the long "LEAVING WARSAW" wording wrapped into a block.
private struct DepartureTag: View {
    let model: VehicleModel?
    let number: Int

    private var text: String? {
        guard let model else { return nil }
        if model.isRetired(number) { return String(localized: "vehicle.retired", defaultValue: "RETIRED", comment: "Vehicle page tag: it has left Warsaw") }
        guard let until = model.leaving(of: number) else { return nil }
        if Leaving.isPast(until) { return String(localized: "LAST RUNS") }
        let day = Leaving.date(until).map { $0.formatted(.dateTime.day().month(.abbreviated).locale(.app)).uppercased(with: .app) } ?? until
        return String(localized: "LEAVING \(day)")
    }

    var body: some View {
        if let text, let model, let info = DepartureInfo.vehicle(model, number: number) {
            let gone = model.isRetired(number)
            let ink = gone ? Palette.dim : Palette.hiVis
            // Tap for what it means and why it's going.
            DepartureInfoButton(info: info) {
                HStack(spacing: 5) {
                    Image(systemName: gone ? "archivebox.fill" : "hourglass")
                        .font(.system(size: 9, weight: .bold))
                    Mono(text, size: 10, weight: 700, spacing: 0.1, color: ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "info.circle")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(ink)
                .padding(.vertical, 3)
                .hitArea(top: 8, bottom: 8, sides: 4)
            }
            .padding(.top, 2)
        }
    }
}
