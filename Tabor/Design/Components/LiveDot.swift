import SwiftUI

/// A small dot that breathes (the one in CATCH's hint pill) or blinks when something new comes
/// in (HUNT's, by LIVE). A layer the system animates: through SwiftUI it was redrawn every
/// frame, which was HUNT's whole CPU between two refreshes (about 3%), and a pulsing symbol
/// effect did the same on CATCH (about 5%, for as long as the camera was open).
struct LiveDot: UIViewRepresentable {
    let color: UIColor
    let glows: Bool
    var breathing = false
    /// Blinks once each time this changes. HUNT's dot breathed too, and every frame of it
    /// redrew the glass around it: three quarters of HUNT's drawing with the map left alone.
    var beat: Date? = nil
    @Environment(\.stillDecorations) private var still

    func makeUIView(context: Context) -> DotView { DotView() }

    func updateUIView(_ view: DotView, context: Context) {
        view.set(color: color, glows: glows, breathing: breathing && !still)
        view.beat(beat)
    }

    final class DotView: UIView {
        private var breathing = false
        private var lastBeat: Date?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.shadowOffset = .zero
            layer.shadowRadius = 4
            // The system drops a layer's animations when the app leaves the screen.
            NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func set(color: UIColor, glows: Bool, breathing: Bool) {
            layer.backgroundColor = color.cgColor
            layer.shadowColor = color.cgColor
            layer.shadowOpacity = glows ? 1 : 0
            guard breathing != self.breathing else { return }
            self.breathing = breathing
            restart()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.width / 2
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            restart()
        }

        func beat(_ new: Date?) {
            guard new != lastBeat else { return }
            // Not for the first: that's only the screen opening.
            let blinks = lastBeat != nil && window != nil
            lastBeat = new
            guard blinks else { return }
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 0.15, 1]
            blink.keyTimes = [0, 0.35, 1]
            blink.duration = 0.9
            blink.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut)]
            blink.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
            layer.add(blink, forKey: "blink")
        }

        @objc private func restart() {
            layer.removeAnimation(forKey: "breathe")
            guard breathing, window != nil else { return }
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.35
            breathe.toValue = 1
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // Plenty for a fade this slow and this small.
            breathe.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: 10, preferred: 8)
            layer.add(breathe, forKey: "breathe")
        }
    }
}
