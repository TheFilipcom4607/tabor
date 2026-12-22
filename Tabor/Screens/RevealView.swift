import ImageIO
import SwiftData
import SwiftUI

/// The reveal: your photo "develops", the vehicle gets cut out of it, and the die-cut
/// sticker slams down in sync with a haptic build-up that scales with rarity.
struct RevealView: View {
    @State var draft: CatchDraft
    /// Reads the catch again from a crop of its photo (#94).
    var reread: (CatchDraft, Data) async -> CatchDraft
    /// One card of a burst (rapid fire, the Lock Screen camera): one tap sticks it in and deals
    /// the next, SKIP leaves it out, instead of a hold and a trip to the book.
    var step: BurstStep? = nil
    @Query private var manual: [ManualAssignment]
    @AppStorage("saveToGallery") private var saveToGallery = true
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.lowPower) private var lowPower
    @Environment(Router.self) private var router
    /// Measured here: a full-screen cover is laid out on its own.
    @State private var wide = false
    @State private var tall = false

    /// Photo shown, waiting for the cut-out / build-up.
    @State private var developing = true
    @State private var pulse = false
    /// The sticker has landed.
    @State private var landed = false
    @State private var charge = 0.0
    @State private var sparkle = false
    @State private var stickerImage: UIImage?
    @State private var stickerPNG: Data?
    /// The sticker's cut, kept so WRONG CUTOUT? can try the next object in the photo.
    @State private var cut: StickerCut?
    @State private var recutting = false
    @State private var recuts = 0
    @State private var editing = false
    @State private var holding = false
    @State private var sticking = false
    /// Stuck in, though still on its way down: a second tap in that moment (easy on a burst's
    /// one-tap button) used to save the catch twice and deal the next card away unseen.
    @State private var stuck = false
    @State private var tilt: CGSize = .zero
    @State private var nudge = false
    @State private var revealRun = 0
    @State private var pickingPartner = false
    /// Every number read in the photo, once the read is done; feeds the partner suggestions.
    @State private var photoNumbers: [Int] = []
    /// The whole read, for other vehicles in the photo.
    @State private var photoReport: TextReader.Report?
    /// Other vehicles' stickers and 90 px chip thumbnails, cut as soon as they're offered.
    /// A number that turns out to be painted on the caught vehicle is in `misreads` instead.
    @State private var alsoStickers: [Int: (png: Data, thumb: UIImage)] = [:]
    @State private var misreads: Set<Int> = []
    @State private var missingInsets = EdgeInsets()
    @State private var cropping = false
    /// A crop is being read; the next number/model change is the crop's, not an edit.
    @State private var rereading = false
    @State private var skipEdit = false
    /// Where the catch was made, once that's worked out (`placeKnown`; nil for nowhere).
    @State private var placed: Geotag?
    @State private var placeKnown = false
    /// The wrap's own sparkle: on when the reveal lands in a wrap, or the chip adds one.
    @State private var foilBurst = 0
    /// czynaczas.pl's remark on the caught vehicle, once it's in. With our own note it makes the
    /// banner that says this one has a story: nobody knew to open the vehicle page for it.
    @State private var remark: VehicleRemark?
    @State private var readingNote = false
    /// Which of a burst card's shots is showing, once you've switched (`step.shown` until then).
    @State private var shotPicked: Int?
    @State private var switchingShot = false
    /// The number and model came from moving CROP's frame on this shot, which can find another
    /// vehicle: they belong to this photo, not to the card's other shots.
    @State private var reframed = false

    private let catalog = Fleet.catalog
    // Rapid fire is about pace: a shorter hold than a single catch's.
    private var holdDuration: Double { step != nil ? 0.35 : 0.55 }

    private static let shotDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMMy")
        return f
    }()

    private var model: VehicleModel? { draft.modelId.flatMap(catalog.model(id:)) }

    /// The models to ask between while none is picked (#66). Only those still carrying the
    /// number: a corrected number leaves the old choice behind.
    private var choices: [VehicleModel] {
        guard model == nil, let n = draft.number else { return [] }
        let left = draft.choices.filter { $0.numbers.contains(n) }
        return left.count > 1 ? left : []
    }

    var body: some View {
        let stats = draft.book.stats
        let model = model
        let number = draft.number
        let existing = (model != nil && number != nil) ? stats.vehicle(number: number!, modelId: model!.id) : nil
        let isNewVehicle = existing == nil
        // Counted as the model page does: today's fleet, so retired catches go apart. A
        // vehicle on its last runs, already off the city's list, is counted among those.
        let countsHere = number.map { n in model?.counts(n) ?? true } ?? true
        let counted = model.map { m in stats.owned(modelId: m.id).filter { m.counts($0.number) == countsHere }.count } ?? 0
        let modelAll = model.map { stats.ownedCount(modelId: $0.id) } ?? 0
        // A coupled tram's other car goes in the book too, so the counts include it.
        let partner = secondCar(model: model, number: number)
        let partnerIsNew = partner.map { stats.vehicle(number: $0.number, modelId: $0.model.id) == nil } ?? false
        // A trailer and its motor car are different models: only a same-model car adds to this one's count.
        let added = (isNewVehicle ? 1 : 0) + (partnerIsNew && partner?.model.id == model?.id ? 1 : 0)
        let isNewModel = modelAll == 0
        let modelOwned = counted
        let tier = model?.tier ?? .common
        let ready = model != nil && number != nil
        let choices = choices
        let wrap = ready ? draft.wrap : nil
        let accent = wrap != nil ? Palette.foilInk : tier == .common ? Palette.yellow : tier.color
        // Already in the book, but never in this wrap: a new form of it.
        let newForm = wrap.map { w in existing.map { !$0.wraps.contains(w.id) } ?? false } ?? false

        // The pieces, down the screen on a phone and beside the stage on a wide one.
        let header = VStack(alignment: .leading, spacing: 7) {
            Mono(newForm && landed ? String(localized: "NEW EDITION · SIGHTING #\((existing?.timesSeen ?? 0) + 1)")
                 : kicker(isNewVehicle: isNewVehicle, isNewModel: isNewModel, modelOwned: modelOwned, added: added, existing: existing),
                 size: 12, weight: 600, spacing: 0.08, color: accent)
            Text(model.map { m in number.map(m.name(of:)) ?? m.name } ?? (number == nil ? String(localized: "What did you catch?")
                : choices.isEmpty ? String(localized: "Which model is it?") : String(localized: "Which one is it?")))
                .font(TaborFont.grotesk(27, 700))
                .em(-0.03, size: 27)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let model, let number {
                let batch = model.batch(containing: number)
                let place = [batch?.placeDisplay.nonEmpty, batch?.year.map(String.init)].compactMap { $0 }
                HStack(spacing: 8) {
                    if let line = draft.line?.nonEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: model.kind == .bus ? "bus.fill" : "tram.fill")
                                .font(.system(size: 11))
                            Text(line.uppercased())
                        }
                        .foregroundStyle(Palette.ink)
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("LINE \(line.uppercased())"))
                    }
                    Text(place.joined(separator: " · "))
                        .foregroundStyle(Palette.routeInk)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Mono(model.tier.name, size: 11, weight: 700, spacing: 0.06, color: model.tier.bar)
                        .fixedSize()
                }
                .font(TaborFont.mono(12, 500))
            } else if number != nil {
                Mono(choices.isEmpty ? "NOT IN THE DATABASE" : "PICK ONE BELOW", size: 11, color: Palette.sub)
            }
            // A wrap taken from the chip shows as the chip itself.
            if let wrap, landed, draft.wrapFinding?.verdict != .unsure {
                WrapTag(wrap: wrap, size: 11, animated: true)
                    .padding(.top, 3)
                    .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
            }
        }
        .padding(.top, 20)
        .padding(.horizontal, 26)
        let details = Group {
            if ready, let model, let number {
                HStack(spacing: 12) {
                    let total = countsHere ? model.progressFleet : model.retired.count
                    let have = modelOwned + added
                    ProgressBar(fraction: Double(have) / Double(max(total, 1)), color: tier.bar, height: 5)
                    if countsHere {
                        OwnedCount(owned: have, fleet: total, size: 15)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    } else {
                        (Text("\(have) ") + Text("of \(total) retired"))
                            .layoutPriority(1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if Calendar.current.isDateInToday(draft.date) {
                        let streak = draft.book.streak
                        Label {
                            Text(verbatim: "\(streak) \(PluralCaption.days(streak))")
                        } icon: {
                            Image(systemName: "flame.fill")
                        }
                        .layoutPriority(1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel(Text("STREAK") + Text(": \(streak)"))
                    } else {
                        Label(Self.shotDate.string(from: draft.date), systemImage: "calendar")
                            .layoutPriority(1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Palette.routeInk)
                .padding(.top, 14)
                .padding(.horizontal, 26)
                .opacity(landed ? 1 : 0)
                .offset(y: landed ? 0 : 14)
                .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.1), value: landed)

                let also = draft.alsoInShot.filter { !misreads.contains($0.number) }
                // Only for a wrap the photo couldn't settle: one tap says it's wearing it.
                let offer = draft.wrapFinding.flatMap { $0.verdict == .unsure ? $0.wrap : nil }
                if model.takesSecondCar(number) || !also.isEmpty || offer != nil {
                    let chips = HStack(spacing: 8) {
                        if let offer { wrapChip(offer) }
                        if model.takesSecondCar(number) { partnerChip(partner: partner?.number, isNew: partnerIsNew) }
                        ForEach(also) { v in
                            alsoChip(v, isNew: stats.vehicle(number: v.number, modelId: v.model.id) == nil)
                        }
                    }
                    .padding(.horizontal, 26)
                    // Two other vehicles and a second car don't fit across: then they scroll.
                    ViewThatFits(in: .horizontal) {
                        chips.frame(maxWidth: .infinity, alignment: .leading)
                        ScrollView(.horizontal, showsIndicators: false) { chips.padding(.vertical, 4) }
                            .padding(.vertical, -4)
                    }
                    // A scroll view takes any height it's offered; just the chips'.
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .opacity(landed ? 1 : 0)
                    .offset(y: landed ? 0 : 16)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.14), value: landed)
                }

                if let story = story(model: model, number: number) {
                    noteBanner(story)
                        .padding(.top, 12)
                        .padding(.horizontal, 26)
                        .opacity(landed ? 1 : 0)
                        .offset(y: landed ? 0 : 16)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.16), value: landed)
                        .transition(.opacity)
                }

                // A trailer is another model's: it doesn't count toward this one.
                let sameModel = partner.flatMap { $0.model.id == model.id ? [$0.number] : nil } ?? []
                let owned = Set(stats.owned(modelId: model.id).map(\.number)).union([number] + sameModel)
                let firstWorks = model.works && !stats.vehicles.contains { catalog.model(id: $0.modelId)?.works == true }
                Text(wrap.map { RevealHint.wrapped($0, isNewVehicle: isNewVehicle, newForm: newForm) }
                     ?? RevealHint.text(model: model, number: number, owned: owned, isNewVehicle: isNewVehicle,
                                        timesSeen: (existing?.timesSeen ?? 0) + 1, firstWorks: firstWorks))
                    .font(TaborFont.grotesk(15))
                    .foregroundStyle(Palette.routeInk)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                    .padding(.horizontal, 26)
                    .opacity(landed ? 1 : 0)
                    .offset(y: landed ? 0 : 18)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.18), value: landed)
            }
        }
        let actions = VStack(spacing: 10) {
            if ready, let step {
                // Rapid fire: the same hold-to-stick slider as a single catch, with the burst's words.
                HoldToStickButton(title: step.index + 1 == step.count ? "Stick it in and finish" : "Stick it in, next one",
                                  landed: landed, stuck: stuck, sticking: sticking,
                                  holdDuration: holdDuration, holding: $holding,
                                  onShortCancel: nudgeCard) {
                    Task { await stick() }
                }
            } else if ready {
                HoldToStickButton(landed: landed, stuck: stuck, sticking: sticking,
                                  holdDuration: holdDuration, holding: $holding,
                                  onShortCancel: nudgeCard) {
                    Task { await stick() }
                }
            } else if !choices.isEmpty {
                ForEach(choices) { choiceButton($0) }
            } else {
                bigButton(number == nil ? "Type the number" : "Pick the model") { editing = true }
            }
            HStack(spacing: 10) {
                Button {
                    editing = true
                } label: {
                    secondaryLabel(ready ? String(localized: "WRONG NUMBER?").sentenceCased
                                         : String(localized: "EDIT DETAILS").sentenceCased)
                }
                .buttonStyle(.plain)
                // Only when the photo had something else worth cutting.
                if ready, landed, stickerImage != nil, cut?.canRecut == true {
                    Button(action: recut) {
                        secondaryLabel(String(localized: "WRONG CUTOUT?").sentenceCased)
                            .opacity(recutting ? 0.5 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(recutting)
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 20)
        .opacity(sticking ? 0 : 1)

        ZStack {
            Palette.bg.ignoresSafeArea()
            RadialGradient(colors: [accent.opacity(0.04 + 0.18 * charge), .clear],
                           center: wide ? .init(x: 0.3, y: 0.5) : .init(x: 0.5, y: 0.26), startRadius: 10, endRadius: 340)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 0) {
                // Just the way out: a CONFIRM title here was taken for a button that did nothing.
                HStack {
                    // A far vehicle the read and the cut both missed: zoom in on it and read that.
                    Button {
                        Haptics.shared.tick()
                        cropping = true
                    } label: {
                        Label(String(localized: "CROP").sentenceCased, systemImage: "crop")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .controlGlass(Capsule(), interactive: true)
                            .hitArea(top: 4, bottom: 4, sides: 4)
                            .opacity(rereading ? 0.4 : 1)
                    }
                    .buttonStyle(StickerPressStyle())
                    .disabled(rereading || sticking || switchingShot)
                    Spacer()
                    if let step {
                        Mono("\(step.index + 1) / \(step.count)" as String, size: 12, weight: 600, color: Palette.sub)
                        Spacer()
                    }
                    Button {
                        draft.geotag?.cancel()
                        draft.debug?.log(step == nil ? "retake" : "skip", number: draft.number, modelId: draft.modelId)
                        if let step { step.done(nil) } else { dismiss() }
                    } label: {
                        Text(step != nil ? String(localized: "SKIP").sentenceCased
                             : draft.fromCamera ? String(localized: "RETAKE").sentenceCased
                             : String(localized: "CANCEL").sentenceCased)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .controlGlass(Capsule(), interactive: true)
                            .hitArea(top: 4, bottom: 4, sides: 4)
                    }
                    .buttonStyle(StickerPressStyle())
                    // Once it's going into the book, a skip would deal the next card a second time.
                    .disabled(stuck || sticking)
                }
                .padding(.top, 8)
                .padding(.horizontal, 26)

                if wide {
                    // An opened foldable: the sticker big on the left, what it is and what to do
                    // with it in a phone's column on the right.
                    HStack(spacing: 0) {
                        VStack(spacing: 22) {
                            stage(number: number, tier: tier, isNew: isNewVehicle && ready, foil: wrap != nil)
                                .scaleEffect(1.2)
                            shotStrip
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.leading, 16)
                        VStack(alignment: .leading, spacing: 0) {
                            header
                            details
                            Spacer(minLength: 16)
                            actions
                        }
                        .frame(width: 440)
                    }
                } else {
                    // Upright or half folded there's height to spare: a bigger sticker.
                    stage(number: number, tier: tier, isNew: isNewVehicle && ready, foil: wrap != nil)
                        .scaleEffect(tall ? 1.3 : 1)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 150, idealHeight: tall ? 340 : 258, maxHeight: tall ? 340 : 280)
                        .padding(.top, 12)
                    shotStrip
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                    header
                    details
                    Spacer(minLength: 16)
                    actions
                }
            }
            .foregroundStyle(Palette.ink)
            // A phone's width on a tall screen, not buttons stretched across it.
            .frame(maxWidth: tall ? 560 : .infinity)
            .padding(.top, missingInsets.top)
            .padding(.bottom, missingInsets.bottom)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            wide = WideLayout.isWide(size)
            tall = WideLayout.isTall(size)
        }
        // Belt and braces for imports: a reveal that came up while the photo picker was still
        // leaving was laid out with no safe area (CANCEL under the status bar). Whatever the
        // presentation reports, keep clear of what the window itself keeps clear of.
        .background {
            GeometryReader { geo in
                Color.clear.onChange(of: geo.safeAreaInsets, initial: true) { _, insets in
                    let window = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }
                        .compactMap(\.keyWindow).first?.safeAreaInsets ?? .zero
                    // Under a point is rounding, not a missing safe area: the reported insets
                    // wobble in the 13th decimal, and chasing that re-laid the reveal out forever.
                    let missing = { (gap: CGFloat) in gap >= 1 ? gap : 0 }
                    let fixed = EdgeInsets(top: missing(window.top - insets.top), leading: 0,
                                           bottom: missing(window.bottom - insets.bottom), trailing: 0)
                    if fixed != missingInsets { missingInsets = fixed }
                }
            }
        }
        .sheet(isPresented: $editing) {
            CorrectionSheet(draft: $draft)
        }
        .sheet(isPresented: $pickingPartner) {
            if let model, let number {
                PartnerSheet(model: model, number: number, suggestions: draft.partnerSuggestions,
                             owned: Set(catalog.secondCarModels(of: number, model: model)
                                .flatMap { stats.owned(modelId: $0.id).map(\.number) }),
                             partner: $draft.partner)
            }
        }
        .sheet(isPresented: $readingNote) {
            if let model, let number, let story = story(model: model, number: number) {
                NoteSheet(title: model.name(of: number), number: number, note: story.note, remark: story.remark)
            }
        }
        // Fixing the number asks again: the note belongs to the vehicle, not the photo.
        .task(id: "\(draft.modelId ?? "")/\(draft.number.map(String.init) ?? "")") {
            remark = nil
            guard let model, let number = draft.number else { return }
            let found = await RemarkService.remark(kind: model.kind, number: number, model: model)
            withAnimation(.easeOut(duration: 0.25)) { remark = found }
        }
        .fullScreenCover(isPresented: $cropping) {
            CropSheet(photo: draft.photo, preview: draft.preview, full: draft.full) { pick in
                cropping = false
                Task { await readCrop(pick) }
            }
        }
        // One key, so fixing number and model together replays the reveal once.
        .onChange(of: editKey) { _, _ in
            if skipEdit { skipEdit = false } else { edited() }
        }
        .onChange(of: draft.partner) { _, _ in refreshAlso() }
        .animation(.spring(response: 0.45, dampingFraction: 0.6), value: draft.wrap)
        // A burst tells the router once for all its cards.
        .onAppear { if step == nil { router.revealShown() } }
        // Only now may the book scroll to the catch: CATCH (and this cover with it) goes as the
        // tab switches, so the cover's own onDismiss never runs.
        .onDisappear { if step == nil { router.revealGone() } }
        .task {
            guard let tag = draft.geotag else { return }
            let place = await tag.value
            // A burst card may have switched to another shot, and its place, meanwhile.
            guard draft.geotag == tag else { return }
            placed = place
            placeKnown = true
        }
        .task {
            Haptics.shared.warmUp()
            await playReveal(run: 0)
            await loadReads()
        }
    }

    private var editKey: String { "\(draft.number ?? -1)|\(draft.modelId ?? "")" }

    /// Every number in the photo sharpens the suggestions.
    private func loadReads() async {
        if let read = draft.photoNumbers {
            photoNumbers = await read.value
            refreshPartner()
        }
        if let read = draft.photoRead {
            photoReport = await read.value
            refreshAlso()
        }
    }

    /// Crops the photo (a zoom into it, or the frame moved on the whole shot; 0–1 of the
    /// upright photo), reads and cuts it again, and replays the reveal with what that found.
    private func readCrop(_ pick: CropSheet.Pick) async {
        guard !rereading else { return }
        rereading = true
        defer { rereading = false }
        let photo = draft.photo, full = draft.full
        // Where the new photo sits in the whole shot, so CROP can move it again later.
        var kept = full
        let source: Data?, region: CGRect
        switch pick {
        case .zoom(let r):
            source = photo
            region = r
            if let f = full?.region {
                kept?.region = CGRect(x: f.minX + r.minX * f.width, y: f.minY + r.minY * f.height,
                                      width: r.width * f.width, height: r.height * f.height)
            }
        case .frame(let r):
            source = nil
            region = r
            kept?.region = r
        }
        guard let cropped = await Task.detached(priority: .userInitiated, operation: {
            (source ?? full?.file.data).flatMap { PhotoStore.crop($0, region: region) }
        }).value else { return Haptics.shared.nope() }
        draft.debug?.log("crop", note: "\(source == nil ? "frame " : "")\(DebugRecord.describe(region))")
        let fresh = await reread(draft, cropped)
        let before = editKey
        cut = nil
        stickerImage = nil
        stickerPNG = nil
        recuts = 0
        misreads = []
        alsoStickers = [:]
        photoNumbers = []
        photoReport = nil
        var next = fresh
        next.full = kept
        next.partner = nil
        // Zoom refines the same catch. Moving the frame can pick a different vehicle.
        if case .zoom = pick {
            next.line = draft.line ?? fresh.line
            if draft.modelPickedByHand || (draft.number != nil && fresh.number == nil) {
                next.number = draft.number
                next.modelId = draft.modelId
                next.choices = draft.choices
                next.modelPickedByHand = draft.modelPickedByHand
            }
        }
        if case .frame = pick { reframed = true }
        draft = next
        skipEdit = editKey != before
        replayReveal()
        await loadReads()
    }

    /// The other car and the model it goes under (a trailer's motor car is another model's),
    /// while it still fits the number and model on screen.
    private func secondCar(model: VehicleModel?, number: Int?) -> (number: Int, model: VehicleModel)? {
        guard let p = draft.partner, let model, let number,
              let other = catalog.secondCarModel(p, of: number, model: model)
        else { return nil }
        return (p, other)
    }

    /// "+ SECOND CAR", or the car you added, with a way to take it off again.
    private func partnerChip(partner: Int?, isNew: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                Haptics.shared.tick()
                pickingPartner = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "tram.fill").font(.system(size: 11, weight: .bold))
                    if let partner {
                        let tag = isNew ? String(localized: "NEW", comment: "Reveal tile: a model new to you") : String(localized: "SEEN AGAIN")
                        Mono("+ \(String(partner)) · \(tag)" as String, size: 12, weight: 700, spacing: 0.1,
                             color: isNew ? Palette.green : Palette.ink)
                    } else {
                        Mono("+ SECOND CAR", size: 12, weight: 700, spacing: 0.12, color: Palette.yellow)
                    }
                }
                .foregroundStyle(partner == nil ? Palette.yellow : isNew ? Palette.green : Palette.ink)
                .padding(.leading, 14)
                .padding(.trailing, partner == nil ? 14 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .hitArea(top: 4, bottom: 4, sides: 0)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(partner.map { Text("Second car \(String($0)). Change it") } ?? Text("Add the second car"))
            if partner != nil {
                Button {
                    Haptics.shared.tick()
                    draft.partner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.sub)
                        .padding(.horizontal, 12)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .hitArea(top: 4, bottom: 4, sides: 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove the second car")
            }
        }
        .frame(height: 36)
        .background(partner == nil ? Color.clear : Palette.card, in: Capsule())
        .overlay(Capsule().strokeBorder(partner == nil ? Palette.yellow.opacity(0.6) : Palette.hairline,
                                        style: StrokeStyle(lineWidth: 1, dash: partner == nil ? [4, 3] : [])))
        .animation(.snappy, value: partner)
    }

    /// "+ CHRISTMAS 2025?": the vehicle may be in its wrap today and the photo couldn't say.
    /// A tap says it is (the same deal as the second car: suggested, never automatic); the
    /// tag it turns into takes it off again.
    private func wrapChip(_ offered: Wrap) -> some View {
        let on = draft.wrap?.id == offered.id
        return Button {
            if on {
                Haptics.shared.tick()
                draft.wrap = nil
                draft.debug?.log("wrap-off", number: draft.number, modelId: draft.modelId, note: offered.id)
            } else {
                Haptics.shared.wrapAdded()
                draft.wrap = offered
                foilBurst += 1
                draft.debug?.log("wrap-confirmed", number: draft.number, modelId: draft.modelId, note: offered.id)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: offered.symbol).font(.system(size: 11, weight: .bold))
                if on {
                    Mono(offered.nameDisplay, size: 12, weight: 700, spacing: 0.1, color: Palette.foilDeep)
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).opacity(0.6)
                } else {
                    Mono("+ \(offered.nameDisplay)?" as String, size: 12, weight: 700, spacing: 0.1, color: Palette.foilInk)
                }
            }
            .foregroundStyle(on ? Palette.foilDeep : Palette.foilInk)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background { if on { Foil(animated: true).clipShape(Capsule()) } }
            .contentShape(Capsule())
            .hitArea(top: 4, bottom: 4, sides: 0)
        }
        .buttonStyle(.plain)
        .overlay(Capsule().strokeBorder(on ? Color.clear : Palette.foilInk.opacity(0.7),
                                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .accessibilityLabel(on ? Text("In its \(offered.nameDisplay.lowercased()) wrap. Take it off")
                               : Text("Is it in its \(offered.nameDisplay.lowercased()) wrap? Say it is"))
    }

    /// Whether the vehicle wears a wrap it may be in on the catch's date: the photo's words,
    /// its special line, its colours (`WrapCheck`). A wrap you confirmed by hand stays while
    /// it's still the one on offer.
    private func checkWrap(sticker: Data?) async {
        guard let model, let number = draft.number else {
            draft.wrapFinding = nil
            draft.wrap = nil
            return
        }
        let candidates = catalog.wraps(kind: model.kind, number: number, on: draft.date)
        guard !candidates.isEmpty else {
            draft.wrapFinding = nil
            draft.wrap = nil
            return
        }
        let report = await draft.photoRead?.value
        let texts = ((report?.full ?? []) + (report?.tiles ?? [])).map(\.text)
        let photo = draft.photo
        let colours = await Task.detached(priority: .userInitiated) {
            WrapColours.shares(sticker: sticker, photo: photo)
        }.value
        let line = draft.line?.trimmingCharacters(in: .whitespaces).nonEmpty
        let findings = candidates.map { WrapFinding(wrap: $0, verdict: WrapCheck.verdict(wrap: $0, colours: colours, texts: texts, line: line)) }
        // Dressed beats unsure beats plain.
        let rank: (WrapVerdict) -> Int = { if case .dressed = $0 { 0 } else if $0 == .unsure { 1 } else { 2 } }
        let best = findings.min { rank($0.verdict) < rank($1.verdict) }!
        let confirmed = draft.wrap.flatMap { w in best.verdict == .unsure && w.id == best.wrap.id ? w : nil }
        draft.wrapFinding = best
        if case .dressed = best.verdict { draft.wrap = best.wrap } else { draft.wrap = confirmed }
        let masked = colours?.masked == true
        draft.debug?.update {
            $0.wrap = .init(wrap: best.wrap.id, verdict: best.verdict.label, from: colours == nil ? nil : masked ? "sticker" : "photo",
                            shares: colours?.summary)
        }
    }

    /// Suggestions follow the number and model; a partner that no longer fits them goes.
    private func refreshPartner() {
        guard let model, let number = draft.number else {
            draft.partnerSuggestions = []
            draft.partner = nil
            return
        }
        draft.partnerSuggestions = CoupledSet.suggestions(for: number, model: model, photoNumbers: photoNumbers,
                                                          nearby: draft.nearby, catalog: catalog)
        draft.partner = secondCar(model: model, number: number)?.number
    }

    /// The caught vehicle's note and czynaczas.pl's remark, when it has either. A remark of a word
    /// or two on its own ("Stary.") isn't a story worth a banner.
    private func story(model: VehicleModel, number: Int) -> (note: VehicleNote?, remark: VehicleRemark?)? {
        let note = model.note(of: number)
        let shown = VehicleRemark.shown(remark, beside: note)
        guard note != nil || shown?.isShort == false else { return nil }
        return (note, shown)
    }

    /// "THIS ONE HAS A STORY" and the note's first line; a tap opens the whole note.
    private func noteBanner(_ story: (note: VehicleNote?, remark: VehicleRemark?)) -> some View {
        let teaser = story.note?.text ?? story.remark.map { AppLanguage.polish ? $0.text : $0.english ?? $0.text } ?? ""
        return Button {
            Haptics.shared.tick()
            readingNote = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "text.book.closed.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Palette.bg)
                    .frame(width: 30, height: 30)
                    .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Mono("THIS ONE HAS A STORY", size: 10.5, weight: 700, spacing: 0.12, color: Palette.yellow)
                    Text(teaser)
                        .font(TaborFont.grotesk(13))
                        .foregroundStyle(Palette.routeInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.sub)
            }
            .padding(.vertical, 10)
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("This one has a story. Read its note"))
    }

    /// "+ 5897 · ALSO IN SHOT" for another vehicle read in the photo; tap to add it as a catch
    /// of its own, tap again to leave it out.
    private func alsoChip(_ v: AlsoInShot.Vehicle, isNew: Bool) -> some View {
        let added = draft.alsoAdded.contains(v.number)
        let tint = !added ? Palette.yellow : isNew ? Palette.green : Palette.ink
        return Button {
            Haptics.shared.tick()
            withAnimation(.snappy) {
                if added { draft.alsoAdded.removeAll { $0 == v.number } } else { draft.alsoAdded.append(v.number) }
            }
        } label: {
            HStack(spacing: 7) {
                // Its pre-decoded thumbnail says which vehicle in the photo this is.
                if let thumb = alsoStickers[v.number]?.thumb {
                    Image(uiImage: thumb).resizable().scaledToFit().frame(width: 30, height: 20)
                } else {
                    Image(systemName: v.model.kind == .tram ? "tram.fill" : "bus.fill").font(.system(size: 11, weight: .bold))
                }
                if added {
                    let tag = isNew ? String(localized: "NEW", comment: "Reveal tile: a model new to you") : String(localized: "SEEN AGAIN")
                    Mono("+ \(String(v.number)) · \(tag)" as String, size: 12, weight: 700, spacing: 0.1, color: tint)
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.sub)
                } else {
                    Mono("+ \(String(v.number)) · \(String(localized: "ALSO IN SHOT"))" as String, size: 12, weight: 700,
                         spacing: 0.1, color: tint)
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(added ? Palette.card : Color.clear, in: Capsule())
            .contentShape(Capsule())
            .hitArea(top: 4, bottom: 4, sides: 0)
        }
        .buttonStyle(.plain)
        .overlay(Capsule().strokeBorder(added ? Palette.hairline : Palette.yellow.opacity(0.6),
                                        style: StrokeStyle(lineWidth: 1, dash: added ? [] : [4, 3])))
        .accessibilityLabel(added ? Text("\(String(v.number)), \(v.model.name), added. Leave it out")
                                  : Text("Also in the photo: \(String(v.number)), \(v.model.name). Add it"))
    }

    /// Other vehicles follow the number, model and second car; one you added that's no longer
    /// offered goes. Each gets its sticker cut straight away: a number one digit off the caught
    /// one that's painted on the caught vehicle is a misreading, and drops out.
    private func refreshAlso() {
        guard let report = photoReport, let model, let number = draft.number else {
            draft.alsoInShot = []
            draft.alsoAdded = []
            return
        }
        draft.alsoInShot = AlsoInShot.vehicles(in: report.reads, caught: number, model: model, partner: draft.partner,
                                               catalog: catalog, nearby: draft.nearby, manual: manual.map)
        let offered = Set(draft.alsoInShot.map(\.number))
        draft.alsoAdded.removeAll { !offered.contains($0) }
        let caught = number
        for v in draft.alsoInShot where alsoStickers[v.number] == nil && !misreads.contains(v.number) {
            guard let task = draft.sticker else { continue }
            let avoid = cut?.label, box = v.box, n = v.number
            Task {
                enum CutOutcome: Sendable {
                    case sticker(Data, UIImage, String)
                    case sameObject
                    case none(String)
                }
                let outcome = await Task.detached(priority: .userInitiated) { () -> CutOutcome in
                    guard let main = await task.value else { return .none("none") }
                    let other = StickerCut.other(main.lift, numberBox: box, avoiding: avoid ?? main.label)
                    switch other {
                    case .sticker(let png):
                        let thumb = PhotoStore.downsample(png, maxPixel: 90).map {
                            UIImage(cgImage: $0).preparingForDisplay() ?? UIImage(cgImage: $0)
                        } ?? UIImage(data: png)
                        guard let thumb else { return .none("none") }
                        return .sticker(png, thumb, "\(other)")
                    case .sameObject:
                        return .sameObject
                    default:
                        return .none("\(other)")
                    }
                }.value
                // The number was fixed meanwhile: this was judged against the old one.
                guard draft.number == caught else { return }
                let note: String
                switch outcome {
                case .sticker(let png, let thumb, let desc):
                    withAnimation(.snappy) { alsoStickers[n] = (png, thumb) }
                    note = desc
                case .sameObject where AlsoInShot.couldBeMisread(n, of: caught):
                    withAnimation(.snappy) {
                        misreads.insert(n)
                        draft.alsoAdded.removeAll { $0 == n }
                    }
                    note = "sameObject"
                case .sameObject:
                    note = "sameObject"
                case .none(let desc):
                    note = desc
                }
                draft.debug?.log("also-in-shot", number: n, modelId: draft.alsoInShot.first { $0.number == n }?.model.id,
                                 note: note)
            }
        }
    }

    /// One of the models a shared number is on. Picking it plays the reveal; it isn't saved as
    /// a manual assignment, so the next 2021 asks again.
    private func choiceButton(_ m: VehicleModel) -> some View {
        Button {
            Haptics.shared.detent()
            draft.modelId = m.id
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.number.map(m.name(of:)) ?? m.name).font(TaborFont.grotesk(17, 700)).lineLimit(1).minimumScaleFactor(0.8)
                    // Years first: on a narrow phone it's "TRAMWAJE WARSZAWSKIE" that should get cut.
                    HStack(spacing: 4) {
                        Image(systemName: m.kind == .bus ? "bus.fill" : "tram.fill")
                            .font(.system(size: 10.5))
                            .accessibilityLabel(m.kind.name)
                        Mono([m.yearsDisplay, m.operators.first?.uppercased()].compactMap { $0 }.joined(separator: " · "),
                             size: 10, color: Palette.sub)
                            .lineLimit(1)
                    }
                    .foregroundStyle(Palette.sub)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.faint)
            }
            .foregroundStyle(Palette.ink)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.yellow.opacity(0.35)))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(StickerPressStyle())
    }

    private func secondaryLabel(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(Palette.routeInk)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }

    /// The lifter found more than one object and kept the wrong one: cut the next instead.
    private func recut() {
        guard let current = cut, !recutting else { return }
        recutting = true
        Haptics.shared.tick()
        Task {
            let next = await Task.detached(priority: .userInitiated) { current.next() }.value
            let image = await Self.decoded(next?.png)
            recutting = false
            guard let next else { return Haptics.shared.nope() }
            recuts += 1
            let n = recuts
            draft.debug?.update { $0.sticker?.recuts = n }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                cut = next
                stickerPNG = next.png
                stickerImage = image
            }
        }
    }

    // MARK: - Stage

    /// Photo while developing, die-cut sticker once landed.
    @ViewBuilder
    private func stage(number: Int?, tier: Tier, isNew: Bool, foil: Bool) -> some View {
        ZStack {
            // 1. The raw photo, washed out and pulsing while the cut-out is made.
            //    If no subject could be lifted, the photo card itself becomes the sticker.
            if !landed || stickerImage == nil {
                photoCard
                    .background {
                        if landed && foil {
                            Foil(animated: true).clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                                .padding(-3)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if landed && isNew { newBadge }
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            }

            // 2. The sticker.
            if landed, let img = stickerImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .modifier(FoilIf(on: foil, image: Image(uiImage: img), width: 5, animated: true))
                    // Shadow before the sheen: under it, the blur was redrawn every frame.
                    .shadow(color: .black.opacity(0.6), radius: 14, y: 16)
                    .overlay {
                        GlossSweep()
                            .mask(Image(uiImage: img).resizable().scaledToFit())
                    }
                    .overlay(alignment: .topTrailing) {
                        if isNew { newBadge }
                    }
                    // A re-cut or another shot slaps down like the first one did.
                    .id("\(shown)/\(cut?.index ?? 0)")
                    .transition(.asymmetric(insertion: .scale(scale: 1.35).combined(with: .opacity), removal: .opacity))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if landed, let number {
                NumberTag(number: number, size: 25) { EmptyView() }
                    .offset(x: 6, y: 12)
            }
        }
        .frame(maxWidth: wide || tall ? 330 : 380, maxHeight: 232)
        .padding(.horizontal, 19)
        .padding(.bottom, 16)
        .overlay { if sparkle { SparkleBurst(color: tier == .common ? Palette.yellow : tier.color) } }
        // The wrap's own: foil-coloured, again whenever the chip adds it.
        .overlay { if foilBurst > 0 { SparkleBurst(color: Palette.foilInk, colors: Palette.foil, reach: 1.15).id(foilBurst) } }
        .rotation3DEffect(.degrees(Double(tilt.width) / 8), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(Double(-tilt.height) / 8), axis: (x: 1, y: 0, z: 0))
        .rotationEffect(.degrees(sticking ? 0 : -2.2 + (nudge ? 3 : 0)))
        .scaleEffect(sticking ? 0.18 : (holding ? 0.94 : 1))
        .animation(holding ? .linear(duration: holdDuration) : .spring(response: 0.35), value: holding)
        .offset(y: sticking ? 520 : 0)
        .opacity(sticking ? 0 : 1)
        .gesture(
            DragGesture()
                .onChanged { v in tilt = CGSize(width: max(-90, min(90, v.translation.width)),
                                                height: max(-90, min(90, v.translation.height))) }
                .onEnded { _ in withAnimation(.spring(response: 0.5, dampingFraction: 0.45)) { tilt = .zero } }
        )
    }

    private var shown: Int { shotPicked ?? step?.shown ?? 0 }

    /// A burst card's shots of this vehicle, in the order they were taken, for when the pick
    /// isn't the one you'd keep: tap another and it takes over the card.
    @ViewBuilder
    private var shotStrip: some View {
        if let shots = step?.shots, shots.count > 1 {
            // A long row mustn't widen the reveal and make it switch layouts.
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(shots.indices, id: \.self) { i in
                            let on = i == shown
                            Button { showShot(i) } label: {
                                Group {
                                    if let img = shots[i].preview {
                                        Image(uiImage: img).resizable().scaledToFill()
                                    } else {
                                        Palette.photoWell
                                    }
                                }
                                .frame(width: 46, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(on ? Palette.yellow : Color.white.opacity(0.14), lineWidth: on ? 2 : 1))
                                .opacity(on ? 1 : 0.55)
                                .scaleEffect(on ? 1.06 : 1)
                                // The thumbnails are small: the tap reaches past them.
                                .padding(4)
                                .contentShape(Rectangle())
                            }
                            .id(i)
                            .buttonStyle(.plain)
                            .disabled(switchingShot || sticking || rereading)
                            .accessibilityLabel(String(localized: "Shot \(i + 1) of \(shots.count)",
                                                       comment: "A burst card's thumbnail of one of the vehicle's shots"))
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.center, for: .alignment)
                .onAppear { proxy.scrollTo(shown, anchor: .center) }
            }
            .frame(height: 40)
            .padding(.vertical, -4)
            .opacity(landed ? 1 : 0)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: shown)
            .animation(.easeOut(duration: 0.3), value: landed)
        }
    }

    /// Puts another of the card's shots on it: its photo, sticker and read. What you fixed by
    /// hand (number, model, line, second car) stays, and so does a wrap you confirmed if this
    /// shot leaves it unsure too.
    private func showShot(_ i: Int) {
        guard let step, step.shots.indices.contains(i), i != shown, !switchingShot, !sticking, !stuck else { return }
        let other = step.shots[i]
        switchingShot = true
        Haptics.shared.tick()
        shotPicked = i
        let typedLine = (draft.line ?? "") != (draft.autoLine ?? "")
        let before = editKey
        // A vehicle found by moving the frame on the last shot isn't the one in this one.
        if reframed {
            reframed = false
            draft.number = other.number
            draft.modelId = other.modelId
            draft.choices = other.choices
            draft.modelPickedByHand = other.modelPickedByHand
            draft.partner = nil
            draft.wrap = other.wrap
        }
        skipEdit = editKey != before
        draft.photo = other.photo
        draft.full = other.full
        draft.preview = other.preview
        draft.sticker = other.sticker
        draft.photoNumbers = other.photoNumbers
        draft.photoRead = other.photoRead
        draft.debug = other.debug
        draft.date = other.date
        draft.nearby = other.nearby
        draft.geotag = other.geotag
        draft.wrapFinding = nil
        if !typedLine {
            draft.line = other.line
            draft.autoLine = other.autoLine
        }
        cut = nil
        recuts = 0
        misreads = []
        alsoStickers = [:]
        photoNumbers = []
        photoReport = nil
        draft.debug?.log("shot", number: draft.number, modelId: draft.modelId, note: "\(i + 1) of \(step.shots.count)")
        // Where this shot was taken; the save waits for it like the first shot's.
        placeKnown = false
        placed = nil
        let tag = other.geotag
        Task {
            let place = await tag?.value
            guard draft.geotag == tag else { return }
            placed = place
            placeKnown = true
        }
        Task {
            let made = await other.sticker?.value
            let image = await Self.decoded(made?.png)
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                cut = made
                stickerPNG = made?.png
                stickerImage = image
            }
            switchingShot = false
            await checkWrap(sticker: made?.png)
            await loadReads()
        }
    }

    private var photoCard: some View {
        GeometryReader { geo in
            ZStack {
                Palette.photoWell
                if let img = draft.preview {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
        }
        .aspectRatio(3 / 2, contentMode: .fit)
        .frame(maxWidth: 286, maxHeight: 196)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // A tall imported photo would otherwise take taps outside the card.
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(developing ? 0.45 * (1 - charge) + 0.12 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 14)
        .blur(radius: developing ? 3 * (1 - charge) : 0)
        .scaleEffect(pulse ? 0.97 : 1)
        .task(id: developing && !lowPower) {
            if developing && !lowPower {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    pulse = false
                }
            }
        }
    }

    private var newBadge: some View {
        Mono("NEW", size: 11, weight: 700, spacing: 0.14, color: .white)
            .padding(.vertical, 5)
            .padding(.horizontal, 9)
            .background(Palette.red, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(.white, lineWidth: 2.5))
            .rotationEffect(.degrees(8))
            .shadow(color: .black.opacity(0.4), radius: 4, y: 3)
            .offset(x: 4, y: -6)
            .transition(.scale(scale: 0.2).combined(with: .opacity))
    }

    // MARK: - Hold to stick

    private func bigButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(TaborFont.grotesk(16, 700))
                .em(-0.01, size: 16)
                .foregroundStyle(Palette.bg)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(StickerPressStyle())
    }

    private func nudgeCard() {
        // A quick tap: teach the gesture with a wobble instead of doing nothing.
        Haptics.shared.nope()
        withAnimation(.spring(response: 0.2, dampingFraction: 0.3)) { nudge = true }
        Task {
            try? await Task.sleep(for: .milliseconds(160))
            withAnimation(.spring(response: 0.3, dampingFraction: 0.4)) { nudge = false }
        }
    }

    // MARK: - Sequencing

    private static func buildTime(_ t: Tier) -> Double {
        switch t {
        case .common: 0.05
        case .rare: 0.35
        case .gold: 0.62
        case .legendary: 1.0
        case .vintage, .onTest, .works: 0.62
        }
    }

    /// A sticker ready to draw. Left to the first draw, it's unpacked on the main thread, right
    /// as it lands.
    nonisolated private static func decoded(_ png: Data?) async -> UIImage? {
        guard let png, let image = UIImage(data: png) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    private func playReveal(run: Int) async {
        // Wait for the cut-out (usually ~0.2s on device), capped so a slow model never stalls.
        if stickerImage == nil, let task = draft.sticker {
            let made = await withTaskGroup(of: StickerCut??.self) { group in
                group.addTask { await task.value }
                group.addTask { try? await Task.sleep(for: .seconds(2.5)); return .some(nil) }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first ?? nil
            }
            let image = await Self.decoded(made?.png)
            guard run == revealRun else { return }
            cut = made
            stickerPNG = made?.png
            stickerImage = image
        }

        guard let model, draft.number != nil else {
            // Nothing to celebrate yet: show the sticker and ask.
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) { developing = false; charge = 1; landed = true }
            // A shared number asks right here, with the choices on screen; no buzz, nothing's wrong.
            guard choices.isEmpty else { return Haptics.shared.tick() }
            Haptics.shared.nope()
            // Nothing read: the screen offers typing it or cropping to it, side by side (#94).
            guard draft.number != nil else { return }
            try? await Task.sleep(for: .milliseconds(350))
            editing = true
            return
        }
        await checkWrap(sticker: stickerPNG)
        guard run == revealRun else { return }
        let isNewModel = draft.book.stats.ownedCount(modelId: model.id) == 0
        // In its wrap: the longest build and its own haptic, over any tier's.
        let wrapped = draft.wrap != nil
        let build = wrapped ? Haptics.wrapBuild : Self.buildTime(model.tier)
        // A rapid fire card follows straight on from the last one's stick: just the landing,
        // not the whole build-up and sparkle, so the two don't run into one long buzz.
        if step != nil {
            Haptics.shared.revealLanding(after: build)
        } else if wrapped {
            Haptics.shared.wrapReveal()
        } else {
            Haptics.shared.reveal(tier: model.tier, isNewModel: isNewModel)
        }
        withAnimation(.easeIn(duration: build)) { charge = 1 }
        try? await Task.sleep(for: .seconds(build))
        guard run == revealRun else { return }
        withAnimation(.spring(response: wrapped ? 0.5 : 0.42, dampingFraction: wrapped ? 0.5 : 0.58)) {
            developing = false
            landed = true
        }
        sparkle = !wrapped && (isNewModel || model.tier != .common)
        if wrapped { foilBurst += 1 }
        try? await Task.sleep(for: .seconds(0.9))
        withAnimation(.easeOut(duration: 0.8)) { charge = 0.35 }
    }

    private func edited() {
        reframed = false
        refreshPartner()
        // Misreads were judged against the old number, and a cut avoided the old vehicle.
        misreads = []
        alsoStickers = [:]
        refreshAlso()
        // A line the feed filled in follows a corrected number, unless you typed your own.
        if draft.fromCamera, (draft.line ?? "") == (draft.autoLine ?? ""),
           let number = draft.number, let model {
            draft.line = LiveHints.line(for: number, kind: model.kind, snapshot: LiveFleetService.shared.snapshot,
                                        at: draft.date, model: model, nearby: draft.nearby, catalog: catalog)
            draft.autoLine = draft.line
        }
        draft.debug?.log("edited", number: draft.number, modelId: draft.modelId, line: draft.line)
        replayReveal()
    }

    private func replayReveal() {
        revealRun += 1
        landed = false
        developing = true
        charge = 0
        sparkle = false
        foilBurst = 0
        let run = revealRun
        Task { await playReveal(run: run) }
    }

    private func stick() async {
        guard let model, let number = draft.number, !sticking, !stuck, !rereading else { return }
        stuck = true
        holding = false
        Haptics.shared.endHold()
        Haptics.shared.stick()

        let ownedBefore = Set(draft.book.stats.owned(modelId: model.id).map(\.number))
        let partner = secondCar(model: model, number: number)
        let cars = [number] + (partner.flatMap { $0.model.id == model.id ? [$0.number] : nil } ?? [])
        // Pre-decode thumbnails off-main during the 620 ms peel+slap flight so opening the book
        // never decodes full-res stickers or photos on the main thread.
        let photoData = draft.photo
        let cutPNG = stickerPNG
        let extraPNGs: [Int: Data] = Dictionary(uniqueKeysWithValues: draft.alsoAdded.compactMap { n in
            alsoStickers[n].map { (n, $0.png) }
        })
        // Lists only show the photo for vehicles without a cut-out.
        let needsPhoto = cutPNG == nil || extraPNGs.count < draft.alsoAdded.count
        let prewarmTask = Task.detached(priority: .userInitiated) {
            let sizes = PrewarmedThumbs.sizes
            let sticker = Self.decodeThumbs(from: cutPNG, sizes: sizes)
            let photo = needsPhoto ? Self.decodeThumbs(from: photoData, sizes: sizes) : [:]
            var also: [Int: [Int: UIImage]] = [:]
            for (n, png) in extraPNGs {
                also[n] = Self.decodeThumbs(from: png, sizes: sizes)
            }
            return PrewarmedThumbs(sticker: sticker, photo: photo, also: also)
        }
        // Peel: lift and straighten.
        withAnimation(.easeOut(duration: 0.2)) { tilt = .zero }
        try? await Task.sleep(for: .milliseconds(240))
        // Slap: fly down into the book. Saving wakes every screen that shows the book, so it
        // waits until the flight is over: on a busy phone that work made it crawl at 2 fps.
        HangLog.mark("stick")
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { sticking = true }
        // By 380 ms the sticker is out of sight, though the spring runs on a little.
        try? await Task.sleep(for: .milliseconds(380))
        let prewarmed = await prewarmTask.value
        await save(model: model, number: number, prewarmed: prewarmed)

        let owned = ownedBefore.union(cars)
        // As the badges count: what's in service, plus the retired ones you have.
        let batchDone = cars.contains { car in
            model.batch(containing: car).map { model.needed($0.numbers, mine: owned).allSatisfy(owned.contains) } ?? false
        }
        let firstTime = !ownedBefore.isSuperset(of: cars)
        if let step {
            step.done(draft)
        } else {
            router.draft = nil
            router.openModel(model.id, landing: number)
            dismiss()
        }
        if firstTime, batchDone || model.needed(model.numbers, mine: owned).allSatisfy(owned.contains) {
            try? await Task.sleep(for: .milliseconds(450))
            Haptics.shared.completed()
        }
    }

    nonisolated private static func decodeThumbs(from data: Data?, sizes: [Int]) -> [Int: UIImage] {
        guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
        var out: [Int: UIImage] = [:]
        for size in sizes where out[size] == nil {
            guard let cg = PhotoStore.thumbnail(from: src, maxPixel: size) else { continue }
            out[size] = UIImage(cgImage: cg).preparingForDisplay() ?? UIImage(cgImage: cg)
        }
        return out
    }

    private func save(model: VehicleModel, number: Int, prewarmed: PrewarmedThumbs) async {
        HangLog.mark("save")
        // Snapshot the finished cuts after the flight. Each sighting owns its files,
        // but writing full-size photos mustn't block the transition to the book.
        let partner = secondCar(model: model, number: number)
        let extras = draft.alsoAdded.compactMap { n -> AlsoInShot.Vehicle? in
            guard !misreads.contains(n) else { return nil }
            return draft.alsoInShot.first { $0.number == n }
        }
        let photo = draft.photo
        let cut = stickerPNG
        let cuts = [cut] + (partner == nil ? [] : [cut]) + extras.map { alsoStickers[$0.number]?.png }
        let files = await Task.detached(priority: .userInitiated) {
            let ext = PhotoStore.fileExtension(of: photo)
            return cuts.map { png in
                (photo: PhotoStore.save(photo, ext: ext), sticker: png.flatMap { PhotoStore.save($0, ext: "png") })
            }
        }.value
        HangLog.mark("save records")
        func seed(_ images: [Int: UIImage], for file: String?) {
            guard let file, !images.isEmpty else { return }
            let snap = PhotoStore.snapshot(for: file)
            for (size, img) in images {
                PhotoStore.seedCache(img, for: file, maxPixel: size, snapshot: snap)
            }
        }
        let line = draft.line?.trimmingCharacters(in: .whitespaces).nonEmpty
        let s = Sighting(number: number, modelId: model.id, date: draft.date, line: line,
                         photoFile: files[0].photo, stickerFile: files[0].sticker)
        s.wrap = draft.wrap?.id
        seed(prewarmed.sticker, for: s.stickerFile)
        seed(prewarmed.photo, for: s.photoFile)
        context.insert(s)
        draft.debug?.log("stuck", number: number, modelId: model.id, line: s.line, note: s.wrap)
        // A coupled tram's other car: a catch of its own, with its own copies of the files so
        // deleting either car leaves the other whole. The model you shot, or for a trailer and
        // its motor car the tram model that pairs (never `catalog.match`: its number may be a
        // bus's too), and a millisecond earlier so lists keep the shot car on top.
        var cars = [s]
        var carStickers: [(group: Int, png: Data?)] = [(-1, cut)]
        if let (p, pModel) = partner {
            let second = Sighting(number: p, modelId: pModel.id, date: draft.date.addingTimeInterval(-0.001), line: line,
                                  photoFile: files[1].photo, stickerFile: files[1].sticker)
            second.pairedWith = number
            seed(prewarmed.sticker, for: second.stickerFile)
            seed(prewarmed.photo, for: second.photoFile)
            context.insert(second)
            cars.append(second)
            carStickers.append((-1, cut))
            let source = draft.partnerSuggestions.first { $0.number == p }?.source.rawValue ?? "typed"
            draft.debug?.log("partner", number: p, modelId: pModel.id, line: line, note: source)
        }
        // The caught vehicle (and its second car) share the sticker; other vehicles in the shot
        // have their own, or none.
        let shot = cars
        // Other vehicles in the shot: catches of their own, each with its own copy of the photo,
        // and a moment earlier still so the one you shot stays on top.
        for (i, v) in extras.enumerated() {
            let n = v.number
            let vLine = draft.fromCamera
                ? LiveHints.line(for: n, kind: v.model.kind, snapshot: LiveFleetService.shared.snapshot,
                                 at: draft.date, model: v.model, nearby: draft.nearby, catalog: catalog)
                : nil
            let extraPNG = cuts[cars.count]
            let other = Sighting(number: n, modelId: v.model.id, date: draft.date.addingTimeInterval(-0.002 - 0.001 * Double(i)),
                                 line: vLine, photoFile: files[cars.count].photo,
                                 stickerFile: files[cars.count].sticker)
            seed(prewarmed.also[n] ?? [:], for: other.stickerFile)
            seed(prewarmed.photo, for: other.photoFile)
            context.insert(other)
            cars.append(other)
            carStickers.append((n, extraPNG))
            draft.debug?.log("also-added", number: n, modelId: v.model.id, line: vLine)
        }
        if draft.modelPickedByHand {
            context.assign(number: number, to: model.id, existing: manual)
        }
        // The place was being worked out from the shutter on, so it's usually in by now: it
        // goes into the first save rather than making one of its own.
        if placeKnown { _ = place(cars, at: placed) }
        try? context.save()
        // A moment worth asking for a tip on; the sheet waits until the reveal has gone.
        let catches = (try? context.fetchCount(FetchDescriptor<Sighting>(predicate: #Predicate { $0.pairedWith == nil }))) ?? 0
        let added = cars.filter { $0.pairedWith == nil }.count
        let firstLegendary = SupportAsk.isFirstLegendary(before: draft.book.stats, caught: cars.map(\.modelId), catalog: catalog)
        if let reason = SupportAsk.reason(catchesBefore: catches - added, catchesAfter: catches, firstLegendary: firstLegendary) {
            router.askForSupport(reason)
        }
        // Shrinking a full-size shot and stickers off the main thread, then pre-warming
        // ThumbStore and PhotoStore.cache before mutating sightings so the book redraws at 0 ms.
        let jobs = cars.enumerated().map { idx, car in
            CompactionInput(index: idx, photoFile: car.photoFile, stickerFile: car.stickerFile,
                            stickerGroup: carStickers[idx].group, stickerPNG: carStickers[idx].png)
        }
        let original = draft.photo
        Task { @MainActor in
            let results = await Task.detached(priority: .utility) {
                Self.compactAndPrewarm(jobs: jobs, originalPhoto: original)
            }.value
            await BookQuiet.pass()
            var replaced: [String] = []
            for r in results {
                let car = cars[r.index]
                let alive = !car.isDeleted && car.modelContext != nil
                if let newPhoto = r.newPhoto {
                    if alive && car.photoFile == r.oldPhoto {
                        if let snap = r.photoSnap {
                            for (size, img) in r.photoThumbs { PhotoStore.seedCache(img, for: newPhoto, maxPixel: size, snapshot: snap) }
                        }
                        car.photoFile = newPhoto
                        if let oldPhoto = r.oldPhoto { replaced.append(oldPhoto) }
                    } else {
                        PhotoStore.delete(newPhoto)
                    }
                }
                if let newSticker = r.newSticker {
                    if alive && car.stickerFile == r.oldSticker {
                        if let snap = r.stickerSnap {
                            for (size, img) in r.stickerThumbs { PhotoStore.seedCache(img, for: newSticker, maxPixel: size, snapshot: snap) }
                        }
                        car.stickerFile = newSticker
                        if let oldSticker = r.oldSticker { replaced.append(oldSticker) }
                    } else {
                        PhotoStore.delete(newSticker)
                    }
                }
            }
            guard !replaced.isEmpty else { return }
            // The book still names the old files until this save goes through: keep them if it doesn't.
            guard (try? context.save()) != nil else { return }
            replaced.forEach(PhotoStore.delete)
        }
        // After the reveal, never during it: the Photos permission prompt may appear here.
        if draft.fromCamera, saveToGallery {
            let data = draft.photo
            Task.detached { await PhotoStore.saveToGallery(data) }
        }
        // Subject lifting can outlast the reveal's 2.5 s cap (first run loads the model);
        // attach the sticker whenever it's ready instead of losing it.
        if s.stickerFile == nil, let stickerTask = draft.sticker {
            let shotCount = shot.count
            Task { @MainActor in
                guard let png = await stickerTask.value?.png else { return }
                let prepared = await Task.detached(priority: .utility) { () -> [(file: String, thumbs: [Int: UIImage], snap: PhotoStore.CacheSnapshot)] in
                    let small = PhotoStore.compactSticker(png)
                    let data = small ?? png
                    let ext = small != nil ? "heic" : "png"
                    return (0..<shotCount).compactMap { _ in
                        guard let file = PhotoStore.save(data, ext: ext) else { return nil }
                        let thumbs = ThumbStore.make(from: data, of: file, sizes: PrewarmedThumbs.sizes)
                        return (file, thumbs, PhotoStore.snapshot(for: file))
                    }
                }.value
                await BookQuiet.pass()
                var placed = false
                for (car, item) in zip(shot, prepared) {
                    if car.stickerFile == nil && !car.isDeleted && car.modelContext != nil {
                        for (size, img) in item.thumbs {
                            PhotoStore.seedCache(img, for: item.file, maxPixel: size, snapshot: item.snap)
                        }
                        car.stickerFile = item.file
                        placed = true
                    } else {
                        PhotoStore.delete(item.file)
                    }
                }
                if placed { try? context.save() }
            }
        }
        // The place wasn't known yet at the save (a quick shot, a slow fix): it follows.
        if !placeKnown, let tagTask = draft.geotag {
            Task { @MainActor in
                let tag = await tagTask.value
                await BookQuiet.pass()
                guard place(cars, at: tag) else { return }
                try? context.save()
            }
        }
    }

    /// Puts the catch's cars where it was made; false when there's no place to give them.
    private func place(_ cars: [Sighting], at tag: Geotag?) -> Bool {
        let place = tag.map { "\($0.coordinate.latitude), \($0.coordinate.longitude) · \($0.street ?? "?"), \($0.district ?? "?")" }
        draft.debug?.update { $0.geotag = place ?? "no location" }
        guard let tag else { return false }
        for car in cars where !car.isDeleted && car.modelContext != nil {
            car.latitude = tag.coordinate.latitude
            car.longitude = tag.coordinate.longitude
            car.street = tag.street
            car.district = tag.district
        }
        return true
    }

    private struct CompactionInput: Sendable {
        let index: Int
        let photoFile: String?
        let stickerFile: String?
        let stickerGroup: Int
        let stickerPNG: Data?
    }

    private struct CompactionResult: Sendable {
        let index: Int
        let oldPhoto: String?
        let newPhoto: String?
        let photoThumbs: [Int: UIImage]
        let photoSnap: PhotoStore.CacheSnapshot?
        let oldSticker: String?
        let newSticker: String?
        let stickerThumbs: [Int: UIImage]
        let stickerSnap: PhotoStore.CacheSnapshot?
    }

    nonisolated private static func compactAndPrewarm(jobs: [CompactionInput], originalPhoto: Data) -> [CompactionResult] {
        let sizes = PrewarmedThumbs.sizes
        let hasPhoto = jobs.contains { $0.photoFile != nil }
        let smallPhoto = hasPhoto ? PhotoStore.compact(originalPhoto) : nil
        var compactedStickers: [Int: Data] = [:]
        return jobs.map { job in
            var newPhoto: String?
            var photoThumbs: [Int: UIImage] = [:]
            var photoSnap: PhotoStore.CacheSnapshot?
            if let oldPhoto = job.photoFile {
                if let smallPhoto, let saved = PhotoStore.save(smallPhoto, ext: "heic") {
                    newPhoto = saved
                    if job.stickerFile == nil {
                        photoThumbs = ThumbStore.make(from: smallPhoto, of: saved, sizes: sizes)
                        photoSnap = PhotoStore.snapshot(for: saved)
                    }
                } else if job.stickerFile == nil {
                    _ = ThumbStore.make(from: originalPhoto, of: oldPhoto, sizes: sizes)
                }
            }

            var newSticker: String?
            var stickerThumbs: [Int: UIImage] = [:]
            var stickerSnap: PhotoStore.CacheSnapshot?
            if let oldSticker = job.stickerFile, let rawPNG = job.stickerPNG {
                let smallSticker: Data?
                if let cached = compactedStickers[job.stickerGroup] {
                    smallSticker = cached
                } else if let made = PhotoStore.compactSticker(rawPNG) {
                    compactedStickers[job.stickerGroup] = made
                    smallSticker = made
                } else {
                    smallSticker = nil
                }
                if let smallSticker, let saved = PhotoStore.save(smallSticker, ext: "heic") {
                    newSticker = saved
                    stickerThumbs = ThumbStore.make(from: smallSticker, of: saved, sizes: sizes)
                    stickerSnap = PhotoStore.snapshot(for: saved)
                } else {
                    _ = ThumbStore.make(from: rawPNG, of: oldSticker, sizes: sizes)
                }
            }

            return CompactionResult(
                index: job.index,
                oldPhoto: job.photoFile,
                newPhoto: newPhoto,
                photoThumbs: photoThumbs,
                photoSnap: photoSnap,
                oldSticker: job.stickerFile,
                newSticker: newSticker,
                stickerThumbs: stickerThumbs,
                stickerSnap: stickerSnap
            )
        }
    }

    private func kicker(isNewVehicle: Bool, isNewModel: Bool, modelOwned: Int, added: Int, existing: OwnedVehicle?) -> String {
        guard let model, draft.number != nil else {
            let choices = choices
            guard let n = draft.number, !choices.isEmpty else { return String(localized: "NUMBER NEEDED") }
            return Set(choices.map(\.kind)).count > 1 ? String(localized: "\(String(n)) IS ON A BUS AND A TRAM")
                : String(localized: "\(choices.count) MODELS SHARE \(String(n))")
        }
        if !landed { return String(localized: "CUTTING IT OUT…") }
        if !isNewVehicle { return String(localized: "SEEN AGAIN · SIGHTING #\((existing?.timesSeen ?? 0) + 1)") }
        // Both cars of a coupled tram are new.
        if added == 2 {
            let first = Ordinal.string(modelOwned + 1), second = Ordinal.string(modelOwned + 2)
            return isNewModel ? String(localized: "NEW SPECIES · YOUR \(first) & \(second)")
                : String(localized: "TWO NEW CARS · YOUR \(first) & \(second)")
        }
        if isNewModel { return String(localized: "NEW SPECIES · YOUR \(Ordinal.string(1))") }
        let nth = Ordinal.string(modelOwned + added)
        return model.kind == .tram ? String(localized: "NEW TRAM · YOUR \(nth)") : String(localized: "NEW BUS · YOUR \(nth)")
    }
}

/// Pre-decoded thumbnails prepared during `stick()`'s flight.
private struct PrewarmedThumbs: Sendable {
    let sticker: [Int: UIImage]
    let photo: [Int: UIImage]
    let also: [Int: [Int: UIImage]]

    static let sizes = [ThumbStore.logRow, ThumbStore.indexRow, ThumbStore.page]
}

/// Isolated from `RevealView.body` so 60 Hz hold progress updates don't re-run the whole reveal.
private struct HoldToStickButton: View {
    var title: LocalizedStringKey = "Hold to stick it in the book"
    let landed: Bool
    let stuck: Bool
    let sticking: Bool
    let holdDuration: Double
    @Binding var holding: Bool
    let onShortCancel: () -> Void
    let onStick: () -> Void

    @State private var holdProgress = 0.0
    @State private var completed = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.yellow)
            GeometryReader { geo in
                Rectangle()
                    .fill(.white.opacity(0.45))
                    .frame(width: geo.size.width * holdProgress)
            }
            Text(holding ? "Keep holding…" : title)
                .font(TaborFont.grotesk(16, 700))
                .em(-0.01, size: 16)
                .foregroundStyle(Palette.bg)
                .frame(maxWidth: .infinity)
                .contentTransition(.opacity)
        }
        .frame(height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .scaleEffect(holding ? 0.97 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: holding)
        .opacity(landed ? 1 : 0.4)
        .allowsHitTesting(landed)
        .onLongPressGesture(minimumDuration: holdDuration, maximumDistance: 40) {
            completed = true
            holdTask?.cancel()
            holdTask = nil
            holdProgress = 1
            holding = false
            onStick()
        } onPressingChanged: { down in
            if down {
                beginHold()
            } else if !completed && !stuck && !sticking {
                cancelHold()
            }
        }
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Stick it in the book")
        .accessibilityAction { onStick() }
    }

    private func beginHold() {
        completed = false
        holding = true
        Haptics.shared.beginHold()
        let start = Date()
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            while !Task.isCancelled, holding, !sticking, !completed {
                let p = min(Date().timeIntervalSince(start) / holdDuration, 1)
                holdProgress = p
                Haptics.shared.updateHold(progress: p)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        holding = false
        Haptics.shared.endHold()
        if holdProgress < 0.35 { onShortCancel() }
        // No spring: its overshoot past 0 gave the fill a negative width, drawn as a pill
        // outside the button's rounded clip.
        withAnimation(.easeOut(duration: 0.25)) { holdProgress = 0 }
    }
}

/// A one-shot burst of tier-coloured sparks from behind the sticker.
struct SparkleBurst: View {
    let color: Color
    /// Sparks in turn from these instead (an event wrap's foil).
    var colors: [Color]? = nil
    /// 1 for the reveal sticker; smaller for badge medals.
    var reach: CGFloat = 1
    @State private var go = false
    private let sparks: [(angle: Double, dist: CGFloat, size: CGFloat, delay: Double)] = (0..<22).map { i in
        (Double(i) / 22 * 360 + .random(in: -8...8), .random(in: 150...240), .random(in: 3...8), .random(in: 0...0.08))
    }

    var body: some View {
        ZStack {
            ForEach(Array(sparks.enumerated()), id: \.offset) { i, s in
                Circle()
                    .fill(colors.map { $0[i % $0.count] } ?? (s.size > 5 ? color : .white))
                    .frame(width: s.size, height: s.size)
                    .offset(x: go ? cos(s.angle * .pi / 180) * s.dist * reach : 0,
                            y: go ? sin(s.angle * .pi / 180) * s.dist * 0.7 * reach : 0)
                    .opacity(go ? 0 : 1)
                    .scaleEffect(go ? 0.3 : 1)
                    .animation(.easeOut(duration: 0.8).delay(s.delay), value: go)
            }
        }
        .allowsHitTesting(false)
        .onAppear { go = true }
    }
}

/// A count's noun without the count ("days" under a big "5"). String catalogs insist a
/// plural variant shows its number, so the form (Polish has three) is picked here.
enum PluralCaption {
    private static func form(_ n: Int) -> String {
        guard n != 1 else { return "one" }
        let ones = n % 10, tens = n % 100
        return (2...4).contains(ones) && !(12...14).contains(tens) ? "few" : "many"
    }

    static func days(_ n: Int) -> String {
        switch form(n) {
        case "one": String(localized: "caption.days.one", defaultValue: "day")
        case "few": String(localized: "caption.days.few", defaultValue: "days")
        default: String(localized: "caption.days.many", defaultValue: "days")
        }
    }

    static func vehicles(_ n: Int) -> String {
        switch form(n) {
        case "one": String(localized: "caption.vehicles.one", defaultValue: "vehicle")
        case "few": String(localized: "caption.vehicles.few", defaultValue: "vehicles")
        default: String(localized: "caption.vehicles.many", defaultValue: "vehicles")
        }
    }

    static func newModels(_ n: Int) -> String {
        switch form(n) {
        case "one": String(localized: "caption.newModels.one", defaultValue: "new species")
        case "few": String(localized: "caption.newModels.few", defaultValue: "new species")
        default: String(localized: "caption.newModels.many", defaultValue: "new species")
        }
    }
}
