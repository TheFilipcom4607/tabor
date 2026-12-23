import AVKit
import CoreLocation
import ImageIO
import LockedCameraCapture
import SwiftUI

/// CATCH's camera, cut down to what a locked phone allows. One shot unlocks the phone and opens
/// the app to reveal it; with RAPID on, shots stack up and REVEAL opens them all as cards.
struct CaptureView: View {
    let session: LockedCameraCaptureSession
    private let camera = CameraModel.shared
    @State private var place = ShotPlace()
    @State private var thumbs: [UIImage] = []
    @State private var flash = false
    @State private var capturing = false
    @State private var opening = false
    @State private var focusPoint: CGPoint?
    @State private var focusTask: Task<Void, Never>?
    @State private var shutterDown = false
    @State private var finderFrame: CGRect = .zero
    @State private var bracketGlobal: CGRect = .zero
    @State private var pinchStart: CGFloat?
    /// This screen's camera start, so going away stops only that.
    @State private var started: Int?
    /// Off every time it opens (#114): most locked catches are one bus. The extension can't
    /// read the app's own RAPID setting, and nothing it keeps would outlive the session anyway.
    @State private var rapid = false
    /// Made and warmed up ahead, so the shutter's tap lands with the press, not after it.
    @State private var tap = UIImpactFeedbackGenerator(style: .medium)
    @State private var tick = UISelectionFeedbackGenerator()
    @Namespace private var zoomPill
    /// A slide along the bar has the finger: the button under it mustn't jump to its lens.
    @State private var dialing = false

    private static let yellow = Color(red: 1, green: 0.808, blue: 0)
    /// A plain fill, not frosted glass: over the camera a blur is redone on every frame. The
    /// same grey and rim as the app's `controlGlass`.
    fileprivate static let glass = Color(red: 72 / 255, green: 74 / 255, blue: 80 / 255, opacity: 0.55)
    fileprivate static let glassRim = LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.1)],
                                                     startPoint: .top, endPoint: .bottom)
    private static let scrim = Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255)
    private static let red = Color(red: 0.894, green: 0, blue: 0.169)

    var body: some View {
        ZStack {
            Self.scrim.ignoresSafeArea()
            if camera.status == .running {
                CameraPreview(layer: camera.previewLayer, model: camera) { point, devicePoint in
                    let brackets = bracketGlobal.offsetBy(dx: -finderFrame.minX, dy: -finderFrame.minY)
                    guard brackets.contains(point) else { return }
                    camera.focus(at: devicePoint)
                    withAnimation(.spring(response: 0.3)) { focusPoint = point }
                    focusTask?.cancel()
                    focusTask = Task {
                        try? await Task.sleep(for: .seconds(0.9))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut) { focusPoint = nil }
                    }
                }
                .overlay {
                    if let p = focusPoint {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Self.yellow, lineWidth: 1.5)
                            .frame(width: 64, height: 64)
                            .position(p)
                            .transition(.scale(scale: 1.4).combined(with: .opacity))
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { v in
                        let start = pinchStart ?? camera.zoom
                        if pinchStart == nil {
                            pinchStart = start
                            tick.prepare()
                        }
                        let before = camera.zoom
                        camera.setZoom(start * v.magnification, smooth: false)
                        if camera.zoomStops.contains(where: { (before - $0) * (camera.zoom - $0) < 0 }) {
                            tick.selectionChanged()
                        }
                    }
                    .onEnded { _ in pinchStart = nil })
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { finderFrame = $0 }
                .ignoresSafeArea()
            }

            LinearGradient(stops: [
                .init(color: Self.scrim.opacity(0.8), location: 0),
                .init(color: Self.scrim.opacity(0.05), location: 0.24),
                .init(color: .clear, location: 0.5),
                .init(color: Self.scrim.opacity(0.35), location: 0.72),
                .init(color: Self.scrim.opacity(0.88), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)

            Color.white.opacity(flash ? 0.85 : 0).ignoresSafeArea().allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack {
                    mono("TABOR", size: 12, weight: .semibold, color: Self.yellow)
                    Spacer()
                    rapidToggle
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.top, 6)
                .padding(.horizontal, 20)

                mono(hint, size: 10.5, color: .white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .captureGlass(Capsule())
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                Spacer(minLength: 12)
                ViewfinderBrackets()
                    .opacity(camera.status == .running ? 1 : 0)
                    .overlay { cameraFallback }
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bracketGlobal = $0 }
                    .padding(.horizontal, 20)
                    .allowsHitTesting(camera.status == .failed)
                Spacer(minLength: 12)

                if camera.status == .running && camera.zoomStops.count > 1 { zoomBar.padding(.bottom, 16) }
                HStack {
                    stack
                    Spacer()
                    shutter
                    Spacer()
                    torch
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            tap.prepare()
            tick.prepare()
            started = await camera.start()
            place.start()
        }
        .onDisappear { camera.stop(started: started) }
        // The volume buttons and Camera Control fire the shutter, as in CATCH.
        .onCameraCaptureEvent(isEnabled: camera.status == .running) { event in
            switch event.phase {
            case .began:
                shutterDown = true
                tap.prepare()
            case .ended:
                shutterDown = false
                Task { await shoot() }
            default: shutterDown = false
            }
        }
    }

    private var hint: String {
        if !thumbs.isEmpty { return String(localized: "UNLOCK TO REVEAL \(thumbs.count)") }
        switch camera.status {
        case .running:
            return rapid ? String(localized: "SHOOT AWAY, REVEAL THEM AFTER") : String(localized: "SHOOT, THEN UNLOCK TO REVEAL")
        case .idle:
            return String(localized: "WAKING THE CAMERA")
        case .interrupted:
            return String(localized: "WAITING FOR THE CAMERA")
        case .denied, .unavailable, .failed:
            return String(localized: "THE CAMERA STOPPED")
        }
    }

    @ViewBuilder private var cameraFallback: some View {
        if camera.status == .interrupted || camera.status == .failed || camera.status == .denied || camera.status == .unavailable {
            let symbol = switch camera.status {
            case .denied: "camera.badge.ellipsis"
            case .interrupted: "pause.circle"
            case .failed: "exclamationmark.triangle"
            default: "camera.metering.unknown"
            }
            let message: LocalizedStringKey = switch camera.status {
            case .denied: "CAMERA ACCESS IS OFF"
            case .interrupted: "CAMERA IN USE ELSEWHERE"
            case .failed: "THE CAMERA STOPPED"
            default: "NO CAMERA ON THIS DEVICE"
            }
            VStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.white.opacity(0.4))
                Text(message)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                if camera.status == .failed {
                    Button {
                        Task { await camera.retry() }
                    } label: {
                        Text("Try again")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Self.yellow)
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                            .captureGlass(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// As CATCH's RAPID toggle. Off, each shot goes straight to the unlock.
    private var rapidToggle: some View {
        Button {
            tick.selectionChanged()
            withAnimation(.snappy) { rapid.toggle() }
        } label: {
            Image(systemName: "square.stack.3d.down.right.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(rapid ? .black : .white.opacity(0.78))
                .frame(width: 36, height: 36)
                .captureGlass(Circle(), tint: rapid ? Self.yellow : nil)
                // Hit with a thumb in a hurry: a 60 pt target, the lock icon included, without moving anything.
                .hitArea(top: 12, bottom: 12, leading: 12, trailing: 30)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 6)
        .accessibilityLabel("Rapid fire")
        .accessibilityValue(rapid ? "On" : "Off")
    }

    private var shutter: some View {
        Button {
            Task { await shoot() }
        } label: {
            ZStack {
                Circle().stroke(.white.opacity(0.92), lineWidth: 4).frame(width: 76, height: 76)
                Circle().fill(Self.red).frame(width: 60, height: 60).scaleEffect(shutterDown ? 0.86 : 1)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: shutterDown)
            .contentShape(Circle().inset(by: -12))
        }
        .buttonStyle(CaptureShutterStyle(pressed: $shutterDown) { tap.prepare() })
        .disabled(camera.status != .running)
        .opacity(camera.status == .running ? 1 : 0.4)
        .accessibilityLabel("Catch")
    }

    /// The shots so far; tapping it unlocks the phone and opens the app to reveal them.
    private var stack: some View {
        Button(action: reveal) {
            VStack(spacing: 5) {
                ZStack {
                    let last = Array(thumbs.suffix(3).enumerated())
                    ForEach(last, id: \.offset) { i, img in
                        let back = Double(last.count - 1 - i)
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.white, lineWidth: 2))
                            .rotationEffect(.degrees(back * -7))
                            .offset(x: back * -3, y: back * -2)
                    }
                }
                .frame(width: 50, height: 50)
                .overlay(alignment: .topTrailing) {
                    mono("\(thumbs.count)", size: 11, weight: .bold, color: .black)
                        .padding(.vertical, 2)
                        .padding(.horizontal, 6)
                        .background(Self.yellow, in: Capsule())
                        .offset(x: 8, y: -6)
                        .contentTransition(.numericText())
                }
                Text("Reveal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .opacity(opening ? 0.5 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: thumbs.count)
        }
        .buttonStyle(.plain)
        .opacity(thumbs.isEmpty ? 0 : 1)
        .disabled(thumbs.isEmpty || opening)
        .frame(width: 60)
        .accessibilityLabel("Reveal")
        .accessibilityValue("\(thumbs.count) shots")
    }

    private var torch: some View {
        Button {
            tick.selectionChanged()
            camera.toggleTorch()
        } label: {
            Image(systemName: camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(camera.torchOn ? .black : .white.opacity(0.85))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 50, height: 50)
                .captureGlass(Circle(), tint: camera.torchOn ? Self.yellow : nil)
        }
        .buttonStyle(.plain)
        .opacity(camera.hasTorch ? 1 : 0.35)
        .disabled(!camera.hasTorch)
        .frame(width: 60)
        .accessibilityLabel("Torch")
    }

    /// As CATCH's: one stop per lens, the active one showing the exact zoom.
    private var zoomBar: some View {
        let stops = camera.zoomStops
        let active = stops.last { camera.zoom >= $0 - 0.05 } ?? stops.first ?? 1
        return HStack(spacing: 4) {
            ForEach(stops, id: \.self) { s in
                let on = s == active
                Button {
                    guard !dialing, abs(camera.zoom - s) > 0.01 else { return }
                    tick.selectionChanged()
                    camera.setZoom(s, smooth: true)
                } label: {
                    mono(on ? Self.zoomLabel(camera.zoom) + "×" : Self.zoomLabel(s), size: on ? 12 : 11,
                         weight: on ? .bold : .medium, color: on ? .black : .white.opacity(0.8))
                        .fixedSize()
                        .padding(.horizontal, on ? 4 : 0)
                        .frame(minWidth: on ? 44 : 34, minHeight: on ? 34 : 30)
                        .background {
                            if on {
                                Capsule()
                                    .fill(Self.yellow)
                                    .matchedGeometryEffect(id: "zoomPill", in: zoomPill)
                            }
                        }
                        .contentShape(Capsule())
                        .contentTransition(.numericText())
                        .hitArea(top: 10, bottom: 6, leading: 3, trailing: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom \(Self.zoomLabel(s)) times")
            }
        }
        .padding(3)
        .captureGlass(Capsule())
        .zoomDial(camera: camera, engaged: $dialing, label: Self.zoomLabel) {
            tick.selectionChanged()
        }
        .animation(.snappy(duration: 0.2), value: active)
        .opacity(camera.controlsFullscreen ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: camera.controlsFullscreen)
    }

    /// "0.5", "1", "2.4", "5"; "0,5" in Polish, like the system Camera app.
    private static func zoomLabel(_ z: CGFloat) -> String {
        let r = (z * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : Double(r).formatted(.number.precision(.fractionLength(1)))
    }

    private func mono(_ text: String, size: CGFloat, weight: Font.Weight = .medium, color: Color) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight, design: .monospaced))
            .tracking(size * 0.12)
            .foregroundStyle(color)
    }

    // MARK: - Actions

    private func shoot() async {
        guard !capturing, !opening, camera.status == .running else { return }
        capturing = true
        defer { capturing = false }
        tap.impactOccurred()
        tap.prepare()
        withAnimation(.easeOut(duration: 0.06)) { flash = true }
        let photo = await camera.capture()
        withAnimation(.easeOut(duration: 0.35)) { flash = false }
        guard let data = photo.data else { return }
        let here = place.current
        var shot = LockedShot(date: Date(), latitude: here?.coordinate.latitude,
                              longitude: here?.coordinate.longitude,
                              approximate: here == nil ? nil : place.approximate, angle: Double(photo.angle))
        // Held upright, the app crops to the brackets as CATCH does; sideways it keeps it all.
        if photo.angle == 90, bracketGlobal.width > 0, finderFrame.width > 0 {
            let brackets = bracketGlobal.offsetBy(dx: -finderFrame.minX, dy: -finderFrame.minY)
            shot.crop = brackets.insetBy(dx: -brackets.width * 0.04, dy: -brackets.height * 0.04)
            shot.viewSize = finderFrame.size
        }
        do {
            try shot.save(data, in: session.sessionContentURL)
        } catch {
            return UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        // One shot: it's saved, so straight to Face ID. Cancel it and the stack's REVEAL is still there.
        if !rapid { reveal() }
        let crop = shot.crop, size = shot.viewSize
        let thumb = await Task.detached { Self.thumbnail(data, crop: crop, viewSize: size) }.value
        if let thumb { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { thumbs.append(thumb) } }
    }

    /// What the app will read: upright (UIKit's thumbnails ignored the photo's rotation tag)
    /// and cut to the brackets.
    nonisolated private static func thumbnail(_ data: Data, crop: CGRect?, viewSize: CGSize?) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        if let crop, let viewSize, let r = Viewfinder.region(of: crop, in: viewSize, imageSize: CGSize(width: w, height: h)),
           let cut = image.cropping(to: CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h).integral) {
            image = cut
        }
        return UIImage(cgImage: image)
    }

    /// Unlocks the phone (Face ID) and opens the app, which picks the shots up.
    private func reveal() {
        guard !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            try? await session.openApplication(for: NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture))
        }
    }
}

/// Where the phone is, if TABOR may know: a locked phone can't ask, so this only listens.
@Observable
final class ShotPlace: NSObject, CLLocationManagerDelegate {
    private(set) var latest: CLLocation?
    @ObservationIgnored private let manager = CLLocationManager()

    /// `latest`, if it's from about now. It starts as whatever fix the phone last had, which can
    /// be hours old and across town: a shot taken before a new one arrives would be filed
    /// there. Without one the app asks where you are itself, if it's unlocked soon after.
    var current: CLLocation? {
        guard let latest, latest.timestamp.timeIntervalSinceNow > -120 else { return nil }
        return latest
    }

    var approximate: Bool { manager.accuracyAuthorization == .reducedAccuracy }

    func start() {
        manager.delegate = self
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        latest = manager.location
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        latest = locations.last
    }
}

private struct CaptureGlass<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?

    func body(content: Content) -> some View {
        content
            .background(tint ?? CaptureView.glass, in: shape)
            .overlay(shape.stroke(CaptureView.glassRim.opacity(tint == nil ? 1 : 0), lineWidth: 1))
            .environment(\.colorScheme, .dark)
    }
}

/// Reports press state so the shutter squishes identically to hardware button presses.
private struct CaptureShutterStyle: ButtonStyle {
    @Binding var pressed: Bool
    let onPress: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, down in
                pressed = down
                if down { onPress() }
            }
    }
}

private extension View {
    func captureGlass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        modifier(CaptureGlass(shape: shape, tint: tint))
    }

    func hitArea(top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat) -> some View {
        padding(EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing))
            .contentShape(Rectangle())
            .padding(EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing))
    }
}
