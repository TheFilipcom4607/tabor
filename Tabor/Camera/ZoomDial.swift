import SwiftUI

/// Hold the zoom buttons, or slide along them, and they open a ruler, as in the Camera app:
/// right zooms in, left zooms out, always on from the zoom as it is. Shared by CATCH and the Lock Screen capture.
///
/// Kept cheap: nothing extra exists until the hold, the ruler's ticks are drawn once per
/// opening (an equatable Canvas), only the marker moves, and the background is a plain fill,
/// not a blur that would be worked out again on every camera frame.
struct ZoomDial: ViewModifier {
    let camera: CameraModel
    var vertical = false
    /// The labels' quarter turn when the phone is held sideways.
    var turn: Double = 0
    let tint: Color
    let font: Font
    let label: (CGFloat) -> String
    /// Ticks as the zoom crosses onto another lens, and once as the ruler opens.
    let onStop: () -> Void
    /// True while the ruler holds the finger and just after, so the button under it ignores
    /// the lift that ends the slide.
    @Binding var engaged: Bool

    @State private var open = false
    /// Which gesture this touch's slide belongs to; none between touches. Each touch starts
    /// again from the zoom as it is now, never from where an earlier slide began.
    @State private var owner: Owner?
    @State private var from: CGFloat = 1
    /// Where along the bar the finger was when this slide took over, so it starts without a jump.
    @State private var origin: CGFloat = 0
    @State private var closing: Task<Void, Never>?
    @GestureState private var holding = false
    @GestureState private var swiping = false

    private enum Owner { case hold, swipe }

    static let length: CGFloat = 264
    static let thickness: CGFloat = 46
    private static let gap: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(hold)
            .simultaneousGesture(swipe)
            .overlay(alignment: vertical ? .leading : .top) {
                if open {
                    // Just above the buttons (beside them in the side column), clear of the finger.
                    ruler
                        .fixedSize()
                        .offset(x: vertical ? -(Self.thickness + Self.gap) : 0,
                                y: vertical ? 0 : -(Self.thickness + Self.gap))
                        .transition(.scale(scale: 0.85, anchor: vertical ? .trailing : .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: holding || swiping) { _, down in if !down && owner != nil { release() } }
            // Swiping up or down reads the new zoom back.
            .accessibilityValue(Text(label(camera.zoom) + "×"))
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 1.25 : 1 / 1.25
                camera.setZoom(camera.zoom * step, smooth: true)
            }
    }

    /// Along the bar: right in a row, up in the side column.
    private func along(_ t: CGSize) -> CGFloat { vertical ? -t.height : t.width }
    private func across(_ t: CGSize) -> CGFloat { vertical ? t.width : t.height }

    /// Hold still a moment, then slide.
    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.3, maximumDistance: 14)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($holding) { value, state, _ in
                if case .second(true, _) = value { state = true }
            }
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                let d = drag.map { along($0.translation) } ?? 0
                if owner == nil { begin(.hold, at: d) }
                if owner == .hold { slide(d) }
            }
    }

    /// Or slide along the bar straight away, as in the Camera app.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($swiping) { _, state, _ in state = true }
            .onChanged { value in
                let d = along(value.translation)
                if owner == nil {
                    guard abs(d) > abs(across(value.translation)) else { return }
                    begin(.swipe, at: d)
                }
                if owner == .swipe { slide(d) }
            }
    }

    private func begin(_ by: Owner, at distance: CGFloat) {
        closing?.cancel()
        owner = by
        from = camera.zoom
        origin = distance
        engaged = true
        onStop()
        if !open { withAnimation(.snappy(duration: 0.22)) { open = true } }
    }

    /// The marker follows the finger point for point along the ruler.
    private func slide(_ distance: CGFloat) {
        let range = camera.zoomRange
        let span = log2(range.upperBound / range.lowerBound)
        guard span > 0 else { return }
        // Over the ruler's scale, not its whole length (it has a margin at each end), so the
        // marker keeps up with the finger.
        var target = from * pow(2, (distance - origin) / (Self.length - 2 * ZoomRulerTicks.inset) * span)
        // A light pull onto each lens, so 1× and 2× are easy to land on exactly.
        if let near = camera.zoomStops.first(where: { abs(log2(target / $0)) < 0.035 }) { target = near }
        let before = camera.zoom
        // Under a hair's difference the camera wouldn't show it: skip the device round trip.
        guard abs(target - before) > before * 0.002 else { return }
        camera.setZoom(target, smooth: false)
        // Onto or past a lens. The pull above lands the zoom on it exactly, so a strict
        // crossing alone would never tick on a slow slide; leaving it doesn't tick again.
        if camera.zoomStops.contains(where: { $0 != before && (before - $0) * (camera.zoom - $0) <= 0 }) { onStop() }
    }

    private func release() {
        owner = nil
        closing?.cancel()
        closing = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled else { return }
            engaged = false
            // Stays a moment, as in the Camera app, to show where it landed.
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { open = false }
        }
    }

    private var ruler: some View {
        let range = camera.zoomRange
        let marks = camera.zoomStops.map { ZoomRulerTicks.Mark(value: $0, text: label($0)) }
        let fraction = ZoomRulerTicks.fraction(camera.zoom, in: range)
        let labelTurn = turn + (vertical ? 90 : 0)
        return ZStack(alignment: .leading) {
            ZoomRulerTicks(lower: range.lowerBound, upper: range.upperBound, marks: marks,
                           font: font, labelTurn: labelTurn)
                .equatable()
            // The marker: a bar across the ticks, and the exact zoom just outside the ruler,
            // clear of the finger that's on the buttons below.
            let at = ZoomRulerTicks.inset + fraction * (Self.length - 2 * ZoomRulerTicks.inset)
            Capsule()
                .fill(tint)
                .frame(width: 3, height: 20)
                .offset(x: at - 1.5, y: 6)
            Text(label(camera.zoom) + "×")
                .font(font)
                .foregroundStyle(.black)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(tint, in: Capsule())
                .rotationEffect(.degrees(labelTurn))
                .frame(width: 60)
                .offset(x: at - 30, y: -(Self.thickness / 2 + 12))
        }
        .frame(width: Self.length, height: Self.thickness)
        .background(Color(red: 10 / 255, green: 12 / 255, blue: 14 / 255, opacity: 0.62), in: Capsule())
        .rotationEffect(.degrees(vertical ? -90 : 0))
        .frame(width: vertical ? Self.thickness : Self.length, height: vertical ? Self.length : Self.thickness)
    }
}

/// The ruler's scale, laid out by lens doublings like the Camera app's dial. Equatable, so the
/// marker sliding over it doesn't redraw it.
private struct ZoomRulerTicks: View, Equatable {
    struct Mark: Equatable { let value: CGFloat; let text: String }

    let lower: CGFloat
    let upper: CGFloat
    let marks: [Mark]
    let font: Font
    let labelTurn: Double

    static let inset: CGFloat = 18

    static func fraction(_ z: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        let span = log2(range.upperBound / range.lowerBound)
        guard span > 0 else { return 0 }
        return min(max(log2(z / range.lowerBound) / span, 0), 1)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.lower == b.lower && a.upper == b.upper && a.marks == b.marks && a.labelTurn == b.labelTurn
    }

    var body: some View {
        Canvas { ctx, size in
            let width = size.width - 2 * Self.inset
            let baseline = size.height - 8
            let x = { (z: CGFloat) in Self.inset + Self.fraction(z, in: lower...upper) * width }
            // Minor ticks every tenth of a doubling.
            let span = log2(upper / lower)
            let count = max(Int((span * 10).rounded()), 1)
            var minor = Path()
            for i in 0...count {
                let px = Self.inset + CGFloat(i) / CGFloat(count) * width
                minor.move(to: CGPoint(x: px, y: baseline - 5))
                minor.addLine(to: CGPoint(x: px, y: baseline))
            }
            ctx.stroke(minor, with: .color(.white.opacity(0.4)), lineWidth: 1)
            // A taller tick and its number for each lens.
            var major = Path()
            for m in marks {
                let px = x(m.value)
                major.move(to: CGPoint(x: px, y: baseline - 11))
                major.addLine(to: CGPoint(x: px, y: baseline))
                var layer = ctx
                layer.translateBy(x: px, y: baseline - 21)
                layer.rotate(by: .degrees(labelTurn))
                layer.draw(Text(m.text).font(font).foregroundStyle(.white.opacity(0.85)), at: .zero)
            }
            ctx.stroke(major, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
        }
    }
}

extension View {
    func zoomDial(camera: CameraModel, vertical: Bool = false, turn: Double = 0, tint: Color, font: Font,
                  engaged: Binding<Bool>, label: @escaping (CGFloat) -> String,
                  onStop: @escaping () -> Void) -> some View {
        modifier(ZoomDial(camera: camera, vertical: vertical, turn: turn, tint: tint, font: font,
                          label: label, onStop: onStop, engaged: engaged))
    }
}
