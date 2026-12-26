// Renders TABOR's app icon: the front of a Warsaw Yutong U12 as a chunky, cute white
// die-cut sticker on the app's dark background — ram-horn mirrors, big round-shouldered
// windscreen, the chrome bar with upturned ends, LED-ringed pill headlights, a green
// electric plate. Tagged 1971.
// Usage: swift scripts/make_icon.swift   (writes the icon, its alternate backgrounds for
// Settings › App icon (#62), and the onboarding sticker into Tabor/Resources/Assets.xcassets)
import AppKit
import CoreText

let S: CGFloat = 1024
let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("..")
let assets = root.appendingPathComponent("Tabor/Resources/Assets.xcassets")

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

enum Variant { case normal, dark, tinted }

/// What the sticker sits on. Black's dark icon is transparent (iOS gives it its own backdrop),
/// but white and blue keep theirs there, or in dark mode both would look just like black. The
/// tinted one is greyscale anyway.
enum Backdrop {
    case black, white, blue

    var fill: CGColor {
        switch self {
        case .black: rgb(0x0B0C0E)
        case .white: rgb(0xF3F1EC)
        case .blue: rgb(0x0B2E6B)
        }
    }

    /// The warm light behind the sticker; on white it would only muddy it, so it's faint there.
    var glow: CGFloat {
        switch self {
        case .black: 0.30
        case .white: 0.22
        case .blue: 0.26
        }
    }

    /// A softer shadow on white, where a black one turns into a smudge.
    var shadow: CGFloat { self == .white ? 0.28 : 0.65 }
}

struct Palette {
    let yellow, red, glass, trim, led, lamp, chrome: CGColor
    init(_ v: Variant) {
        let tinted = v == .tinted
        yellow = tinted ? rgb(0xD8D8D8) : rgb(0xFFCE00)
        red = tinted ? rgb(0x6A6A6A) : rgb(0xE4002B)
        glass = rgb(0x121417)
        trim = rgb(0x1C1E22)
        led = tinted ? rgb(0xFFFFFF) : rgb(0xFF9A1F)
        lamp = tinted ? rgb(0xFFFFFF) : rgb(0xFFF6D6)
        chrome = tinted ? rgb(0xF0F0F0) : rgb(0xDCE1E7)
    }
}

/// Rounded rect with separate top and bottom corner radii.
func body(_ r: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: r.minX + top, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX - top, y: r.minY))
    p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: top)
    p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: bottom)
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: bottom)
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: top)
    p.closeSubpath()
    return p
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func mirrored(_ p: CGPath) -> CGPath {
    var t = CGAffineTransform(translationX: S, y: 0).scaledBy(x: -1, y: 1)
    return p.copy(using: &t)!
}

/// Every piece of the sticker's silhouette, so the white die-cut border can follow it.
struct Shape {
    let bodyRect: CGRect
    let bodyPath: CGPath
    let wheels: [CGRect]
    /// Ram-horn mirror stalks (stroked) and heads (filled), left then right.
    let arms: [CGPath]
    let heads: [CGPath]
    var armWidth: CGFloat = 24
}

/// Which vehicle the sticker shows. The Yutong is the main icon; the others are the tip
/// jar's thank-you icons.
enum Vehicle {
    case yutong, urbino, rotem, konstal, swing, solcity, vectio

    /// A real fleet number of that model.
    var tag: String {
        switch self {
        case .yutong: "1971"
        case .urbino: "5900"
        case .rotem: "4267"
        case .konstal: "1296"
        case .swing: "3136"
        case .solcity: "1028"
        case .vectio: "9046"
        }
    }

    var scale: CGFloat { self == .urbino ? 1.1 : 1 }

    func shape() -> Shape {
        switch self {
        case .yutong: yutongShape()
        case .urbino: urbinoShape()
        case .rotem: rotemShape()
        case .konstal: konstalShape()
        case .swing: swingShape()
        case .solcity: solcityShape()
        case .vectio: vectioShape()
        }
    }

    func face(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
        switch self {
        case .yutong: yutongFace(ctx, r, c)
        case .urbino: urbinoFace(ctx, r, c)
        case .rotem: rotemFace(ctx, r, c)
        case .konstal: konstalFace(ctx, r, c)
        case .vectio: vectioFace(ctx, r, c)
        case .solcity: solcityFace(ctx, r, c)
        case .swing: swingFace(ctx, r, c)
        }
    }
}

func yutongShape() -> Shape {
    let r = CGRect(x: 302, y: 222, width: 420, height: 588)
    let path = body(r, top: 104, bottom: 56)
    // Stalk leaves the roof corner, arcs out, and hangs the mirror beside the windscreen.
    let arm = CGMutablePath()
    arm.move(to: CGPoint(x: r.minX + 30, y: r.minY + 34))
    arm.addCurve(to: CGPoint(x: r.minX - 64, y: r.minY + 70),
                 control1: CGPoint(x: r.minX - 10, y: r.minY - 20),
                 control2: CGPoint(x: r.minX - 64, y: r.minY + 6))
    arm.addLine(to: CGPoint(x: r.minX - 64, y: r.minY + 120))
    let head = rounded(CGRect(x: r.minX - 92, y: r.minY + 104, width: 56, height: 128), 26)
    return Shape(bodyRect: r, bodyPath: path,
                 wheels: [CGRect(x: r.minX + 26, y: r.maxY - 44, width: 100, height: 94),
                          CGRect(x: r.maxX - 126, y: r.maxY - 44, width: 100, height: 94)],
                 arms: [arm, mirrored(arm)], heads: [head, mirrored(head)])
}

/// The app's holographic foil (`Palette.foil`, what event wraps wear) with slanted glints.
func foilSheet(_ ctx: CGContext, _ v: Variant) {
    let hues: [UInt32] = v == .tinted ? [0xFFFFFF, 0xB4B4B4, 0xF4F4F4, 0xA8A8A8, 0xE8E8E8, 0xFFFFFF]
        : [0xFF7AD9, 0xB98CFF, 0x7FD4FF, 0x8CF5CF, 0xFFE58A, 0xFF7AD9]
    let g = CGGradient(colorsSpace: nil, colors: hues.map { rgb($0) } as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: CGPoint(x: 230, y: 180), end: CGPoint(x: 800, y: 880),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    for (x, w, a) in [(120, 70, 0.34), (225, 22, 0.28), (430, 120, 0.26), (585, 26, 0.34), (770, 80, 0.30), (880, 24, 0.26)] as [(CGFloat, CGFloat, CGFloat)] {
        fill(ctx, soft([(x + 260, 60, 0), (x + 260 + w, 60, 0), (x - 160 + w, 980, 0), (x - 160, 980, 0)]), rgb(0xFFFFFF, a))
    }
}

/// A four-pointed glint.
func sparkle(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
    let p = CGMutablePath(); p.move(to: CGPoint(x: x, y: y - r))
    for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1)] as [(CGFloat, CGFloat)] {
        p.addQuadCurve(to: CGPoint(x: x + dx * r, y: y + dy * r), control: CGPoint(x: x, y: y))
    }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: rgb(0xFFFFFF, 0.8))
    fill(ctx, p, rgb(0xFFFFFF))
    ctx.restoreGState()
}

/// `foil`: the die-cut edge in holographic foil, for the bigger tips' icon.
func render(_ variant: Variant, on backdrop: Backdrop = .black, vehicle: Vehicle = .yutong, foil: Bool = false) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Flip to top-left origin so the geometry reads like the screen.
    ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

    // Background: near-black with a warm glow behind the sticker.
    if variant != .dark {
        let backdrop = variant == .tinted ? .black : backdrop
        ctx.setFillColor(backdrop.fill); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
        // Violet behind the foil: the warm one muddies it.
        let hue: UInt32 = !foil ? 0xFFCE00 : variant == .tinted ? 0xFFFFFF : 0x9A6BFF
        let strength = !foil ? backdrop.glow : variant == .tinted ? 0.12 : 0.42
        let glow = CGGradient(colorsSpace: nil, colors: [rgb(hue, strength), rgb(hue, 0)] as CFArray,
                              locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 470), startRadius: 0,
                               endCenter: CGPoint(x: 512, y: 470), endRadius: 520, options: [])
    }

    // Keep the sticker inside the icon's safe area, tilted like it was slapped on.
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 0.9, y: 0.9)
    ctx.translateBy(x: -512, y: -530)
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 520)
    ctx.rotate(by: -6 * .pi / 180)
    ctx.translateBy(x: -512, y: -520)
    // The squarer Urbino would look small next to the Yutong at the same scale.
    ctx.translateBy(x: 512, y: 540); ctx.scaleBy(x: vehicle.scale, y: vehicle.scale); ctx.translateBy(x: -512, y: -540)

    let sh = vehicle.shape()
    let c = Palette(variant)

    // 1. Die-cut white border + shadow: every shape, fattened.
    let border: CGFloat = 60
    ctx.saveGState()
    let shadow = variant == .normal ? backdrop.shadow : 0.65
    ctx.setShadow(offset: CGSize(width: 0, height: 26), blur: 44, color: rgb(0x000000, shadow))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(rgb(0xFFFFFF)); ctx.setStrokeColor(rgb(0xFFFFFF))
    ctx.setLineJoin(.round); ctx.setLineCap(.round)
    for p in [sh.bodyPath] + sh.heads + sh.wheels.map({ rounded($0, 26) }) {
        ctx.addPath(p); ctx.setLineWidth(border * 2); ctx.drawPath(using: .fillStroke)
    }
    for a in sh.arms { ctx.addPath(a); ctx.setLineWidth(sh.armWidth + border * 2); ctx.strokePath() }
    if foil { ctx.setBlendMode(.sourceAtop); foilSheet(ctx, variant) }
    ctx.endTransparencyLayer()
    ctx.restoreGState()
    if foil {
        // A white line keeps the dark mirrors and the bus off the rainbow.
        ctx.setFillColor(rgb(0xFFFFFF)); ctx.setStrokeColor(rgb(0xFFFFFF))
        ctx.setLineJoin(.round); ctx.setLineCap(.round)
        for p in [sh.bodyPath] + sh.heads + sh.wheels.map({ rounded($0, 26) }) {
            ctx.addPath(p); ctx.setLineWidth(32); ctx.drawPath(using: .fillStroke)
        }
        for a in sh.arms { ctx.addPath(a); ctx.setLineWidth(sh.armWidth + 32); ctx.strokePath() }
    }

    // 2. Mirrors and tyres, under the body.
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(c.trim)
    for a in sh.arms { ctx.addPath(a); ctx.setLineWidth(sh.armWidth); ctx.strokePath() }
    ctx.setFillColor(c.trim)
    for h in sh.heads { ctx.addPath(h); ctx.fillPath() }
    for w in sh.wheels { ctx.addPath(rounded(w, 26)); ctx.fillPath() }
    // A glint on each mirror.
    ctx.setFillColor(rgb(0xFFFFFF, 0.18))
    for h in sh.heads {
        let b = h.boundingBox
        ctx.addPath(rounded(CGRect(x: b.minX + 12, y: b.minY + 14, width: 12, height: b.height - 50), 6)); ctx.fillPath()
    }

    // 3. The face.
    ctx.saveGState()
    ctx.addPath(sh.bodyPath); ctx.clip()
    vehicle.face(ctx, sh.bodyRect, c)
    if foil {
        // A faint rainbow over the bus, which mostly shows in the dark glass.
        ctx.setBlendMode(.screen); ctx.setAlpha(0.15)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil); foilSheet(ctx, variant); ctx.endTransparencyLayer()
    }
    ctx.restoreGState()

    ctx.restoreGState()

    if foil { sparkle(ctx, 846, 172, 74); sparkle(ctx, 908, 268, 30); sparkle(ctx, 176, 700, 46) }

    // 4. The little white number tag, stuck over the corner like a second sticker.
    numberTag(ctx, vehicle.tag)
    return ctx.makeImage()!
}

/// Windscreen with the amber destination display along its top and a glassy sheen.
func windscreen(_ ctx: CGContext, _ glass: CGPath, display: CGRect, _ c: Palette, ink: CGColor? = nil) {
    ctx.setFillColor(c.glass); ctx.addPath(glass); ctx.fillPath()
    // LED "route": a chunky line number, then the destination as bars.
    ctx.setFillColor(ink ?? c.led)
    let y = display.midY - 15
    var x = display.minX + 22
    // Narrower than the buses' (the tram's display is a box in the glass): shrink to fit.
    let k = min(1, (display.width - 44) / 304)
    for w in [52.0, 120.0, 92.0] as [CGFloat] {
        ctx.addPath(rounded(CGRect(x: x, y: y, width: w * k, height: 30), 9)); ctx.fillPath()
        x += (w + (w == 52 ? 24 : 16)) * k
    }
    ctx.saveGState()
    ctx.addPath(glass); ctx.clip()
    let b = glass.boundingBox
    ctx.setFillColor(rgb(0x2A2E34)); ctx.fill(CGRect(x: b.minX, y: display.maxY, width: b.width, height: 6))
    let top = display.maxY + 6
    for (x0, w, a) in [(b.minX + 150, 80.0, 0.12), (b.minX + 256, 26.0, 0.08)] as [(CGFloat, CGFloat, CGFloat)] {
        let s = CGMutablePath()
        s.move(to: CGPoint(x: x0, y: top)); s.addLine(to: CGPoint(x: x0 + w, y: top))
        s.addLine(to: CGPoint(x: x0 + w - 110, y: b.maxY)); s.addLine(to: CGPoint(x: x0 - 110, y: b.maxY)); s.closeSubpath()
        ctx.setFillColor(rgb(0xFFFFFF, a)); ctx.addPath(s); ctx.fillPath()
    }
    ctx.restoreGState()
}

/// Polish plate; electric vehicles get the light green one.
func plate(_ ctx: CGContext, center: CGPoint, electric: Bool) {
    let r = CGRect(x: center.x - 62, y: center.y - 17, width: 124, height: 34)
    ctx.setFillColor(electric ? rgb(0xB9EFC4) : rgb(0xFFFFFF)); ctx.addPath(rounded(r, 7)); ctx.fillPath()
    ctx.setFillColor(rgb(0x2B59C3)); ctx.fill(CGRect(x: r.minX + 4, y: r.minY + 4, width: 14, height: r.height - 8))
}

func yutongFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    ctx.setFillColor(c.yellow); ctx.fill(r)
    let skirt = r.minY + 440
    ctx.setFillColor(c.red); ctx.fill(CGRect(x: r.minX, y: skirt, width: r.width, height: r.maxY - skirt))
    // Big round-shouldered windscreen, destination display inside the glass.
    let glassRect = CGRect(x: r.minX + 26, y: r.minY + 28, width: r.width - 52, height: 326)
    let glass = body(glassRect, top: 82, bottom: 22)
    windscreen(ctx, glass, display: CGRect(x: r.minX + 26, y: r.minY + 44, width: r.width - 52, height: 64), c)
    // Two long wipers lying almost flat along the bottom of the glass.
    ctx.setStrokeColor(rgb(0x5A616B)); ctx.setLineWidth(10); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: glassRect.minX + 34, y: glassRect.maxY - 22))
    ctx.addLine(to: CGPoint(x: r.midX + 20, y: glassRect.maxY - 40)); ctx.strokePath()
    ctx.move(to: CGPoint(x: r.midX + 4, y: glassRect.maxY - 52))
    ctx.addLine(to: CGPoint(x: glassRect.maxX - 40, y: glassRect.maxY - 22)); ctx.strokePath()
    // The chrome bar: straight, with upturned ends — the Yutong's smile.
    let bar = CGMutablePath()
    bar.move(to: CGPoint(x: r.minX + 100, y: r.minY + 384))
    bar.addLine(to: CGPoint(x: r.minX + 124, y: r.minY + 404))
    bar.addLine(to: CGPoint(x: r.maxX - 124, y: r.minY + 404))
    bar.addLine(to: CGPoint(x: r.maxX - 100, y: r.minY + 384))
    ctx.setStrokeColor(c.chrome); ctx.setLineWidth(12); ctx.setLineJoin(.round)
    ctx.addPath(bar); ctx.strokePath()
    // Tall pill headlights: two round lamps in a dark pod, ringed by a white LED light.
    for x in [r.minX + 26, r.maxX - 90] {
        let pill = CGRect(x: x, y: r.minY + 372, width: 64, height: 132)
        ctx.setFillColor(c.trim); ctx.addPath(rounded(pill, 32)); ctx.fillPath()
        ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setLineWidth(8)
        ctx.addPath(rounded(pill.insetBy(dx: 4, dy: 4), 28)); ctx.strokePath()
        ctx.setFillColor(c.lamp)
        for cy in [pill.minY + 40, pill.maxY - 40] {
            ctx.fillEllipse(in: CGRect(x: pill.midX - 17, y: cy - 17, width: 34, height: 34))
        }
    }
    plate(ctx, center: CGPoint(x: r.midX, y: r.minY + 504), electric: true)
}

/// The 4th-generation Solaris Urbino in Warsaw colours: a tall, nearly square black face
/// under a thin yellow roof edge, a yellow bumper band with the chrome oval badge, and a red
/// skirt that wraps up around black light pods in the lower corners. Rabbit-ear mirrors.
func urbinoShape() -> Shape {
    // Nearly square, roof to bumper, like the real front. Every edge below was measured off a
    // photo of a Warsaw Urbino 18 electric, scaled to this width.
    let r = CGRect(x: 286, y: 270, width: 452, height: 500)
    let path = body(r, top: 34, bottom: 30)
    // Rabbit ears: a short stalk off each roof corner and a tall paddle hanging from it.
    func ear(drop: CGFloat) -> (arm: CGPath, head: CGPath) {
        let arm = CGMutablePath()
        arm.move(to: CGPoint(x: r.minX + 18, y: r.minY + 10))
        arm.addCurve(to: CGPoint(x: r.minX - 48, y: r.minY + 20 + drop),
                     control1: CGPoint(x: r.minX - 10, y: r.minY - 8),
                     control2: CGPoint(x: r.minX - 48, y: r.minY - 4 + drop))
        return (arm, rounded(CGRect(x: r.minX - 74, y: r.minY + 10 + drop, width: 50, height: 132), 20))
    }
    let left = ear(drop: 0), right = ear(drop: 0)
    return Shape(bodyRect: r, bodyPath: path,
                 wheels: [CGRect(x: r.minX + 28, y: r.maxY - 44, width: 100, height: 94),
                          CGRect(x: r.maxX - 128, y: r.maxY - 44, width: 100, height: 94)],
                 arms: [left.arm, mirrored(right.arm)], heads: [left.head, mirrored(right.head)])
}

func urbinoFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x, y: r.minY + y) }
    func poly(_ points: [CGPoint], _ color: CGColor) {
        let p = CGMutablePath(); p.addLines(between: points); p.closeSubpath()
        ctx.setFillColor(color); ctx.addPath(p); ctx.fillPath()
    }
    let w = r.width
    // Black edge to edge: the windscreen's frame is the whole front, unlike the Yutong's.
    ctx.setFillColor(c.trim); ctx.fill(r)
    // A thin yellow roof cap.
    ctx.setFillColor(c.yellow); ctx.fill(CGRect(x: r.minX, y: r.minY, width: w, height: 13))
    // Display and windscreen: one black sheet, with a lip of the frame below it.
    let glass = CGMutablePath()
    glass.addLines(between: [pt(14, 24), pt(w - 14, 24), pt(w - 14, 326), pt(14, 356)]); glass.closeSubpath()
    windscreen(ctx, glass, display: CGRect(x: r.minX + 14, y: r.minY + 24, width: w - 28, height: 54), c)
    // The bumper band. Its top edge runs gently downhill across the front (the glass is
    // deeper on the door side). At each corner its bottom edge is cut back on one straight
    // diagonal, steepening just before it meets the band's bottom.
    poly([pt(0, 372), pt(w, 342), pt(w, 404), pt(w - 93, 427), pt(w - 102, 433),
          pt(102, 433), pt(93, 427), pt(0, 404)], c.yellow)
    // Red: a wide, shallow centre panel with a blank plate recess. Its sides slant out of
    // the way of the slatted wedges.
    poly([pt(102, 433), pt(w - 102, 433), pt(w - 130, 478), pt(130, 478)], c.red)
    ctx.setFillColor(rgb(0x000000, 0.12))
    ctx.addPath(rounded(CGRect(x: r.midX - 62, y: r.minY + 446, width: 124, height: 26), 5)); ctx.fillPath()
    for side in [false, true] {
        func x(_ d: CGFloat) -> CGFloat { side ? w - d : d }
        // Grey slats in the wedge between the corner frame and the centre panel.
        ctx.setStrokeColor(rgb(0x3A3E45)); ctx.setLineWidth(3)
        for y in stride(from: CGFloat(452), through: 472, by: 7) {
            let t = (y - 433) / 45
            ctx.move(to: pt(x(93 + t * 14), y)); ctx.addLine(to: pt(x(104 + t * 26), y)); ctx.strokePath()
        }
        // The corner frame: a red ring (slanted top bar, outer side, bottom bar) round a black
        // recess with the fog lamp in it.
        poly([pt(x(0), 428), pt(x(89), 448), pt(x(106), 478), pt(x(0), 478)], c.red)
        poly([pt(x(22), 441), pt(x(80), 453), pt(x(90), 466), pt(x(22), 466)], c.trim)
        ctx.setFillColor(rgb(0x2A2E34))
        ctx.fillEllipse(in: CGRect(x: r.minX + x(44) - 6, y: r.minY + 456 - 6, width: 12, height: 12))
        // In the slanted strip between band and frame: the LED ring lamp, nearly as tall as
        // the strip, and a smaller round lamp inboard.
        let big = pt(x(28), 423)
        ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setLineWidth(4)
        ctx.strokeEllipse(in: CGRect(x: big.x - 9, y: big.y - 9, width: 18, height: 18))
        ctx.setFillColor(c.lamp)
        ctx.fillEllipse(in: CGRect(x: big.x - 4, y: big.y - 4, width: 8, height: 8))
        let small = pt(x(62), 430)
        ctx.setFillColor(rgb(0xB8BEC6))
        ctx.fillEllipse(in: CGRect(x: small.x - 7, y: small.y - 7, width: 14, height: 14))
    }
    // The chrome oval badge in the middle of the band, with the S swept across it.
    let badge = CGRect(x: r.midX - 40, y: r.minY + 378, width: 80, height: 40)
    ctx.setFillColor(c.chrome); ctx.fillEllipse(in: badge)
    ctx.setStrokeColor(rgb(0x8A929C)); ctx.setLineWidth(4)
    ctx.strokeEllipse(in: badge.insetBy(dx: 5, dy: 5))
    let sweep = CGMutablePath()
    sweep.move(to: CGPoint(x: badge.minX + 15, y: badge.maxY - 13))
    sweep.addCurve(to: CGPoint(x: badge.maxX - 15, y: badge.minY + 13),
                   control1: CGPoint(x: badge.midX, y: badge.maxY - 10),
                   control2: CGPoint(x: badge.midX, y: badge.minY + 10))
    ctx.setLineWidth(5); ctx.setLineCap(.round); ctx.addPath(sweep); ctx.strokePath()
}

/// The Hyundai Rotem 140N, Warsaw's newest tram: a tall front (straight-sided here; the real
/// one flares out to the bottom, which looked odd as a sticker), red
/// roof cap, a yellow frame round a big rounded windscreen, a yellow brow carrying the fleet
/// number with black headlight wedges cut into its corners, and a black smile across the
/// bumper. Measured off a head-on photo of #4107 (a 141N, same front).
func rotemShape() -> Shape {
    let r = CGRect(x: 312, y: 226, width: 400, height: 593)
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x, y: r.minY + y) }
    let p = CGMutablePath()
    p.move(to: pt(9, 573)); p.addLine(to: pt(9, 104))
    p.addQuadCurve(to: pt(108, 0), control: pt(13, 6))
    p.addLine(to: pt(292, 0)); p.addQuadCurve(to: pt(391, 104), control: pt(387, 6))
    p.addLine(to: pt(391, 573)); p.addQuadCurve(to: pt(371, 593), control: pt(391, 593))
    p.addLine(to: pt(29, 593)); p.addQuadCurve(to: pt(9, 573), control: pt(9, 593))
    p.closeSubpath()
    // Mirrors on short stalks off the top corners. (A pantograph on the roof just read as a
    // squiggle at icon size.)
    let arm = CGMutablePath()
    arm.move(to: pt(26, 56))
    arm.addCurve(to: pt(-40, 82), control1: pt(0, 40), control2: pt(-40, 50))
    let head = rounded(CGRect(x: r.minX - 62, y: r.minY + 74, width: 44, height: 104), 16)
    var shape = Shape(bodyRect: r, bodyPath: p, wheels: [],
                      arms: [arm, mirrored(arm)], heads: [head, mirrored(head)])
    shape.armWidth = 18
    return shape
}

func rotemFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x, y: r.minY + y) }
    func poly(_ points: [CGPoint], _ color: CGColor) {
        let p = CGMutablePath(); p.addLines(between: points); p.closeSubpath()
        ctx.setFillColor(color); ctx.addPath(p); ctx.fillPath()
    }
    let w = r.width
    // Red roof cap: the yellow sits inside it, so the red thins away down the shoulders.
    ctx.setFillColor(c.red); ctx.fill(r)
    let yellow = CGMutablePath()
    // Out past the sides below the shoulders, so no red fringe shows along the edges.
    yellow.move(to: pt(-10, 600)); yellow.addLine(to: pt(-10, 140)); yellow.addLine(to: pt(9, 128))
    yellow.addQuadCurve(to: pt(112, 30), control: pt(15, 34))
    yellow.addLine(to: pt(288, 30)); yellow.addQuadCurve(to: pt(391, 128), control: pt(385, 34))
    yellow.addLine(to: pt(410, 140)); yellow.addLine(to: pt(410, 600)); yellow.closeSubpath()
    ctx.setFillColor(c.yellow); ctx.addPath(yellow); ctx.fillPath()
    // The black: windscreen down to the brow, headlight wedges below it.
    let black = CGMutablePath()
    black.move(to: pt(30, 470)); black.addLine(to: pt(30, 108))
    black.addQuadCurve(to: pt(98, 46), control: pt(32, 48))
    black.addLine(to: pt(302, 46)); black.addQuadCurve(to: pt(370, 108), control: pt(368, 48))
    black.addLine(to: pt(370, 470)); black.closeSubpath()
    ctx.setFillColor(c.trim); ctx.addPath(black); ctx.fillPath()
    let glass = CGMutablePath()
    glass.move(to: pt(33, 384)); glass.addLine(to: pt(33, 110))
    glass.addQuadCurve(to: pt(100, 50), control: pt(35, 52))
    glass.addLine(to: pt(300, 50)); glass.addQuadCurve(to: pt(367, 110), control: pt(365, 52))
    glass.addLine(to: pt(367, 384)); glass.closeSubpath()
    windscreen(ctx, glass, display: CGRect(x: r.minX + 89, y: r.minY + 74, width: 229, height: 44), c)
    // The brow: thin arms over the headlights, deep in the middle, its top edge sagging.
    let brow = CGMutablePath()
    brow.move(to: pt(30, 400)); brow.addQuadCurve(to: pt(370, 400), control: pt(200, 448))
    // addLine, not addLines(between:): that starts a new subpath, and the two overlapping
    // pieces left seams across the front.
    for p in [pt(370, 428), pt(268, 467), pt(132, 467), pt(30, 428)] { brow.addLine(to: p) }
    brow.closeSubpath()
    ctx.setFillColor(c.yellow); ctx.addPath(brow); ctx.fillPath()
    for side in [false, true] {
        func x(_ d: CGFloat) -> CGFloat { side ? w - d : d }
        // A slit of daytime light at the brow's top corner.
        ctx.setStrokeColor(c.lamp); ctx.setLineWidth(4); ctx.setLineCap(.round)
        ctx.move(to: pt(x(34), 391)); ctx.addLine(to: pt(x(54), 397)); ctx.strokePath()
        // In the wedge: the red-ringed lamp at the corner.
        let red = pt(x(48), 446)
        ctx.setFillColor(rgb(0xD8283A)); ctx.fillEllipse(in: CGRect(x: red.x - 10, y: red.y - 10, width: 20, height: 20))
        ctx.setFillColor(c.lamp); ctx.fillEllipse(in: CGRect(x: red.x - 4, y: red.y - 4, width: 8, height: 8))
    }
    // The smile: a black band across the bumper that curls up into a lamp pocket each side.
    let smile = CGMutablePath()
    smile.move(to: pt(39, 504))
    for p in [pt(91, 504), pt(91, 543), pt(309, 543), pt(309, 504), pt(361, 504)] { smile.addLine(to: p) }
    smile.addQuadCurve(to: pt(310, 569), control: pt(355, 560))
    smile.addLine(to: pt(90, 569)); smile.addQuadCurve(to: pt(39, 504), control: pt(45, 560))
    smile.closeSubpath()
    ctx.setFillColor(c.trim); ctx.addPath(smile); ctx.fillPath()
    for side in [false, true] {
        func x(_ d: CGFloat) -> CGFloat { side ? w - d : d }
        let white = pt(x(70), 532)
        ctx.setFillColor(c.lamp); ctx.fillEllipse(in: CGRect(x: white.x - 11, y: white.y - 11, width: 22, height: 22))
    }
}

/// A polygon with its own rounding at each corner: (x, y, radius).
func soft(_ pts: [(CGFloat, CGFloat, CGFloat)], at o: CGPoint = .zero) -> CGPath {
    let v = pts.map { (p: CGPoint(x: o.x + $0.0, y: o.y + $0.1), r: $0.2) }
    let p = CGMutablePath()
    p.move(to: CGPoint(x: (v[0].p.x + v.last!.p.x) / 2, y: (v[0].p.y + v.last!.p.y) / 2))
    for i in v.indices { p.addArc(tangent1End: v[i].p, tangent2End: v[(i + 1) % v.count].p, radius: v[i].r) }
    p.closeSubpath()
    return p
}

/// The left half of a symmetrical outline, top to bottom, completed with its mirror image.
func symmetric(_ left: [(CGFloat, CGFloat, CGFloat)], width: CGFloat) -> [(CGFloat, CGFloat, CGFloat)] {
    left.map { (width - $0.0, $0.1, $0.2) } + left.reversed()
}

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.setFillColor(color); ctx.addPath(path); ctx.fillPath()
}

func line(_ ctx: CGContext, _ points: [(CGFloat, CGFloat)], _ width: CGFloat, _ color: CGColor) {
    let p = CGMutablePath(); p.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    ctx.setStrokeColor(color); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.addPath(p); ctx.strokePath()
}

/// A round lamp in a dark ring.
func lamp(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: CGColor, ring: CGFloat = 6) {
    ctx.setFillColor(rgb(0x1C1E22))
    ctx.fillEllipse(in: CGRect(x: x, y: y, width: 0, height: 0).insetBy(dx: -radius - ring, dy: -radius - ring))
    ctx.setFillColor(color)
    ctx.fillEllipse(in: CGRect(x: x, y: y, width: 0, height: 0).insetBy(dx: -radius, dy: -radius))
}

/// Draws the left side, then the same thing mirrored.
func bothSides(_ ctx: CGContext, width: CGFloat, draw: () -> Void) {
    draw()
    ctx.saveGState()
    ctx.translateBy(x: width, y: 0); ctx.scaleBy(x: -1, y: 1)
    draw()
    ctx.restoreGState()
}

/// The Konstal 105Na, measured off #1296 and #1428: a flat front between two angled cheeks,
/// a tapered roof box with louvres, and a bumper bar over a black hollow with the tray below.
let konstalWidth: CGFloat = 450
func konstalShape() -> Shape {
    let r = CGRect(x: 287, y: 208, width: konstalWidth, height: 618)
    // Widest at the belt; the tray at the bottom sticks out again past the tucked-in skirt.
    let p = soft(symmetric([(62, 0, 20), (34, 74, 8), (20, 84, 12), (0, 350, 14), (0, 470, 16), (26, 572, 4),
                            (58, 574, 4), (58, 618, 12)], width: konstalWidth), at: r.origin)
    let arm = CGMutablePath()
    arm.move(to: CGPoint(x: r.minX + 30, y: r.minY + 112))
    arm.addCurve(to: CGPoint(x: r.minX - 34, y: r.minY + 146),
                 control1: CGPoint(x: r.minX - 6, y: r.minY + 98), control2: CGPoint(x: r.minX - 34, y: r.minY + 108))
    let head = rounded(CGRect(x: r.minX - 58, y: r.minY + 138, width: 48, height: 108), 17)
    return Shape(bodyRect: r, bodyPath: p, wheels: [], arms: [arm, mirrored(arm)], heads: [head, mirrored(head)],
                 armWidth: 18)
}

func konstalFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    let w = konstalWidth, shade = rgb(0x000000, 0.13)
    ctx.translateBy(x: r.minX, y: r.minY)
    ctx.setFillColor(c.yellow); ctx.fill(CGRect(x: 0, y: 0, width: w, height: 618))
    // The louvres in the roof box.
    for y in [22, 38, 54] as [CGFloat] { line(ctx, [(140, y), (w - 140, y)], 8, c.trim) }
    // The black window band, right round the cheeks.
    ctx.setFillColor(c.trim); ctx.fill(CGRect(x: 0, y: 78, width: w, height: 268))
    // Skirt, then the cheeks' shade over both colours, so the front reads as three flat panels.
    ctx.setFillColor(c.red); ctx.fill(CGRect(x: 0, y: 486, width: w, height: 132))
    bothSides(ctx, width: w) {
        fill(ctx, soft([(26, 102, 8), (64, 102, 8), (56, 326, 8), (12, 326, 8)]), rgb(0x343941))
        fill(ctx, soft([(0, 346, 0), (68, 346, 0), (68, 574, 0), (0, 574, 0)]), shade)
        // The city's red crest panel on the cheek.
        fill(ctx, soft([(17, 346, 0), (51, 346, 0), (51, 424, 3), (17, 424, 3)]), c.red)
        fill(ctx, soft([(24, 360, 3), (44, 360, 3), (44, 392, 7), (34, 408, 3), (24, 392, 7)]), c.yellow)
    }
    // One big windscreen with the line number on a white board in its corner.
    let glass = soft([(86, 98, 18), (w - 86, 98, 18), (w - 78, 330, 18), (78, 330, 18)])
    fill(ctx, glass, c.glass)
    ctx.saveGState()
    ctx.addPath(glass); ctx.clip()
    fill(ctx, soft([(268, 90, 0), (330, 90, 0), (226, 340, 0), (164, 340, 0)]), rgb(0xFFFFFF, 0.12))
    fill(ctx, soft([(348, 90, 0), (368, 90, 0), (264, 340, 0), (244, 340, 0)]), rgb(0xFFFFFF, 0.08))
    ctx.restoreGState()
    fill(ctx, rounded(CGRect(x: 98, y: 110, width: 86, height: 76), 9), rgb(0xFFFFFF))
    line(ctx, [(124, 129), (158, 129), (138, 168)], 13, c.glass)
    bothSides(ctx, width: w) {
        // Indicator over a square headlight.
        fill(ctx, rounded(CGRect(x: 86, y: 378, width: 64, height: 20), 7), c.led)
        fill(ctx, rounded(CGRect(x: 88, y: 408, width: 60, height: 54), 12), c.trim)
        fill(ctx, rounded(CGRect(x: 97, y: 417, width: 42, height: 36), 8), c.lamp)
    }
    // Bumper bar, the hollow under it, and the tray.
    fill(ctx, soft([(64, 520, 0), (w - 64, 520, 0), (w - 64, 590, 0), (64, 590, 0)]), rgb(0x08090A))
    fill(ctx, rounded(CGRect(x: 60, y: 482, width: w - 120, height: 50), 8), c.trim)
    line(ctx, [(76, 494), (w - 76, 494)], 5, rgb(0x3A3E45))
    ctx.setFillColor(c.trim); ctx.fill(CGRect(x: 50, y: 574, width: w - 100, height: 44))
    line(ctx, [(74, 587), (w - 74, 587)], 5, rgb(0x3A3E45))
}

/// The Pesa 120Na Swing's front, measured off #3136 and #3165. (Not #3167's photo: that's the
/// tail, which has a different face.) A red helmet of a roof, a windscreen that dips into the
/// yellow nose like a smile, three lamps a side strung on a line, and a deep black chin.
let swingWidth: CGFloat = 424
func swingShape() -> Shape {
    // Straight-sided, like the Rotem: the real flare looks odd once the sticker is tilted.
    let r = CGRect(x: 300, y: 218, width: swingWidth, height: 606)
    let p = soft(symmetric([(26, 0, 84), (4, 130, 120), (4, 440, 10), (0, 450, 8), (0, 520, 50), (26, 606, 44)],
                           width: swingWidth), at: r.origin)
    let arm = CGMutablePath()
    arm.move(to: CGPoint(x: r.minX + 24, y: r.minY + 104))
    arm.addCurve(to: CGPoint(x: r.minX - 38, y: r.minY + 140),
                 control1: CGPoint(x: r.minX - 10, y: r.minY + 92), control2: CGPoint(x: r.minX - 38, y: r.minY + 100))
    let head = rounded(CGRect(x: r.minX - 62, y: r.minY + 128, width: 48, height: 116), 17)
    return Shape(bodyRect: r, bodyPath: p, wheels: [], arms: [arm, mirrored(arm)], heads: [head, mirrored(head)],
                 armWidth: 18)
}

func swingFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    let w = swingWidth
    ctx.translateBy(x: r.minX, y: r.minY)
    ctx.setFillColor(c.yellow); ctx.fill(CGRect(x: 0, y: 0, width: w, height: 606))
    // The glass, inside thin yellow pillars, its bottom edge sagging into the nose.
    let glass = CGMutablePath()
    glass.move(to: CGPoint(x: 20, y: 70)); glass.addLine(to: CGPoint(x: w - 20, y: 70))
    glass.addLine(to: CGPoint(x: w - 16, y: 334))
    glass.addCurve(to: CGPoint(x: 16, y: 334), control1: CGPoint(x: w - 96, y: 396), control2: CGPoint(x: 96, y: 396))
    glass.closeSubpath()
    windscreen(ctx, glass, display: CGRect(x: 72, y: 100, width: w - 144, height: 52), c)
    // The roof, its front edge arched a little over the glass.
    let roof = CGMutablePath()
    roof.move(to: CGPoint(x: 0, y: 0)); roof.addLine(to: CGPoint(x: w, y: 0)); roof.addLine(to: CGPoint(x: w, y: 98))
    roof.addQuadCurve(to: CGPoint(x: 0, y: 98), control: CGPoint(x: w / 2, y: 76)); roof.closeSubpath()
    fill(ctx, roof, c.red)
    bothSides(ctx, width: w) {
        for x in [76, 90, 104, 118] as [CGFloat] { line(ctx, [(x, 30), (x - 3, 54)], 6, rgb(0x000000, 0.5)) }
    }
    // The hatch in the middle of the nose.
    for x in [156, w - 156] { line(ctx, [(x, 384), (x, 448)], 4, rgb(0x000000, 0.22)) }
    bothSides(ctx, width: w) {
        line(ctx, [(20, 412), (140, 412)], 5, c.trim)
        lamp(ctx, 38, 412, 8, rgb(0x8A929C), ring: 5)
        lamp(ctx, 69, 412, 12, c.chrome, ring: 5)
        lamp(ctx, 110, 412, 18, c.lamp)
    }
    // The chin: a ribbed bumper over a glossy black apron with the coupler guard across it.
    ctx.setFillColor(rgb(0x0C0D0F)); ctx.fill(CGRect(x: 0, y: 450, width: w, height: 156))
    fill(ctx, rounded(CGRect(x: -20, y: 450, width: w + 40, height: 66), 12), rgb(0x24272C))
    for y in [470, 490] as [CGFloat] { line(ctx, [(14, y), (w - 14, y)], 5, rgb(0x3A3E45)) }
    line(ctx, [(78, 566), (w - 78, 566)], 13, rgb(0x3A3E45))
}

/// The Solbus Solcity 12, measured off #1028: a black hood with a domed top, a split
/// windscreen, drooping mirrors, and lamps set straight into the yellow bumper, whose edge
/// steps up round them. A badge on a little yellow tab hangs into the red.
let solcityWidth: CGFloat = 520
func solcityShape() -> Shape {
    let r = CGRect(x: 252, y: 254, width: solcityWidth, height: 546)
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x, y: r.minY + y) }
    let p = CGMutablePath()
    p.move(to: pt(0, 526)); p.addLine(to: pt(2, 74))
    p.addQuadCurve(to: pt(52, 18), control: pt(4, 26))
    p.addQuadCurve(to: pt(solcityWidth - 52, 18), control: pt(solcityWidth / 2, -14))
    p.addQuadCurve(to: pt(solcityWidth - 2, 74), control: pt(solcityWidth - 4, 26))
    p.addLine(to: pt(solcityWidth, 526)); p.addQuadCurve(to: pt(solcityWidth - 20, 546), control: pt(solcityWidth, 546))
    p.addLine(to: pt(20, 546)); p.addQuadCurve(to: pt(0, 526), control: pt(0, 546)); p.closeSubpath()
    // Fat mirrors that droop off the roof corners like ears.
    let ear = CGMutablePath()
    ear.move(to: pt(16, 62)); ear.addCurve(to: pt(-42, 122), control1: pt(-18, 54), control2: pt(-42, 78))
    let head = rounded(CGRect(x: r.minX - 72, y: r.minY + 88, width: 58, height: 130), 26)
    return Shape(bodyRect: r, bodyPath: p,
                 wheels: [CGRect(x: r.minX + 32, y: r.maxY - 44, width: 100, height: 90),
                          CGRect(x: r.maxX - 132, y: r.maxY - 44, width: 100, height: 90)],
                 arms: [ear, mirrored(ear)], heads: [head, mirrored(head)], armWidth: 36)
}

func solcityFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    let w = solcityWidth, crease = rgb(0x000000, 0.22)
    ctx.translateBy(x: r.minX, y: r.minY)
    ctx.setFillColor(c.trim); ctx.fill(CGRect(x: 0, y: -10, width: w, height: 400))
    let glass = soft([(16, 34, 26), (w - 16, 34, 26), (w - 14, 344, 10), (14, 344, 10)])
    windscreen(ctx, glass, display: CGRect(x: 60, y: 36, width: w - 120, height: 62), c)
    ctx.setFillColor(rgb(0x3A3E45)); ctx.fill(CGRect(x: w / 2 - 5, y: 104, width: 10, height: 240))
    ctx.setFillColor(c.yellow); ctx.fill(CGRect(x: 0, y: 354, width: w, height: 104))
    ctx.setFillColor(c.red); ctx.fill(CGRect(x: 0, y: 458, width: w, height: 88))
    // The bumper's top edge: high at the corners, stepping down past the lamps.
    line(ctx, [(0, 378), (34, 384), (64, 420), (126, 428), (w - 126, 428), (w - 64, 420), (w - 34, 384), (w, 378)], 4, crease)
    bothSides(ctx, width: w) {
        lamp(ctx, 24, 406, 9, c.led, ring: 4)
        lamp(ctx, 30, 440, 11, c.led, ring: 4)
        lamp(ctx, 66, 441, 16, c.lamp, ring: 5)
        lamp(ctx, 106, 442, 12, rgb(0x9AA2AC), ring: 4)
        // Rubbing strips, and the fog lamp under them.
        line(ctx, [(8, 474), (100, 474)], 11, c.trim)
        line(ctx, [(124, 474), (w / 2 - 44, 474)], 11, c.trim)
        lamp(ctx, 88, 510, 10, c.lamp, ring: 4)
    }
    fill(ctx, soft([(w / 2 - 42, 446, 0), (w / 2 + 42, 446, 0), (w / 2 + 26, 488, 12), (w / 2 - 26, 488, 12)]), c.yellow)
    lamp(ctx, w / 2, 454, 19, c.chrome, ring: 4)
    line(ctx, [(w / 2 - 9, 463), (w / 2 + 9, 445)], 6, rgb(0x6C737C))
    plate(ctx, center: CGPoint(x: w / 2, y: 514), electric: false)
}

/// The Otokar Vectio C mild hybrid, measured off #9046: a square black front with a white
/// LED display, a creased yellow nose with a slot of a grille, and a silver band running
/// between swept headlights.
let vectioWidth: CGFloat = 478
func vectioShape() -> Shape {
    let r = CGRect(x: 273, y: 248, width: vectioWidth, height: 556)
    let p = soft(symmetric([(6, 0, 30), (0, 360, 6), (0, 556, 24)], width: vectioWidth), at: r.origin)
    // Long flat arms out from the top corners, the mirrors hanging off their ends.
    let arm = CGMutablePath()
    arm.move(to: CGPoint(x: r.minX + 14, y: r.minY + 62))
    arm.addLine(to: CGPoint(x: r.minX - 42, y: r.minY + 62))
    arm.addQuadCurve(to: CGPoint(x: r.minX - 66, y: r.minY + 92), control: CGPoint(x: r.minX - 66, y: r.minY + 62))
    arm.addLine(to: CGPoint(x: r.minX - 66, y: r.minY + 112))
    let head = rounded(CGRect(x: r.minX - 90, y: r.minY + 100, width: 50, height: 112), 15)
    return Shape(bodyRect: r, bodyPath: p,
                 wheels: [CGRect(x: r.minX + 28, y: r.maxY - 44, width: 96, height: 90),
                          CGRect(x: r.maxX - 124, y: r.maxY - 44, width: 96, height: 90)],
                 arms: [arm, mirrored(arm)], heads: [head, mirrored(head)], armWidth: 20)
}

func vectioFace(_ ctx: CGContext, _ r: CGRect, _ c: Palette) {
    let w = vectioWidth
    ctx.translateBy(x: r.minX, y: r.minY)
    ctx.setFillColor(c.yellow); ctx.fill(CGRect(x: 0, y: 0, width: w, height: 556))
    // Black right up over the roof, between thin yellow pillar edges.
    fill(ctx, soft([(14, -20, 0), (w - 14, -20, 0), (w - 9, 362, 6), (9, 362, 6)]), c.trim)
    windscreen(ctx, soft([(24, 20, 16), (w - 24, 20, 16), (w - 22, 332, 10), (22, 332, 10)]),
               display: CGRect(x: 48, y: 26, width: w - 96, height: 62), c, ink: rgb(0xFFFFFF))
    // Below the crease the nose turns under, so it's a shade darker; it runs down to the lamps.
    fill(ctx, soft([(0, 404, 0), (64, 462, 0), (w - 64, 462, 0), (w, 404, 0), (w, 490, 0), (0, 490, 0)]), rgb(0x000000, 0.14))
    line(ctx, [(10, 388), (w - 10, 388)], 4, rgb(0x000000, 0.16))
    fill(ctx, soft([(142, 414, 12), (w - 142, 414, 12), (w - 162, 450, 12), (162, 450, 12)]), c.trim)
    // The silver band and the red under it.
    ctx.setFillColor(rgb(0xB9BFC7)); ctx.fill(CGRect(x: 0, y: 478, width: w, height: 36))
    ctx.setFillColor(c.red); ctx.fill(CGRect(x: 0, y: 512, width: w, height: 44))
    bothSides(ctx, width: w) {
        fill(ctx, soft([(-20, 440, 0), (6, 442, 4), (100, 478, 8), (112, 514, 6), (-20, 514, 0)]), c.trim)
        lamp(ctx, 32, 484, 19, c.lamp, ring: 0)
        lamp(ctx, 74, 496, 10, c.led, ring: 0)
    }
    plate(ctx, center: CGPoint(x: w / 2, y: 526), electric: false)
}

func numberTag(_ ctx: CGContext, _ text: String) {
    ctx.saveGState()
    ctx.translateBy(x: 700, y: 822)
    ctx.rotate(by: 5 * .pi / 180)
    let tag = CGRect(x: -118, y: -52, width: 236, height: 104)
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 20, color: rgb(0x000000, 0.5))
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.addPath(rounded(tag, 26)); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    // A real fleet number in the app's mono face.
    let font = CTFontCreateWithName("IBMPlexMono-Bold" as CFString, 74, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: NSColor(cgColor: rgb(0x0B0C0E))!,
    ]))
    let bounds = CTLineGetImageBounds(line, ctx)
    ctx.scaleBy(x: 1, y: -1) // text draws bottom-up
    ctx.textPosition = CGPoint(x: -bounds.width / 2 - bounds.minX, y: -bounds.height / 2 - bounds.minY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func write(_ img: CGImage, _ path: URL, size: Int? = nil, opaque: Bool = false) {
    var img = img
    // App Store Connect rejects a main icon with an alpha channel, even a fully opaque one.
    if opaque {
        let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        img = c.makeImage()!
    }
    if let size {
        let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
        img = c.makeImage()!
    }
    try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: path)
}

func iconSet(_ name: String, on backdrop: Backdrop = .black, vehicle: Vehicle = .yutong, foil: Bool = false) {
    let dir = assets.appendingPathComponent("\(name).appiconset")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let light = render(.normal, on: backdrop, vehicle: vehicle, foil: foil)
    write(light, dir.appendingPathComponent("\(name).png"), opaque: true)
    // The dark icon is meant to be transparent: iOS puts it on its own dark backdrop. A colour
    // someone picked has to stay, though, so white and blue use the light icon there too.
    if backdrop == .black {
        write(render(.dark, vehicle: vehicle, foil: foil), dir.appendingPathComponent("\(name)-Dark.png"))
    } else {
        write(light, dir.appendingPathComponent("\(name)-Dark.png"), opaque: true)
    }
    write(render(.tinted, vehicle: vehicle, foil: foil), dir.appendingPathComponent("\(name)-Tinted.png"), opaque: true)
    try! iconContents(name).write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    // Alternate icons can't be loaded as images, so Settings shows a small copy of each.
    imageSet("\(name)-Preview", light, size: 180)
}

func iconContents(_ name: String) -> String {
    """
    {
      "images" : [
        { "filename" : "\(name).png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
        { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
          "filename" : "\(name)-Dark.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
        { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
          "filename" : "\(name)-Tinted.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
      ],
      "info" : { "author" : "xcode", "version" : 1 }
    }

    """
}

CTFontManagerRegisterFontsForURL(root.appendingPathComponent("Tabor/Resources/Fonts/IBMPlexMono-Bold.ttf") as CFURL, .process, nil)

/// The same sticker on a transparent background, for the first onboarding page.
func imageSet(_ name: String, _ img: CGImage, size: Int? = nil) {
    let dir = assets.appendingPathComponent("\(name).imageset")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    write(img, dir.appendingPathComponent("\(name).png"), size: size)
    let contents = #"{"images":[{"filename":"\#(name).png","idiom":"universal"}],"info":{"author":"xcode","version":1}}"#
    try! contents.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}

// --preview <dir>: draws every vehicle there, leaving the asset catalog alone.
if let i = CommandLine.arguments.firstIndex(of: "--preview"), i + 1 < CommandLine.arguments.count {
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    for (name, v) in [("yutong", Vehicle.yutong), ("urbino", .urbino), ("rotem", .rotem), ("swing", .swing), ("solcity", .solcity), ("vectio", .vectio), ("konstal", .konstal)] {
        write(render(.normal, vehicle: v), dir.appendingPathComponent("\(name).png"), size: 512)
        write(render(.dark, vehicle: v), dir.appendingPathComponent("\(name)-dark.png"), size: 512)
        write(render(.tinted, vehicle: v), dir.appendingPathComponent("\(name)-tinted.png"), size: 512)
    }
    print("wrote previews to \(dir.path)")
    exit(0)
}

iconSet("AppIcon")
iconSet("AppIcon-White", on: .white)
iconSet("AppIcon-Blue", on: .blue)
// The tip jar's thank-you icons.
iconSet("AppIcon-Urbino", vehicle: .urbino)
iconSet("AppIcon-Rotem", vehicle: .rotem)
iconSet("AppIcon-Konstal", vehicle: .konstal)
iconSet("AppIcon-Swing", vehicle: .swing)
iconSet("AppIcon-Solcity", vehicle: .solcity)
iconSet("AppIcon-Vectio", vehicle: .vectio)
// The bigger two tips' one: the main Yutong with a foil edge.
iconSet("AppIcon-Holo", foil: true)
imageSet("WelcomeSticker", render(.dark))
print("wrote icons to \(assets.path)")
