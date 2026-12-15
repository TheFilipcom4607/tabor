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
    @Environment(Router.self) private var router
    /// Measured here: a full-screen cover is laid out on its own.
    @State private var wide = false
    @State private var tall = false

    /// Photo shown, waiting for the cut-out / build-up.
    @State private var developing = true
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
    @State private var holdProgress = 0.0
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
    /// Other vehicles' stickers, cut as soon as they're offered, by number. A number that
    /// turns out to be painted on the caught vehicle is in `misreads` instead.
    @State private var alsoStickers: [Int: Data] = [:]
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

    private let catalog = Fleet.catalog
    private let holdDuration = 0.55

    private static let shotDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = .app
        f.setLocalizedDateFormatFromTemplate("dMMM")
        return f
    }()

    private static let shotYear: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy"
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
                 size: 12, spacing: 0.16, color: accent)
            Text(model.map { m in number.map(m.name(of:)) ?? m.name } ?? (number == nil ? String(localized: "What did you catch?")
                : choices.isEmpty ? String(localized: "Which model is it?") : String(localized: "Which one is it?")))
                .font(TaborFont.grotesk(30, 700))
                .em(-0.03, size: 30)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let line = draft.line?.nonEmpty {
                Mono("LINE \(line.uppercased())", size: 11, weight: 600, spacing: 0.12, color: Palette.sub)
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
                HStack(spacing: 10) {
                    let seen = (existing?.timesSeen ?? 0) + 1
                    // YOUR 12th of 60 for a new vehicle, YOUR 3rd sighting for one you have:
                    // its own "YOUR", since Polish says TWÓJ 12. but TWOJA 3. obserwacja.
                    StatTile(label: isNewVehicle ? String(localized: "YOUR", comment: "Reveal tile: your Nth of this model")
                                 : String(localized: "reveal.your.sighting", defaultValue: "YOUR",
                                          comment: "Reveal tile: your Nth sighting of this vehicle"),
                             value: Ordinal.string(isNewVehicle ? modelOwned + added : seen),
                             valueColor: Palette.yellow,
                             caption: !isNewVehicle ? String(localized: "caption.sighting", defaultValue: "sighting")
                                 : countsHere ? String(localized: "of \(model.progressFleet)")
                                 : String(localized: "of \(model.retired.count) retired"))
                    let modelCount = countsHere ? modelOwned + added : stats.progress(model: model)
                    StatTile(label: String(localized: "MODEL"), value: isNewModel ? String(localized: "NEW", comment: "Reveal tile: a model new to you") : "\(modelCount)",
                             valueColor: isNewModel ? Palette.green : Palette.ink,
                             caption: isNewModel ? String(localized: "species") : String(localized: "of \(model.progressFleet)"))
                    if Calendar.current.isDateInToday(draft.date) {
                        let streak = draft.book.streak
                        StatTile(label: String(localized: "STREAK"), value: "\(streak)",
                                 caption: PluralCaption.days(streak))
                    } else {
                        // Imported shot from another day: it doesn't touch today's streak.
                        StatTile(label: String(localized: "SHOT", comment: "Reveal tile: the date an imported photo was taken"), value: Self.shotDate.string(from: draft.date).uppercased(),
                                 valueSize: 18, caption: Self.shotYear.string(from: draft.date))
                    }
                }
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
                        ScrollView(.horizontal, showsIndicators: false) { chips }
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
                    .font(TaborFont.grotesk(13))
                    .foregroundStyle(Palette.greenInk)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 13)
                    .padding(.horizontal, 15)
                    .background(Palette.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.green.opacity(0.28)))
                    .padding(.top, 14)
                    .padding(.horizontal, 26)
                    .opacity(landed ? 1 : 0)
                    .offset(y: landed ? 0 : 18)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.18), value: landed)
            }
        }
        let actions = VStack(spacing: 10) {
            if ready, let step {
                bigButton(step.index + 1 == step.count ? "Stick it in and finish" : "Stick it in, next one") {
                    Task { await stick() }
                }
                .opacity(landed ? 1 : 0.4)
                .allowsHitTesting(landed)
            } else if ready {
                holdButton
            } else if !choices.isEmpty {
                ForEach(choices) { choiceButton($0) }
            } else {
                bigButton(number == nil ? "Type the number" : "Pick the model") { editing = true }
            }
            HStack(spacing: 10) {
                Button {
                    editing = true
                } label: {
                    secondaryLabel(ready ? String(localized: "WRONG NUMBER?") : String(localized: "EDIT DETAILS"))
                }
                .buttonStyle(.plain)
                if number == nil, landed {
                    Button {
                        Haptics.shared.tick()
                        cropping = true
                    } label: {
                        secondaryLabel(String(localized: "CROP"))
                            .opacity(rereading ? 0.5 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(rereading)
                    .transition(.opacity)
                }
                // Only when the photo had something else worth cutting.
                if ready, landed, stickerImage != nil, cut?.canRecut == true {
                    Button(action: recut) {
                        secondaryLabel(String(localized: "WRONG CUTOUT?"))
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
            RadialGradient(colors: [accent.opacity(0.08 + 0.34 * charge), .clear],
                           center: wide ? .init(x: 0.3, y: 0.5) : .init(x: 0.5, y: 0.34), startRadius: 10, endRadius: 340)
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
                        HStack(spacing: 6) {
                            Image(systemName: "crop").font(.system(size: 12, weight: .semibold))
                            Mono("CROP", size: 12)
                        }
                        .foregroundStyle(Palette.dim)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 22)
                        .contentShape(Rectangle())
                        .opacity(rereading ? 0.4 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(rereading || sticking)
                    Spacer()
                    if let step {
                        Mono("\(step.index + 1) / \(step.count)" as String, size: 12, color: Palette.faint)
                        Spacer()
                    }
                    Button {
                        draft.geotag?.cancel()
                        draft.debug?.log(step == nil ? "retake" : "skip", number: draft.number, modelId: draft.modelId)
                        if let step { step.done(nil) } else { dismiss() }
                    } label: {
                        Mono(step != nil ? "SKIP" : draft.fromCamera ? "RETAKE" : "CANCEL", size: 12)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                // The bigger target overlaps the space around the row, not the layout.
                .padding(.top, -2)
                .padding(.bottom, -12)

                if wide {
                    // An opened foldable: the sticker big on the left, what it is and what to do
                    // with it in a phone's column on the right.
                    HStack(spacing: 0) {
                        VStack(spacing: 22) {
                            stage(number: number, model: model, tier: tier, isNew: isNewVehicle && ready, foil: wrap != nil)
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
                    header
                    // Upright or half folded there's height to spare: a bigger sticker.
                    stage(number: number, model: model, tier: tier, isNew: isNewVehicle && ready, foil: wrap != nil)
                        .scaleEffect(tall ? 1.3 : 1)
                        .frame(maxWidth: .infinity)
                        .frame(height: tall ? 340 : 250)
                        .padding(.top, 12)
                    shotStrip
                        .frame(maxWidth: .infinity)
                        .padding(.top, 6)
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
            CropSheet(photo: draft.photo, preview: draft.preview) { region in
                cropping = false
                Task { await readCrop(region) }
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
            placed = await tag.value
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

    /// Crops the photo to `region` (0–1 of the upright photo), reads and cuts it again, and
    /// replays the reveal with what that found.
    private func readCrop(_ region: CGRect) async {
        guard !rereading else { return }
        rereading = true
        defer { rereading = false }
        let photo = draft.photo
        guard let cropped = await Task.detached(priority: .userInitiated, operation: {
            PhotoStore.crop(photo, region: region)
        }).value else { return Haptics.shared.nope() }
        draft.debug?.log("crop", note: "\(DebugRecord.describe(region))")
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
        // What you'd already fixed by hand stays: the crop only fills in what's still missing.
        var next = fresh
        next.partner = nil
        next.line = draft.line ?? fresh.line
        if draft.modelPickedByHand || (draft.number != nil && fresh.number == nil) {
            next.number = draft.number
            next.modelId = draft.modelId
            next.choices = draft.choices
            next.modelPickedByHand = draft.modelPickedByHand
        }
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
                .padding(.vertical, 10)
                .padding(.leading, 14)
                .padding(.trailing, partner == nil ? 14 : 6)
                .contentShape(Rectangle())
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
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove the second car")
            }
        }
        .overlay(Capsule().strokeBorder(partner == nil ? Palette.yellow.opacity(0.6) : Color.white.opacity(0.14),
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
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background { if on { Foil(animated: true).clipShape(Capsule()) } }
            .contentShape(Rectangle())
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
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.yellow.opacity(0.35)))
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
                // Its sticker says which vehicle in the photo this is.
                if let png = alsoStickers[v.number], let img = UIImage(data: png) {
                    Image(uiImage: img).resizable().scaledToFit().frame(width: 30, height: 20)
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
            .padding(.vertical, alsoStickers[v.number] == nil ? 10 : 6)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(Capsule().strokeBorder(added ? Color.white.opacity(0.14) : Palette.yellow.opacity(0.6),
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
                let other = await Task.detached(priority: .userInitiated) { () -> StickerCut.Other in
                    guard let main = await task.value else { return .none }
                    return StickerCut.other(main.lift, numberBox: box, avoiding: avoid ?? main.label)
                }.value
                // The number was fixed meanwhile: this was judged against the old one.
                guard draft.number == caught else { return }
                switch other {
                case .sticker(let png):
                    withAnimation(.snappy) { alsoStickers[n] = png }
                case .sameObject where AlsoInShot.couldBeMisread(n, of: caught):
                    withAnimation(.snappy) {
                        misreads.insert(n)
                        draft.alsoAdded.removeAll { $0 == n }
                    }
                default:
                    break
                }
                draft.debug?.log("also-in-shot", number: n, modelId: draft.alsoInShot.first { $0.number == n }?.model.id,
                                 note: "\(other)")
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
                KindTag(kind: m.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.number.map(m.name(of:)) ?? m.name).font(TaborFont.grotesk(17, 700)).lineLimit(1).minimumScaleFactor(0.8)
                    // Years first: on a narrow phone it's "TRAMWAJE WARSZAWSKIE" that should get cut.
                    Mono([m.yearsDisplay, m.operators.first?.uppercased()].compactMap { $0 }.joined(separator: " · "),
                         size: 10, color: Palette.sub)
                        .lineLimit(1)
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
        Mono(text, size: 12.5, color: Palette.sub)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(14)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.14)))
            // A plain button only takes taps on what's drawn: make the whole box count.
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The lifter found more than one object and kept the wrong one: cut the next instead.
    private func recut() {
        guard let current = cut, !recutting else { return }
        recutting = true
        Haptics.shared.tick()
        Task {
            let next = await Task.detached(priority: .userInitiated) { current.next() }.value
            recutting = false
            guard let next else { return Haptics.shared.nope() }
            recuts += 1
            let n = recuts
            draft.debug?.update { $0.sticker?.recuts = n }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                cut = next
                stickerPNG = next.png
                stickerImage = UIImage(data: next.png)
            }
        }
    }

    // MARK: - Stage

    /// Photo while developing, die-cut sticker once landed.
    @ViewBuilder
    private func stage(number: Int?, model: VehicleModel?, tier: Tier, isNew: Bool, foil: Bool) -> some View {
        let batch = number.flatMap { model?.batch(containing: $0) }
        ZStack {
            // 1. The raw photo, washed out and pulsing while the cut-out is made.
            //    If no subject could be lifted, the photo card itself becomes the sticker.
            if !landed || stickerImage == nil {
                VStack(spacing: 10) {
                    photoCard
                        .background {
                            if landed && foil {
                                Foil(animated: true).clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                                    .padding(-3)
                            }
                        }
                    if landed { stickerCaption(number: number, model: model, tier: tier, batch: batch) }
                }
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }

            // 2. The sticker.
            if landed, let img = stickerImage {
                VStack(spacing: 10) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 330, maxHeight: 170)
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
                    stickerCaption(number: number, model: model, tier: tier, batch: batch)
                }
                // A re-cut or another shot slaps down like the first one did.
                .id("\(shown)/\(cut?.index ?? 0)")
                .transition(.asymmetric(insertion: .scale(scale: 1.35).combined(with: .opacity), removal: .opacity))
            }
        }
        .overlay { if sparkle { SparkleBurst(color: tier == .common ? Palette.yellow : tier.color) } }
        // The wrap's own: foil-coloured, again whenever the chip adds it.
        .overlay { if foilBurst > 0 { SparkleBurst(color: Palette.foilInk, colors: Palette.foil, reach: 1.15).id(foilBurst) } }
        .rotation3DEffect(.degrees(Double(tilt.width) / 8), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(Double(-tilt.height) / 8), axis: (x: 1, y: 0, z: 0))
        .rotationEffect(.degrees(sticking ? 0 : -2.2 + (nudge ? 3 : 0)))
        .scaleEffect(sticking ? 0.18 : (holding ? 1 - 0.06 * holdProgress : 1))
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
                    .buttonStyle(.plain)
                    .disabled(switchingShot || sticking)
                    .accessibilityLabel(String(localized: "Shot \(i + 1) of \(shots.count)",
                                               comment: "A burst card's thumbnail of one of the vehicle's shots"))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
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
        draft.photo = other.photo
        draft.preview = other.preview
        draft.sticker = other.sticker
        draft.photoNumbers = other.photoNumbers
        draft.photoRead = other.photoRead
        draft.debug = other.debug
        draft.date = other.date
        draft.nearby = other.nearby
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
        Task {
            let made = await other.sticker?.value
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                cut = made
                stickerPNG = made?.png
                stickerImage = made.flatMap { UIImage(data: $0.png) }
            }
            switchingShot = false
            await checkWrap(sticker: made?.png)
            await loadReads()
        }
    }

    private var photoCard: some View {
        Group {
            if let img = draft.preview {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Palette.photoWell
            }
        }
        .frame(width: 286, height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // A tall imported photo would otherwise take taps outside the card.
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(developing ? 0.45 * (1 - charge) + 0.12 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 14)
        .blur(radius: developing ? 3 * (1 - charge) : 0)
        .phaseAnimator([1.0, 0.97]) { v, s in v.scaleEffect(developing ? s : 1) } animation: { _ in .easeInOut(duration: 0.7) }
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

    private func stickerCaption(number: Int?, model: VehicleModel?, tier: Tier, batch: Batch?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(number.map(FleetNumber.label) ?? "????")
                .font(TaborFont.mono(30, 700))
                .em(0.02, size: 30)
                .foregroundStyle(Palette.stickerInk)
                .padding(.vertical, 2)
                .padding(.horizontal, 10)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .rotationEffect(.degrees(-2))
                .shadow(color: .black.opacity(0.4), radius: 4, y: 3)
            VStack(alignment: .leading, spacing: 4) {
                Mono([batch?.placeDisplay.nonEmpty, batch?.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
                     .nonEmpty ?? model?.kind.name ?? missingCaption(number: number), size: 10.5, spacing: 0.12, color: Palette.sub)
                    .lineLimit(1)
                if let model { TierPill(tier: tier, fleet: model.fleet, solid: false) }
            }
        }
    }

    /// Under the number tag while there's no model: a number read but shared, or not listed,
    /// isn't "not read".
    private func missingCaption(number: Int?) -> String {
        guard number != nil else { return String(localized: "NUMBER NOT READ") }
        return choices.isEmpty ? String(localized: "NOT IN THE DATABASE") : String(localized: "PICK ONE BELOW")
    }

    // MARK: - Hold to stick

    private var holdButton: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.yellow)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white.opacity(0.45))
                    .frame(width: geo.size.width * holdProgress)
            }
            Text(holding ? "Keep holding…" : "Hold to stick it in the book")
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
            Task { await stick() }
        } onPressingChanged: { down in
            if down { beginHold() } else if !sticking { cancelHold() }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Stick it in the book")
        .accessibilityAction { Task { await stick() } }
    }

    private func bigButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(TaborFont.grotesk(16, 700))
                .frame(maxWidth: .infinity)
                .padding(17)
                .foregroundStyle(Palette.bg)
                .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(StickerPressStyle())
    }

    private func beginHold() {
        holding = true
        Haptics.shared.beginHold()
        let start = Date()
        Task { @MainActor in
            while holding, !sticking {
                let p = min(Date().timeIntervalSince(start) / holdDuration, 1)
                holdProgress = p
                Haptics.shared.updateHold(progress: p)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func cancelHold() {
        holding = false
        Haptics.shared.endHold()
        // A quick tap: teach the gesture with a wobble instead of doing nothing.
        if holdProgress < 0.35 {
            Haptics.shared.nope()
            withAnimation(.spring(response: 0.2, dampingFraction: 0.3)) { nudge = true }
            Task {
                try? await Task.sleep(for: .milliseconds(160))
                withAnimation(.spring(response: 0.3, dampingFraction: 0.4)) { nudge = false }
            }
        }
        withAnimation(.spring(response: 0.35)) { holdProgress = 0 }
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
            guard run == revealRun else { return }
            cut = made
            stickerPNG = made?.png
            stickerImage = made.flatMap { UIImage(data: $0.png) }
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
        if wrapped { Haptics.shared.wrapReveal() } else { Haptics.shared.reveal(tier: model.tier, isNewModel: isNewModel) }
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
        guard let model, let number = draft.number, !sticking, !stuck else { return }
        stuck = true
        holding = false
        Haptics.shared.endHold()
        Haptics.shared.stick()
        holdProgress = 1

        let ownedBefore = Set(draft.book.stats.owned(modelId: model.id).map(\.number))
        let partner = secondCar(model: model, number: number)
        let cars = [number] + (partner.flatMap { $0.model.id == model.id ? [$0.number] : nil } ?? [])
        // Peel: lift and straighten.
        withAnimation(.easeOut(duration: 0.2)) { tilt = .zero }
        try? await Task.sleep(for: .milliseconds(240))
        // Slap: fly down into the book. Saving wakes every screen that shows the book, so it
        // waits until the flight is over: on a busy phone that work made it crawl at 2 fps.
        HangLog.mark("stick")
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { sticking = true }
        try? await Task.sleep(for: .milliseconds(480))
        save(model: model, number: number)

        let owned = ownedBefore.union(cars)
        // As the badges count: what's in service, plus the retired ones you have.
        let batchDone = cars.contains { car in
            model.batch(containing: car).map { model.needed($0.numbers, mine: owned).allSatisfy(owned.contains) } ?? false
        }
        let firstTime = !ownedBefore.isSuperset(of: cars)
        if let step {
            step.done(draft)
        } else {
            router.openModel(model.id, landing: number)
            dismiss()
        }
        if firstTime, batchDone || model.needed(model.numbers, mine: owned).allSatisfy(owned.contains) {
            try? await Task.sleep(for: .milliseconds(450))
            Haptics.shared.completed()
        }
    }

    private func save(model: VehicleModel, number: Int) {
        HangLog.mark("save")
        let line = draft.line?.trimmingCharacters(in: .whitespaces).nonEmpty
        let ext = PhotoStore.fileExtension(of: draft.photo)
        let s = Sighting(number: number, modelId: model.id, date: draft.date, line: line,
                         photoFile: PhotoStore.save(draft.photo, ext: ext),
                         stickerFile: stickerPNG.flatMap { PhotoStore.save($0, ext: "png") })
        s.wrap = draft.wrap?.id
        context.insert(s)
        draft.debug?.log("stuck", number: number, modelId: model.id, line: s.line, note: s.wrap)
        // A coupled tram's other car: a catch of its own, with its own copies of the files so
        // deleting either car leaves the other whole. The model you shot, or for a trailer and
        // its motor car the tram model that pairs (never `catalog.match`: its number may be a
        // bus's too), and a millisecond earlier so lists keep the shot car on top.
        var cars = [s]
        if let (p, pModel) = secondCar(model: model, number: number) {
            let second = Sighting(number: p, modelId: pModel.id, date: draft.date.addingTimeInterval(-0.001), line: line,
                                  photoFile: PhotoStore.save(draft.photo, ext: ext),
                                  stickerFile: stickerPNG.flatMap { PhotoStore.save($0, ext: "png") })
            second.pairedWith = number
            context.insert(second)
            cars.append(second)
            let source = draft.partnerSuggestions.first { $0.number == p }?.source.rawValue ?? "typed"
            draft.debug?.log("partner", number: p, modelId: pModel.id, line: line, note: source)
        }
        // The caught vehicle (and its second car) share the sticker; other vehicles in the shot
        // have their own, or none.
        let shot = cars
        // Other vehicles in the shot: catches of their own, each with its own copy of the photo,
        // and a moment earlier still so the one you shot stays on top.
        for (i, n) in draft.alsoAdded.enumerated() {
            guard let v = draft.alsoInShot.first(where: { $0.number == n }), !misreads.contains(n) else { continue }
            let vLine = draft.fromCamera
                ? LiveHints.line(for: n, kind: v.model.kind, snapshot: LiveFleetService.shared.snapshot,
                                 at: draft.date, model: v.model, nearby: draft.nearby, catalog: catalog)
                : nil
            let other = Sighting(number: n, modelId: v.model.id, date: draft.date.addingTimeInterval(-0.002 - 0.001 * Double(i)),
                                 line: vLine, photoFile: PhotoStore.save(draft.photo, ext: ext),
                                 stickerFile: alsoStickers[n].flatMap { PhotoStore.save($0, ext: "png") })
            context.insert(other)
            cars.append(other)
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
        // Shrinking a full-size shot takes a moment, and so does re-encoding the sticker (as cut,
        // PNG, for now): both off the main thread, then each sighting points at its own small
        // copies (HEIC, so new names), the book is saved once for the two, and the big ones go.
        let files = cars.map(\.photoFile)
        let tempPhotos = files.compactMap { $0 }
        let tempStickers = cars.compactMap(\.stickerFile).filter { $0.hasSuffix(".png") }
        let tempFiles = tempPhotos + tempStickers
        MediaSync.shared.beginCompaction(tempFiles)
        let original = draft.photo
        Task { @MainActor in
            defer {
                MediaSync.shared.endCompaction(tempFiles)
                MediaSync.shared.reconcile()
            }
            let shrinking = files.contains { $0 != nil }
                ? Task.detached(priority: .utility) { PhotoStore.compact(original) } : nil
            let stickers = await TaborStore.StickerCopies(of: cars)
            let small = await shrinking?.value
            await BookQuiet.pass()
            stickers?.skipped.forEach(MediaSync.shared.markUncompactable)
            var replaced = stickers?.swap() ?? []
            if let small {
                for (car, file) in zip(cars, files) {
                    // Deleted (or edited) meanwhile: leave it be.
                    guard let file, !car.isDeleted, car.modelContext != nil, car.photoFile == file,
                          let smallFile = PhotoStore.save(small, ext: "heic") else { continue }
                    car.photoFile = smallFile
                    replaced.append(file)
                }
            } else {
                for (car, file) in zip(cars, files) {
                    guard let file, !car.isDeleted, car.modelContext != nil, car.photoFile == file else { continue }
                    MediaSync.shared.markUncompactable(file)
                }
            }
            guard !replaced.isEmpty else { return }
            do {
                try context.save()
                replaced.forEach(PhotoStore.delete)
            } catch {}
        }
        // After the reveal, never during it: the Photos permission prompt may appear here.
        if draft.fromCamera, saveToGallery {
            let data = draft.photo
            Task.detached { await PhotoStore.saveToGallery(data) }
        }
        // Subject lifting can outlast the reveal's 2.5 s cap (first run loads the model);
        // attach the sticker whenever it's ready instead of losing it.
        if s.stickerFile == nil, let stickerTask = draft.sticker {
            Task { @MainActor in
                guard let png = await stickerTask.value?.png else { return }
                let small = await Task.detached(priority: .utility) { PhotoStore.compactSticker(png) }.value
                await BookQuiet.pass()
                var changed = false
                for car in shot where car.stickerFile == nil && !car.isDeleted && car.modelContext != nil {
                    if let small, let name = PhotoStore.save(small, ext: "heic") {
                        car.stickerFile = name
                        changed = true
                    } else if let name = PhotoStore.save(png, ext: "png") {
                        car.stickerFile = name
                        MediaSync.shared.markUncompactable(name)
                        changed = true
                    }
                }
                guard changed else { return }
                try? context.save()
                MediaSync.shared.reconcile()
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
