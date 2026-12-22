import SwiftData
import SwiftUI

// MARK: - Medal look

extension Medal {
    /// Light to dark, for the rim and face gradients.
    var colors: [Color] {
        switch self {
        case .none: [Color(hex: 0x2A2E34), Color(hex: 0x1B1E23)]
        case .bronze: [Color(hex: 0xF0B27A), Color(hex: 0x8E5327)]
        case .silver: [Color(hex: 0xF4F6F9), Color(hex: 0x87909B)]
        case .gold: [Color(hex: 0xFFE68A), Color(hex: 0xC99700)]
        case .platinum: [Color(hex: 0xEFFCFF), Color(hex: 0x86D6EE), Color(hex: 0xC3B2FF)]
        }
    }

    var glow: Color { colors.count > 1 ? colors[1] : .clear }

    /// For text on the dark background: the glow alone is too dark for bronze (brown on black).
    var ink: Color { colors.count > 1 ? colors[0].mix(with: colors[1], by: 0.55) : Palette.dim }

    var name: String {
        switch self {
        case .none: ""
        case .bronze: String(localized: "BRONZE", comment: "Badge medal")
        case .silver: String(localized: "SILVER", comment: "Badge medal")
        case .gold: String(localized: "medal.gold", defaultValue: "GOLD", comment: "Badge medal (the tier GOLD is a separate key)")
        case .platinum: String(localized: "PLATINUM", comment: "Badge medal")
        }
    }
}

extension Achievement {
    /// "LEVEL 2 OF 4 · SILVER", or EARNED, SECRET or LOCKED. On the sheet and the share card.
    var kicker: String {
        if earned {
            return tiered ? String(localized: "LEVEL \(level) OF \(levels) · \(medal.name)") : String(localized: "EARNED")
        }
        return secret ? String(localized: "SECRET") : String(localized: "LOCKED")
    }
}

/// A struck coin: bright metal rim, a recessed face and an embossed symbol, with a sheen
/// that sweeps across when earned. Locked ones are a dark disc with a progress ring.
/// Wrap it in `SpinningCoin` to give it thickness.
struct Medallion: View {
    let badge: Achievement
    var size: CGFloat = 64
    var showsProgress = true
    /// No sheen: a share card is drawn to an image, which can't hold the sheen's layer.
    var still = false
    /// One of the shelf's: they shine together, now and then.
    var inWave = false

    private var revealed: Bool { !badge.secret || badge.earned }

    var body: some View {
        Group {
            if badge.earned { earned } else { locked }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var earned: some View {
        let colors = badge.medal.colors
        let light = colors[0], dark = colors[colors.count - 1]
        let rim = size * 0.1
        return ZStack {
            // Rim: light catches the top-left, falls off to the bottom-right.
            Circle().fill(LinearGradient(colors: [light, dark], startPoint: .topLeading, endPoint: .bottomTrailing))
            // Face sits below the rim, so it's lit the other way round.
            Circle()
                .fill(LinearGradient(colors: [dark, light], startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(rim)
            Circle()
                .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom).opacity(0.85))
                .padding(rim + size * 0.02)
            glyph(color: dark.mix(with: .black, by: 0.55))
                .shadow(color: light.opacity(0.9), radius: 0, x: -0.6, y: -0.6)
                .shadow(color: .black.opacity(0.35), radius: 0, x: 0.8, y: 0.8)
            if !still { MedalSheen(inWave: inWave).blendMode(.overlay) }
        }
        .mask(Circle())
    }

    private var locked: some View {
        ZStack {
            Circle().fill(Palette.card)
            if badge.secret {
                Circle()
                    .inset(by: size * 0.03)
                    .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [3, 4]))
                    .foregroundStyle(Palette.ghost)
            } else if showsProgress {
                Circle()
                    .inset(by: size * 0.035)
                    .stroke(Palette.track, lineWidth: size * 0.05)
                Circle()
                    .inset(by: size * 0.035)
                    .trim(from: 0, to: badge.fraction)
                    .stroke(Palette.yellow, style: StrokeStyle(lineWidth: size * 0.05, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            glyph(color: revealed ? Palette.dim : Palette.ghost)
        }
    }

    private func glyph(color: Color) -> some View {
        Image(systemName: revealed ? badge.symbol : "questionmark")
            .font(.system(size: size * (revealed ? 0.36 : 0.4), weight: .bold))
            .foregroundStyle(color)
    }
}

/// A band of light crossing the medal. A Core Animation layer the system moves, not a
/// `TimelineView`: nine of those were all of ME's CPU (7–9%). The shelf's medals shine in one
/// wave as ME opens and every 10 s after: each on its own beat, one was always mid-sweep, and
/// drawing that cost five times what HUNT's live map did.
struct MedalSheen: UIViewRepresentable {
    var inWave = false
    @Environment(\.tabActive) private var tabActive
    @Environment(\.stillDecorations) private var still

    func makeUIView(context: Context) -> SheenView { SheenView(inWave: inWave) }

    func updateUIView(_ view: SheenView, context: Context) {
        // Not behind another tab: ME stays alive there, and the medals went on shining.
        view.shining = tabActive && !still
    }
}

final class SheenView: UIView {
    private static let crossing = 1.9
    /// When the shelf's latest wave began, for the medals to keep together.
    private static var wave: CFTimeInterval = -.infinity

    private let inWave: Bool
    private let beat: Double
    /// When this medal shines next.
    private var due: CFTimeInterval = 0
    private let band = CAGradientLayer()
    var shining = false {
        didSet { if shining != oldValue { restart() } }
    }

    init(inWave: Bool) {
        self.inWave = inWave
        beat = inWave ? 10 : 5.5
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        band.colors = [UIColor.white.withAlphaComponent(0).cgColor, UIColor.white.withAlphaComponent(0.7).cgColor,
                       UIColor.white.withAlphaComponent(0).cgColor]
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.transform = CATransform3DMakeRotation(22 * .pi / 180, 0, 0, 1)
        layer.addSublayer(band)
        // The system drops a layer's animations when the app leaves the screen.
        NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: bounds.width * 0.45, height: bounds.height * 1.8)
        guard band.bounds.size != size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.bounds.size = size
        band.position = CGPoint(x: restX, y: bounds.midY)
        CATransaction.commit()
        restart()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    /// Off the medal's right edge, where the band waits between sweeps.
    private var restX: CGFloat { bounds.width * 1.425 }

    @objc private func restart() {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        band.removeAnimation(forKey: "sweep")
        guard shining, window != nil, bounds.width > 0 else { return }
        let now = CACurrentMediaTime()
        if inWave {
            // No wave lately: ME just opened, and this medal starts one. A medal scrolled in
            // later waits for the next.
            if now - Self.wave > beat { Self.wave = now + 0.5 }
            due = Self.wave > now ? Self.wave : Self.wave + beat
        } else {
            due = now + 0.5
        }
        perform(#selector(shine), with: nil, afterDelay: due - now)
    }

    /// One sweep, and the next one booked: with nothing moving in between, nothing is drawn.
    @objc private func shine() {
        guard shining, let window else { return }
        if inWave { Self.wave = due }
        due += beat
        perform(#selector(shine), with: nil, afterDelay: max(due - CACurrentMediaTime(), 0))
        let place = convert(bounds, to: window)
        guard place.intersects(window.bounds) else { return }
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -bounds.width * 0.475
        sweep.toValue = restX
        sweep.duration = Self.crossing
        // Top left first.
        let along = inWave ? (place.midX / window.bounds.width + place.midY / window.bounds.height) / 2 : 0
        sweep.beginTime = band.convertTime(CACurrentMediaTime(), from: nil) + along * 1.2
        // A slow soft band doesn't need a 120 Hz screen's full rate.
        sweep.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        band.add(sweep, forKey: "sweep")
    }
}

/// One pip per level, filled in the medal colour reached.
struct LevelPips: View {
    let badge: Achievement

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<badge.levels, id: \.self) { i in
                Circle()
                    .fill(i < badge.level ? Achievement.medal(level: i + 1, of: badge.levels).colors[1] : Palette.track)
                    .frame(width: 5, height: 5)
            }
        }
    }
}

// MARK: - Shelf on the Me screen

struct BadgeShelf: View {
    let badges: [Achievement]
    @State private var showAll = false
    @State private var selected: Achievement?
    @Environment(\.dynamicTypeSize) private var type
    private static let collapsed = 9

    var body: some View {
        // Earned first (best medals up front), then closest to done; secrets last.
        let sorted = badges.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.earned != y.earned { return x.earned }
            if x.earned { return (x.level * 10 / max(x.levels, 1), -a.offset) > (y.level * 10 / max(y.levels, 1), -b.offset) }
            if x.secret != y.secret { return !x.secret }
            if x.fraction != y.fraction { return x.fraction > y.fraction }
            return a.offset < b.offset
        }.map(\.element)
        let shown = showAll ? sorted : Array(sorted.prefix(Self.collapsed))
        let earned = badges.filter(\.earned).count

        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(String(localized: "BADGES").sentenceCased) {
                Mono("\(earned)/\(badges.count)", size: 13, weight: 600, spacing: 0, color: earned > 0 ? Palette.yellow : Palette.faint)
            }
            ProgressBar(fraction: Double(earned) / Double(max(badges.count, 1)), height: 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: type.isHuge ? 2 : 3), spacing: 16) {
                ForEach(shown) { badge in
                    Button {
                        if badge.earned { Haptics.shared.medalTick() } else { Haptics.shared.locked() }
                        selected = badge
                    } label: {
                        BadgeCell(badge: badge)
                    }
                    .buttonStyle(MedalPressStyle())
                }
            }
            if badges.count > Self.collapsed {
                Button {
                    Haptics.shared.tick()
                    withAnimation(.snappy) { showAll.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(showAll ? String(localized: "SHOW FEWER").sentenceCased
                             : String(localized: "SHOW ALL \(badges.count)").sentenceCased)
                        Image(systemName: showAll ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(Palette.yellow)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Palette.card, in: Capsule())
                    .overlay(Capsule().stroke(Palette.hairline))
                    .hitArea(top: 4, bottom: 4, sides: 0)
                }
                .buttonStyle(RowPressStyle())
            }
        }
        .sheet(item: $selected) { BadgeDetailSheet(badge: $0) }
    }
}

private struct BadgeCell: View {
    let badge: Achievement
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let revealed = !badge.secret || badge.earned
        VStack(spacing: 6) {
            Medallion(badge: badge, size: 62, inWave: true)
            if badge.tiered { LevelPips(badge: badge) } else { Color.clear.frame(height: 5) }
            Text(revealed ? badge.title : String(localized: "Secret", comment: "A secret badge's name until earned"))
                .font(TaborFont.grotesk(12, 600))
                .foregroundStyle(badge.earned ? Palette.ink : Palette.sub)
                .lineLimit(type.isBig ? 2 : 1)
                .multilineTextAlignment(type.isBig ? .center : .leading)
                .minimumScaleFactor(type.isBig ? 0.8 : 0.65)
            if !badge.maxed {
                Mono(caption, size: 10, weight: 600, spacing: 0.04, color: badge.earned ? badge.medal.ink : Palette.sub)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(revealed ? badge.title : String(localized: "Secret badge"))
        .accessibilityValue(badge.earned ? String(localized: "Earned, \(badge.medal.name.lowercased())")
            : revealed ? String(localized: "\(badge.progress) of \(badge.goal)") : String(localized: "Locked"))
    }

    private var caption: String {
        if badge.secret && !badge.earned { return "???" }
        return "\(badge.progress)/\(badge.goal)"
    }
}

/// Medals dip and wobble when pressed.
private struct MedalPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .rotationEffect(.degrees(configuration.isPressed ? -4 : 0))
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

// MARK: - Detail sheet

struct BadgeDetailSheet: View {
    @Environment(\.dynamicTypeSize) private var type
    let badge: Achievement
    @Query(sort: \Sighting.date, order: .reverse) private var sightings: [Sighting]
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var angle: Double = 0
    @State private var dragStart: Double?
    @State private var lastFace = 0
    @State private var burst = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasSpun = false
    @State private var share: BadgeShare?

    private var revealed: Bool { !badge.secret || badge.earned }

    var body: some View {
        NavigationStack {
            ScrollView {
                details
                    .padding(.bottom, 28)
                    .fitScrollWidth()
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            // Soft bottom fade instead of a `.mask` so spinning the coin avoids offscreen compositing.
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [Palette.bg.opacity(0), Palette.bg], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                    .allowsHitTesting(false)
            }
            .background(Palette.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Earned ones only, secrets too: you found it, you can brag (#65).
                if let share {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: Image(uiImage: share.image), subject: Text(share.title), message: Text(share.message),
                                  preview: SharePreview(share.title, image: Image(uiImage: share.image))) {
                            Label(String(localized: "SHARE").sentenceCased, systemImage: "square.and.arrow.up")
                        }
                        .tint(Palette.yellow)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Palette.yellow)
        .foregroundStyle(Palette.ink)
        .environment(\.colorScheme, .dark)
        // Half height to glance; drag it up to see the medal and everything under it at once.
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.bg)
        .task(id: badge.id) {
            guard badge.earned else { return }
            share = BadgeShare.make(badge: badge, sightings: sightings)
        }
        .task {
            // Earned medals arrive with a flourish: one full turn.
            guard badge.earned else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !reduceMotion { withAnimation(.spring(response: 0.9, dampingFraction: 0.75)) { angle = 360 } }
            Haptics.shared.badgeUnlocked(medal: badge.medal, secret: false)
        }
    }

    private var details: some View {
        VStack(spacing: 0) {
            ZStack {
                if badge.earned {
                    SparkleBurst(color: badge.medal.glow, reach: 0.75).id(burst)
                }
                spinningMedal
            }
            .frame(height: 210)
            .padding(.top, 4)
            // Room for the big hint, off the medal.
            .padding(.bottom, type.isBig ? 34 : 0)
            .contentShape(Rectangle())
            .gesture(spinGesture)
            .overlay(alignment: .bottom) {
                if badge.earned {
                    Text(String(localized: "DRAG TO SPIN").sentenceCased)
                        .font(TaborFont.grotesk(11.5, 500))
                        .foregroundStyle(Palette.sub)
                        .lineLimit(1)
                        .fixedSize()
                        .opacity(hasSpun ? 0 : 1)
                        .animation(.easeOut(duration: 0.25), value: hasSpun)
                        .allowsHitTesting(false)
                }
            }

            Mono(badge.kicker, size: 11, weight: 600, spacing: 0.16, color: badge.earned ? badge.medal.ink : Palette.dim)
                .padding(.top, 12)
            Text(revealed ? badge.title : String(localized: "Secret badge"))
                .font(TaborFont.grotesk(26, 700))
                .em(-0.02, size: 26)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                .padding(.horizontal, 22)
            Text(revealed ? badge.reached : String(localized: "Keep catching. This one shows itself the moment you earn it."))
                .font(TaborFont.grotesk(14.5))
                .foregroundStyle(Palette.sub)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.horizontal, 30)

            if revealed && !badge.maxed {
                VStack(spacing: 6) {
                    ProgressBar(fraction: badge.fraction, color: Palette.yellow, height: 6)
                    Mono("\(badge.progress) / \(badge.goal)", size: 11, weight: 600, color: Palette.sub)
                }
                .padding(.top, 18)
                .padding(.horizontal, 40)
            }

            if badge.tiered {
                VStack(spacing: 8) {
                    ForEach(Array(badge.steps.enumerated()), id: \.offset) { i, step in
                        let medal = Achievement.medal(level: i + 1, of: badge.levels)
                        HStack(spacing: 10) {
                            Circle().fill(LinearGradient(colors: medal.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 14, height: 14)
                                .opacity(i < badge.level ? 1 : 0.3)
                            Mono(medal.name, size: 10, weight: 700, color: i < badge.level ? medal.ink : Palette.faint)
                                .lineLimit(1)
                                .fixedSize()
                                .frame(minWidth: 74, alignment: .leading)
                            Text(step)
                                .font(TaborFont.grotesk(13))
                                .foregroundStyle(i < badge.level ? Palette.ink : Palette.dim)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if i < badge.level {
                                Image(systemName: "checkmark").font(TaborFont.system(12, 700)).foregroundStyle(medal.ink)
                            }
                        }
                    }
                }
                .padding(14)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
                .padding(.top, 18)
                .padding(.horizontal, 22)
            }

            // What's left goes first: it's what you open an unfinished badge for.
            if revealed && !badge.missing.isEmpty {
                missingList
                    .padding(.top, 18)
                    .padding(.horizontal, 22)
            }

            if !badge.proof.isEmpty {
                proofList
                    .padding(.top, 18)
                    .padding(.horizontal, 22)
            }
        }
    }

    /// Chips rather than rows, so even 14 missing districts take a few lines. A model opens its page.
    private var missingList: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionHeading(String(localized: "STILL TO FIND").sentenceCased)
            FlowRow(spacing: 7) {
                ForEach(badge.missing, id: \.self) { m in
                    if let id = m.modelId {
                        Button {
                            Haptics.shared.tick()
                            dismiss()
                            router.openModel(id)
                        } label: {
                            missingChip(m.label, opens: true)
                        }
                        .buttonStyle(RowPressStyle())
                    } else {
                        missingChip(m.label, opens: false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Quieter than HUNT's filter chips, which toggle: only a model's chip does anything here.
    private func missingChip(_ label: String, opens: Bool) -> some View {
        HStack(spacing: 5) {
            Mono(label.uppercased(), size: 10.5, weight: 600, spacing: 0.08, color: opens ? Palette.ink : Palette.sub)
            if opens {
                Image(systemName: "chevron.right")
                    .font(TaborFont.system(8, 700))
                    .foregroundStyle(Palette.faint)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(Palette.card, in: Capsule())
        .overlay(Capsule().stroke(Palette.ink.opacity(opens ? 0.2 : 0.08)))
    }

    /// The vehicles behind the badge; each opens its page in the book.
    private var proofList: some View {
        let catalog = Fleet.catalog
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeading(badge.earned ? String(localized: "EARNED BY").sentenceCased : String(localized: "SO FAR").sentenceCased)
            VStack(spacing: 0) {
                ForEach(Array(badge.proof.enumerated()), id: \.offset) { i, p in
                    if let model = catalog.model(id: p.modelId) {
                        Button {
                            Haptics.shared.tick()
                            dismiss()
                            router.openVehicle(modelId: p.modelId, number: p.number)
                        } label: {
                            proofRow(p, model: model)
                        }
                        .buttonStyle(RowPressStyle())
                        if i < badge.proof.count - 1 {
                            Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 26)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
        }
    }

    private func proofRow(_ p: Achievement.Proof, model: VehicleModel) -> some View {
        HStack(spacing: 12) {
            TierMark(tier: model.tier, size: 12, color: model.tier.bar) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(model.tier.color)
                    .frame(width: 4, height: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name)
                    .font(TaborFont.grotesk(14, 600))
                    .lines(big: 2)
                Mono("#\(FleetNumber.label(p.number)) · \(model.kind.name)", size: 10, color: Palette.sub)
            }
            Spacer(minLength: 8)
            if let note = p.note {
                Mono(note, size: 10, weight: 600, spacing: 0.08, color: badge.earned ? badge.medal.ink : Palette.sub)
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(systemName: "chevron.right")
                .font(TaborFont.system(11, 600))
                .foregroundStyle(Palette.faint)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Front shows the symbol; turned past 90° you see the engraved back.
    private var spinningMedal: some View {
        let edge = badge.earned ? badge.medal.colors.last ?? Palette.track : Palette.track
        return SpinningCoin(angle: angle, size: 170, edge: edge) {
            Medallion(badge: badge, size: 170, showsProgress: true)
        } back: {
            medalBack
        }
    }

    private var medalBack: some View {
        let colors = badge.earned ? badge.medal.colors : Medal.none.colors
        return ZStack {
            Circle().fill(LinearGradient(colors: [colors[0], colors[colors.count - 1]], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle()
                .fill(LinearGradient(colors: [colors[colors.count - 1], colors[0]], startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(17)
            VStack(spacing: 4) {
                Mono("TABOR", size: 13, weight: 700, spacing: 0.3, color: .black.opacity(0.55))
                Text(revealed ? badge.title.uppercased() : "???")
                    .font(TaborFont.mono(10, 600))
                    .foregroundStyle(.black.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .frame(width: 110)
                Mono("WARSZAWA", size: 8, weight: 600, spacing: 0.3, color: .black.opacity(0.4))
            }
        }
        .frame(width: 170, height: 170)
    }

    /// Drag to spin: a click on every quarter turn, then it coasts and settles face up.
    private var spinGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                if !hasSpun { withAnimation(.easeOut(duration: 0.25)) { hasSpun = true } }
                if dragStart == nil { dragStart = angle }
                angle = (dragStart ?? 0) + v.translation.width * 1.1
                let face = Int((angle / 90).rounded(.down))
                if face != lastFace {
                    lastFace = face
                    Haptics.shared.medalTick()
                }
            }
            .onEnded { v in
                dragStart = nil
                let coast = angle + (v.predictedEndTranslation.width - v.translation.width) * 1.1
                let settle = (coast / 360).rounded() * 360
                withAnimation(.spring(response: 0.8, dampingFraction: 0.7)) { angle = settle }
                lastFace = Int((settle / 90).rounded(.down))
                if badge.earned, abs(settle - coast) < 400, abs(v.predictedEndTranslation.width) > 300 {
                    burst += 1
                    Haptics.shared.badgeUnlocked(medal: badge.medal, secret: false)
                }
            }
    }
}

// MARK: - Unlock toast

/// Notices newly earned badges and level-ups and plays them one at a time.
@MainActor
@Observable
final class BadgeTracker {
    struct Unlock: Identifiable, Equatable {
        let id = UUID()
        let badge: Achievement
        /// More than a handful at once (an import, a sync): one summary instead of a parade.
        var others = 0
    }

    private(set) var current: Unlock?
    private var queue: [Unlock] = []
    private var showing = false
    private static let key = "badgeLevelsSeen"

    /// A toast is up or waiting.
    var busy: Bool { showing || current != nil || !queue.isEmpty }

    /// Queues a toast for anything newly earned; true if there was any.
    @discardableResult
    func update(_ badges: [Achievement]) -> Bool {
        let defaults = UserDefaults.standard
        let now = Dictionary(badges.map { ($0.id, $0.level) }, uniquingKeysWith: max)
        guard let seen = defaults.dictionary(forKey: Self.key) as? [String: Int] else {
            // First launch with badges: what's already earned arrives quietly.
            defaults.set(now, forKey: Self.key)
            return false
        }
        let fresh = badges.filter { $0.level > (seen[$0.id] ?? 0) }
        // Remember the best level ever reached, so deleting and re-adding a catch doesn't replay it.
        defaults.set(seen.merging(now, uniquingKeysWith: max), forKey: Self.key)
        guard !fresh.isEmpty else { return false }
        let best = fresh.sorted { ($0.secret ? 1 : 0, $0.level) > ($1.secret ? 1 : 0, $1.level) }
        queue += best.count > 3 ? [Unlock(badge: best[0], others: best.count - 1)] : best.map { Unlock(badge: $0) }
        if !showing { Task { await playQueue() } }
        return true
    }

    func dismiss() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { current = nil }
    }

    private func playQueue() async {
        showing = true
        defer { showing = false }
        // Let the sticker land in the book first.
        try? await Task.sleep(for: .milliseconds(1400))
        while !queue.isEmpty {
            let next = queue.removeFirst()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) { current = next }
            Haptics.shared.badgeUnlocked(medal: next.badge.medal, secret: next.badge.secret)
            for _ in 0..<40 where current?.id == next.id {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if current?.id == next.id { dismiss() }
            try? await Task.sleep(for: .milliseconds(450))
        }
    }
}

struct BadgeToast: View {
    let unlock: BadgeTracker.Unlock
    let onTap: () -> Void
    let onDismiss: () -> Void
    @State private var flipped = false
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let b = unlock.badge
        HStack(spacing: 14) {
            ZStack {
                SparkleBurst(color: b.medal.glow, reach: 0.35)
                Medallion(badge: b, size: 58)
                    .rotation3DEffect(.degrees(flipped ? 0 : 180), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                    .scaleEffect(flipped ? 1 : 0.4)
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                Mono(kicker, size: 10, weight: 700, spacing: 0.14, color: b.medal.ink)
                Text(b.title)
                    .font(TaborFont.grotesk(17, 700))
                    .foregroundStyle(Palette.ink)
                    .lines(big: 2)
                Text(unlock.others > 0 ? String(localized: "and \(unlock.others) more. See them all on your shelf.") : b.reached)
                    .font(TaborFont.grotesk(12.5))
                    .foregroundStyle(Palette.sub)
                    .lines(2, big: 4)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(TaborFont.system(12, 700))
                .foregroundStyle(Palette.faint)
                .padding(.trailing, 4)
        }
        .padding(12)
        .badgeToastSurface(glow: b.medal.glow)
        .shadow(color: b.medal.glow.opacity(0.28), radius: 18, y: 6)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 14)
        .offset(y: min(drag, 0))
        .gesture(DragGesture()
            .onChanged { drag = $0.translation.height }
            .onEnded { v in
                if v.translation.height < -30 { onDismiss() } else { withAnimation(.spring) { drag = 0 } }
            })
        .onTapGesture(perform: onTap)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.55).delay(0.1)) { flipped = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var kicker: String {
        let b = unlock.badge
        if unlock.others > 0 { return String(localized: "\(unlock.others + 1) BADGES UNLOCKED") }
        if b.secret { return String(localized: "SECRET BADGE FOUND") }
        if b.tiered && b.level > 1 { return String(localized: "LEVEL UP · \(b.medal.name)") }
        return b.tiered ? String(localized: "BADGE UNLOCKED · \(b.medal.name)") : String(localized: "BADGE UNLOCKED")
    }
}

private extension View {
    @ViewBuilder
    func badgeToastSurface(glow: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(Palette.card.opacity(0.45)).interactive(), in: shape)
                .overlay(shape.stroke(glow.opacity(0.45), lineWidth: 1))
        } else {
            background(.ultraThinMaterial, in: shape)
                .background(Palette.card.opacity(0.7), in: shape)
                .overlay(shape.stroke(glow.opacity(0.5), lineWidth: 1))
        }
    }
}

/// A coin with real thickness, drawn in one flat projection so everything lines up: the
/// near face squashes as it turns, and the rim (the far face's outline plus the band
/// joining the two) shows on the side turning toward you.
struct SpinningCoin<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let size: CGFloat
    let edge: Color
    @ViewBuilder let front: Front
    @ViewBuilder let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let rad = angle * .pi / 180
        let s = CGFloat(sin(rad)), c = CGFloat(cos(rad))
        let depth = size * 0.07
        let frontX = -0.5 * depth * s
        let squash = max(abs(c), 0.001)
        let rim = CoinRim(width: size * squash, frontX: frontX, farX: c >= 0 ? -frontX : frontX)
        let side = c >= 0 ? 1.0 : -1.0
        ZStack {
            ZStack {
                rim.fill(LinearGradient(colors: [edge.mix(with: .black, by: 0.5), edge.mix(with: .white, by: 0.15),
                                                 edge.mix(with: .black, by: 0.5)],
                                        startPoint: .top, endPoint: .bottom))
                ReedLines().stroke(Color.black.opacity(0.12), lineWidth: 0.6)
            }
            .clipShape(rim)
            Group {
                if c >= 0 { front } else { back }
            }
            // The face dims as it turns away, and a glint slides across it with the turn.
            .overlay {
                ZStack {
                    Circle().fill(Color.black.opacity(0.4 * (1 - squash)))
                    Circle().fill(LinearGradient(colors: [.clear, .white.opacity(0.35), .clear],
                                                 startPoint: UnitPoint(x: 0.5 * side * s - 0.1, y: 0),
                                                 endPoint: UnitPoint(x: 0.5 * side * s + 0.5, y: 1)))
                        .blendMode(.overlay)
                }
            }
            .scaleEffect(x: squash)
            .offset(x: c >= 0 ? frontX : -frontX)
        }
        .frame(width: size + depth, height: size)
    }
}

/// The far face's outline and the band between the two faces, as one shape.
private struct CoinRim: Shape {
    var width: CGFloat
    var frontX: CGFloat
    var farX: CGFloat

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addEllipse(in: CGRect(x: r.midX + farX - width / 2, y: r.minY, width: width, height: r.height))
        let left = r.midX + min(frontX, -frontX), right = r.midX + max(frontX, -frontX)
        p.addRect(CGRect(x: left, y: r.minY, width: right - left, height: r.height))
        return p
    }
}

/// Fine horizontal grooves across the rim.
private struct ReedLines: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        var y = r.minY + 1.5
        while y < r.maxY {
            p.move(to: CGPoint(x: r.minX, y: y))
            p.addLine(to: CGPoint(x: r.maxX, y: y))
            y += 3
        }
        return p
    }
}
