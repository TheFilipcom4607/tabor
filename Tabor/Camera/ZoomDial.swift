import SwiftUI

/// Hold the zoom buttons, or slide along them, to zoom smoothly, as in the Camera app: right
/// zooms in, left zooms out, always on from the zoom as it is. The active button's own number
/// shows where it's got to: a ruler popping up over the viewfinder said the same thing again,
/// and looked cheap next to the Camera app's (the user, 2026-12-18). Shared by CATCH and the
/// Lock Screen capture.
struct ZoomDial: ViewModifier {
    let camera: CameraModel
    var vertical = false
    let label: (CGFloat) -> String
    /// Ticks as the zoom crosses onto another lens, and once as the slide takes over.
    let onStop: () -> Void
    /// True while the slide holds the finger and just after, so the button under it ignores
    /// the lift that ends the slide.
    @Binding var engaged: Bool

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

    /// How far the finger travels for the whole zoom range: about the bar's own width.
    static let travel: CGFloat = 228

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(hold)
            .simultaneousGesture(swipe)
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
    }

    /// The zoom follows the finger on a log scale, so 0.5→1 takes as much room as 1→2.
    private func slide(_ distance: CGFloat) {
        let range = camera.zoomRange
        let span = log2(range.upperBound / range.lowerBound)
        guard span > 0 else { return }
        var target = from * pow(2, (distance - origin) / Self.travel * span)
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
        }
    }
}

extension View {
    func zoomDial(camera: CameraModel, vertical: Bool = false, engaged: Binding<Bool>,
                  label: @escaping (CGFloat) -> String, onStop: @escaping () -> Void) -> some View {
        modifier(ZoomDial(camera: camera, vertical: vertical, label: label, onStop: onStop, engaged: engaged))
    }
}
