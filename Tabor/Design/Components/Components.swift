import SwiftUI
import UIKit

// MARK: - Photo

/// A stored catch photo, or the design's warm grey well when there is none.
struct CatchPhoto: View {
    let file: String?
    var maxPixel: Int = 600
    var placeholder: String? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.photoWell
                if let file, let img = PhotoStore.thumbnail(file, maxPixel: maxPixel) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        // Clipping only hides the overflow; without this a tall photo still takes
                        // taps meant for whatever sits above or below it (BACK and SHARE on a vehicle page).
                        .contentShape(Rectangle())
                } else if let placeholder {
                    Mono(placeholder, size: 11, spacing: 0.04, color: Palette.stickerCount)
                }
            }
        }
    }
}

// MARK: - Empty slot & gloss

/// A sticker-book placeholder: dashed outline where the sticker will go, number printed faintly.
struct EmptySlot: View {
    let label: String

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            .background(Palette.slot.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(height: 64)
            .overlay(Mono(label, size: 13, spacing: 0.04, color: Palette.ghost))
            .frame(maxHeight: .infinity)
    }
}

/// Diagonal white sheen: CSS `gloss 4.2s` — translateX(-120% → 320%) over the first 55%.
/// A layer the system moves, like the foil: as a `TimelineView` it redrew the reveal 30 times
/// a second. Holds off in Low Power Mode and with Reduce Motion.
struct GlossSweep: UIViewRepresentable {
    @Environment(\.stillDecorations) private var still

    func makeUIView(context: Context) -> SweepView { SweepView() }

    func updateUIView(_ view: SweepView, context: Context) {
        view.sweeping = !still
    }

    final class SweepView: UIView {
        private let band = CAGradientLayer()
        var sweeping = false {
            didSet { if sweeping != oldValue { restart() } }
        }

        /// The band's centre, updated dynamically as the sticker sizes.
        private var sweepFrom: CGFloat = -49
        private var sweepTo: CGFloat = 259
        private var lastBoundsSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            clipsToBounds = true
            // White all the way: fading to `.clear` (see-through black) greys the band's edges.
            let edge = UIColor.white.withAlphaComponent(0).cgColor
            band.colors = [edge, UIColor.white.withAlphaComponent(0.75).cgColor, edge]
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.bounds = CGRect(x: 0, y: 0, width: 70, height: 240)
            band.position = CGPoint(x: sweepFrom, y: 80)
            band.transform = CATransform3DMakeRotation(18 * .pi / 180, 0, 0, 1)
            band.isHidden = true
            layer.addSublayer(band)
            // The system drops a layer's animations when the app leaves the screen.
            NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != .zero, bounds.size != lastBoundsSize else { return }
            lastBoundsSize = bounds.size
            let bandWidth = max(70, bounds.width * 0.25)
            let bandHeight = max(240, bounds.height * 1.6)
            let margin = max(49, bandWidth * 0.6 + bounds.height * 0.18)
            sweepFrom = -margin
            sweepTo = max(bounds.width + margin, 259)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: bandHeight)
            band.position = CGPoint(x: sweepFrom, y: bounds.midY)
            CATransaction.commit()
            restart()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            restart()
        }

        @objc private func restart() {
            band.removeAnimation(forKey: "sweep")
            let on = sweeping && window != nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.isHidden = !on
            CATransaction.commit()
            guard on else { return }
            let sweep = CAKeyframeAnimation(keyPath: "position.x")
            sweep.values = [sweepFrom, sweepTo, sweepTo]
            sweep.keyTimes = [0, 0.55, 1]
            sweep.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
            sweep.duration = 4.2
            sweep.repeatCount = .infinity
            sweep.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            band.add(sweep, forKey: "sweep")
        }
    }
}

// MARK: - Bits

struct TierPill: View {
    let tier: Tier
    let fleet: Int
    /// The dex/model header uses a solid fill; the reveal sticker uses the pale gold wash.
    var solid = true

    var body: some View {
        let fill: Color = solid ? tier.color : (tier == .gold ? Palette.goldWash : tier.color.opacity(0.18))
        let ink: Color = solid ? (tier == .common ? Palette.onDim : Palette.bg) : (tier == .gold ? Palette.goldInk : tier.color)
        HStack(spacing: 4.5) {
            TierSymbol(tier: tier, size: 9, color: ink)
                .accessibilityHidden(true)
            Mono("\(tier.name) · \(fleet)", size: 10.5, weight: 700, spacing: 0.1, color: ink)
                .lineLimit(1)
        }
            .fixedSize()
            .padding(.vertical, 4)
            .padding(.horizontal, 9)
            .background(fill, in: Capsule())
    }
}

struct ProgressBar: View {
    let fraction: Double
    var color: Color = Palette.yellow
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(color)
                    .frame(width: fraction > 0 ? max(height, geo.size.width * min(fraction, 1)) : 0)
            }
        }
        .frame(height: height)
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var valueColor: Color = Palette.ink
    var valueSize: CGFloat = 22
    var valueLines = 1
    var caption: String? = nil
    /// Grow to the row's tallest tile, content at the top.
    var stretch = false

    var body: some View {
        content
            .padding(.vertical, 12)
            .padding(.horizontal, 13)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Mono(label, size: 10, spacing: 0.12)
            Text(value)
                .font(TaborFont.mono(valueSize, 700))
                .foregroundStyle(valueColor)
                .lineLimit(valueLines)
                .minimumScaleFactor(0.6)
                .padding(.vertical, valueSize * 0.15)
            if let caption {
                Text(caption)
                    .font(TaborFont.grotesk(11.5))
                    .foregroundStyle(Palette.sub)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
        }
        // minWidth 0: a value or caption a hair too wide for its share ("siedzących: 25—29" on
        // a 390 pt phone) would otherwise widen the tile and the row past the screen (#55).
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: stretch ? .infinity : nil, alignment: .topLeading)
    }
}

struct KindTag: View {
    let kind: VehicleKind

    var body: some View {
        Mono(kind.name, size: 10, weight: 700, spacing: 0.1, color: Palette.sub)
            .padding(.vertical, 3)
            .padding(.horizontal, 7)
            .background(Palette.track, in: RoundedRectangle(cornerRadius: 4))
    }
}

extension View {
    /// Liquid Glass pill or custom shape for floating controls. Over the live camera it's a flat
    /// fill in glass's grey: a blur there is worked out again on every frame the camera delivers.
    func controlGlass<S: Shape>(_ shape: S = Capsule(), tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(ControlGlass(shape: shape, tint: tint, interactive: interactive))
    }
}

private struct ControlGlass<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    @Environment(\.overCamera) private var overCamera
    @Environment(\.self) private var env

    /// Matched by eye to real glass over a day, a night and a pale-sky photo, a touch darker so
    /// white text still reads over the sky.
    private let cameraFill = Color(hex: 0x484A50, opacity: 0.55)
    /// Glass catches the light along its top edge.
    private let cameraRim = LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.1)],
                                           startPoint: .top, endPoint: .bottom)

    /// Buttons and chips have a set height, so what's on them stops growing sooner than the text
    /// they're there for.
    func body(content: Content) -> some View {
        glazed(content.dynamicTypeSize(...DynamicTypeSize.accessibility1))
    }

    @ViewBuilder
    private func glazed(_ content: some View) -> some View {
        if overCamera {
            content
                .background(tint ?? cameraFill, in: shape)
                .overlay(shape.stroke(cameraRim.opacity(tint == nil ? 1 : 0), lineWidth: 1))
                .environment(\.colorScheme, .dark)
        } else if #available(iOS 26, *) {
            content.glassEffect(glassStyle, in: shape)
        } else if let tint {
            let translucent = tint.resolve(in: env).opacity < 1
            content
                .background(tint, in: shape)
                .overlay(shape.stroke(Color.white.opacity(translucent ? 0.1 : 0), lineWidth: 1))
                .environment(\.colorScheme, .dark)
        } else {
            content.glass(shape)
        }
    }

    @available(iOS 26, *)
    private var glassStyle: Glass {
        var style: Glass = .regular
        if let tint { style = style.tint(tint) }
        if interactive { style = style.interactive() }
        return style
    }
}

struct BookBackButton: View {
    let title: String
    @Environment(Router.self) private var router

    var body: some View {
        Button { _ = router.bookPath.popLast() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.backward").fontWeight(.semibold)
                Text(title).lineLimit(1)
            }
            .font(.body)
            // As far as the rest of the page grows, or it pushes out the buttons beside it.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(Palette.ink)
            .hitArea(top: 11, bottom: 11, sides: 8)
        }
        .buttonStyle(.plain)
    }
}

/// Top row of every inner screen: grey mono label on the left, action on the right.
extension View {
    /// For a vertical ScrollView's content: never wider than the scroll view. Content even a third
    /// of a point too wide (a spec tile on a 390 pt phone) lets the whole page pan sideways under
    /// your finger (#42, #55); held to the width, a row that's too wide just runs off the edge.
    /// Only for full-width screens and sheets: in HUNT's bottom card it took the screen's width
    /// and pushed the card off both sides.
    func fitScrollWidth() -> some View {
        ScrollWidth { self }
    }

    /// Rows slide out from under a pinned header instead of being cut off at a hard line.
    func softTopEdge(_ height: CGFloat = 16) -> some View {
        overlay(alignment: .top) {
            LinearGradient(colors: [Palette.bg, Palette.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                .allowsHitTesting(false)
        }
    }
}

/// Exactly the width the scroll view offers, whatever its content would like. Not the
/// container's: a page pushed onto a stack that spans a status bar down the side (a foldable's
/// cover screen) measured that whole width and lost both margins off the screen.
private struct ScrollWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = proposal.width ?? content.sizeThatFits(.unspecified).width
        return CGSize(width: width, height: content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Centred, as a container-relative frame placed it.
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

struct TopBar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack {
            leading()
            Spacer()
            trailing()
        }
        .padding(.top, 10)
        .padding(.horizontal, 22)
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Mono(text, size: 10.5, spacing: 0.14)
    }
}

/// Section header in sentence-case Space Grotesk, with optional subtitle and trailing accessory.
struct SectionHeading<Trailing: View>: View {
    let title: Text
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    init(_ key: LocalizedStringKey, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = Text(key)
        self.subtitle = subtitle
        self.trailing = trailing
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ string: S, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = Text(string)
        self.subtitle = subtitle
        self.trailing = trailing
    }

    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // In big text a title and its link don't always fit side by side: then one above the other.
        if type.isBig {
            ViewThatFits(in: .horizontal) {
                beside
                VStack(alignment: .leading, spacing: 6) {
                    heading(lines: 2)
                    trailing()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            beside
        }
    }

    private var beside: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            heading(lines: 1)
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func heading(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title
                .font(TaborFont.grotesk(18, 650))
                .foregroundStyle(Palette.ink)
                .lineLimit(lines)
                .minimumScaleFactor(0.85)
            if let subtitle {
                Text(subtitle)
                    .font(TaborFont.grotesk(12.5))
                    .foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(_ key: LocalizedStringKey, subtitle: String? = nil) {
        self.init(key, subtitle: subtitle) { EmptyView() }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ string: S, subtitle: String? = nil) {
        self.init(string, subtitle: subtitle) { EmptyView() }
    }
}

/// Trailing accent action paired with `SectionHeading` (e.g. "All stats ›").
struct SectionChevronLink: View {
    let title: Text
    var color: Color = Palette.yellow
    let action: () -> Void

    init(_ key: LocalizedStringKey, color: Color = Palette.yellow, action: @escaping () -> Void) {
        self.title = Text(key)
        self.color = color
        self.action = action
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ string: S, color: Color = Palette.yellow, action: @escaping () -> Void) {
        self.title = Text(string)
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                title
                Image(systemName: "chevron.forward").font(.caption.bold())
            }
            .font(.subheadline)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .hitArea(top: 10, bottom: 10, sides: 4)
        }
        .buttonStyle(.plain)
    }
}

struct ScreenTitle: View {
    let text: String
    var size: CGFloat = 27

    var body: some View {
        Text(text)
            .font(TaborFont.grotesk(size, 700))
            .em(-0.03, size: size)
            .foregroundStyle(Palette.ink)
            .lineLimit(2)
    }
}

// MARK: - Die-cut stickers

/// A vehicle lifted off its photo with a white border (see StickerMaker), with a small
/// white number label stuck over its bottom-left corner. Falls back to the white photo
/// card when no cut-out exists (no subject found, or older catches).
struct DieCut<Badge: View>: View {
    let number: Int
    let sticker: String?
    let photo: String?
    var height: CGFloat = 78
    var tagSize: CGFloat = 12
    var maxPixel: Int = 500
    /// Caught in an event wrap: a foil rim.
    var foil = false
    @ViewBuilder var badge: () -> Badge

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let sticker, let img = PhotoStore.thumbnail(sticker, maxPixel: maxPixel) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: height)
                    .modifier(FoilIf(on: foil, image: Image(uiImage: img), width: max(2, height * 0.035)))
                    .shadow(color: .black.opacity(0.55), radius: height * 0.06, y: height * 0.06)
                    .padding(.bottom, tagSize * 0.7)
            } else {
                CatchPhoto(file: photo, maxPixel: maxPixel)
                    .frame(height: height * 0.78)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(max(3, height * 0.05))
                    .background(foil ? AnyShapeStyle(LinearGradient(colors: Palette.foil, startPoint: .topLeading, endPoint: .bottomTrailing))
                                     : AnyShapeStyle(Palette.paper),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 8, y: 6)
                    .padding(.bottom, tagSize * 0.7)
            }
            NumberTag(number: number, size: tagSize) { badge() }
                .offset(x: -2)
        }
    }
}

extension DieCut where Badge == EmptyView {
    init(number: Int, sticker: String?, photo: String?, height: CGFloat = 78, tagSize: CGFloat = 12, maxPixel: Int = 500,
         foil: Bool = false) {
        self.init(number: number, sticker: sticker, photo: photo, height: height, tagSize: tagSize, maxPixel: maxPixel,
                  foil: foil) { EmptyView() }
    }
}

/// `foilEdge` only when on, without changing the view's identity when it isn't.
struct FoilIf: ViewModifier {
    let on: Bool
    let image: Image
    var width: CGFloat = 3
    var animated = false

    func body(content: Content) -> some View {
        if on { content.foilEdge(image, width: width, animated: animated) } else { content }
    }
}

/// The little white label with the fleet number, like a second sticker on the first.
struct NumberTag<Badge: View>: View {
    let number: Int
    var size: CGFloat = 12
    @ViewBuilder var badge: () -> Badge

    var body: some View {
        HStack(spacing: size * 0.4) {
            Text(FleetNumber.label(number))
                .font(TaborFont.mono(size, 700))
                .foregroundStyle(Palette.stickerInk)
            badge()
        }
        .padding(.vertical, size * 0.28)
        .padding(.horizontal, size * 0.5)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: size * 0.4, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
        .rotationEffect(.degrees(-3))
    }
}

/// A stable little tilt per vehicle so a page of stickers looks hand-placed.
func stickerTilt(_ number: Int, range: Double = 4) -> Double {
    var x = UInt64(truncatingIfNeeded: number) &* 0x9E37_79B9_7F4A_7C15
    x ^= x >> 29
    return (Double(x % 1000) / 1000 - 0.5) * 2 * range
}
