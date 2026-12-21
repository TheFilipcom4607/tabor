import AVFoundation
#if CAPTURE_EXTENSION
import CoreMotion
#endif
import os
import SwiftUI

/// Owns the capture session and takes stills. Numbers are read off the still, not the live
/// preview: reading frames all the time cost battery and heat for a banner nobody needed.
/// One shared instance, so hopping between tabs reuses the configured session.
@Observable
final class CameraModel: NSObject, @unchecked Sendable {
    static let shared = CameraModel()

    /// `unavailable` is no camera at all; `interrupted` is another app or a call holding it;
    /// `failed` is a session that died and wouldn't come back.
    enum Status { case idle, running, denied, unavailable, interrupted, failed }

    private(set) var status: Status = .idle {
        didSet { if status != oldValue { trace("status \(oldValue) → \(status)") } }
    }
    private(set) var torchOn = false
    /// Zoom as the Camera app shows it: 1 = main lens, 0.5 = ultra-wide, 5 = telephoto.
    private(set) var zoom: CGFloat = 1
    /// One stop per physical lens (plus 2× on phones whose main sensor crops cleanly),
    /// e.g. [0.5, 1, 2, 5] on an iPhone 16 Pro.
    private(set) var zoomStops: [CGFloat] = [1]
    private(set) var zoomRange: ClosedRange<CGFloat> = 1...1
    /// Device zoom factor that the UI calls 1× (the main lens on a virtual device).
    @ObservationIgnored private var zoomScale: CGFloat = 1
    /// Camera Control's zoom slider is showing its full overlay; the on-screen zoom
    /// buttons step aside, as in the Camera app.
    private(set) var controlsFullscreen = false
    @ObservationIgnored private var zoomSlider: AVCaptureSlider?
    /// The values Camera Control's zoom slider clicks through.
    @ObservationIgnored private var zoomDetents: [Float] = []

    #if !CAPTURE_EXTENSION
    /// For camera trouble's debug records. Guarded by `lock`.
    var mode: CatchMode {
        get { lock.withLock { _mode } }
        set { lock.withLock { _mode = newValue } }
    }
    @ObservationIgnored private var _mode: CatchMode = .auto
    #endif

    @ObservationIgnored let session = AVCaptureSession()
    /// The viewfinder's picture, for `CameraPreview`. Main thread only.
    @ObservationIgnored let previewLayer = AVCaptureVideoPreviewLayer()
    @ObservationIgnored private let photoOutput = AVCapturePhotoOutput()
    @ObservationIgnored private let sessionQueue = DispatchQueue(label: "tabor.camera.session")
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var configured = false
    /// Only read and written on sessionQueue. Errors and retries can queue behind a start.
    @ObservationIgnored private var lastStart: ContinuousClock.Instant?
    /// CATCH is on screen and wants the camera; recovery only restarts it then. Guarded by `lock`.
    @ObservationIgnored private var _wantsRunning = false
    var wantsRunning: Bool { lock.withLock { _wantsRunning } }
    /// Goes up on every start and stop, so a start that a stop overtook can tell. Guarded by `lock`.
    @ObservationIgnored private var _turn = 0
    @ObservationIgnored private let log = Logger(subsystem: "com.filipmanikowski.tabor", category: "camera")
    @ObservationIgnored private var device: AVCaptureDevice?
    @ObservationIgnored private var photoContinuation: CheckedContinuation<CapturedPhoto, Never>?
    /// The angle the shot in flight was turned to. Only touched on sessionQueue.
    @ObservationIgnored private var photoAngle: CGFloat = 90
    /// Tracks how the phone is held so stills stay upright even though the UI is portrait-only.
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var _captureAngle: CGFloat = 90
    #if CAPTURE_EXTENSION
    @ObservationIgnored private let motion = CMMotionManager()
    #endif
    @ObservationIgnored private var pressureObservation: NSKeyValueObservation?
    /// The phone is running hot: fewer frames. Guarded by `lock`.
    @ObservationIgnored private var _hot = false
    /// Nobody's using the viewfinder (`CameraRest`): fewer frames too. Guarded by `lock`.
    @ObservationIgnored private var _resting = false
    /// Whether the camera in use is on the slow rate; nil until it's been set either way.
    /// Only touched on sessionQueue.
    @ObservationIgnored private var slowed: Bool?
    @ObservationIgnored private var _pressure = "nominal"
    @ObservationIgnored private var _lastCaptureError: String?

    /// Horizon-level rotation for captured frames, in degrees. Guarded by `lock`.
    var captureAngle: CGFloat { lock.withLock { _captureAngle } }
    /// The same angle, for the screen to turn its pieces with the phone (main thread):
    /// 90 upright, 0 with the top to the left, 180 to the right.
    private(set) var held: CGFloat = 90
    /// Why the last `capture()` came back empty, if it did.
    var lastCaptureError: String? { lock.withLock { _lastCaptureError } }
    /// The camera's heat level (for debug mode).
    var pressure: String { lock.withLock { _pressure } }
    /// Last preview notification, only for logging. A stop can go unreported.
    @ObservationIgnored var previewing = false
    @ObservationIgnored weak var previewView: CameraPreview.PreviewView?

    @MainActor
    func freezePreview() {
        guard previewLayer.isPreviewing else { return }
        previewView?.freeze()
    }

    /// A stop and restart can pass without an isPreviewing change. Check the mounted
    /// layer itself so the last shot's blur can't stay up until the next notification.
    @MainActor @discardableResult
    func resumePreview() -> Bool {
        guard wantsRunning, let view = previewView, view.active, view.window != nil,
              previewLayer.superlayer === view.layer, !previewLayer.bounds.isEmpty,
              previewLayer.isPreviewing else { return false }
        view.unfreeze(animated: true)
        return true
    }

    /// Debug builds' camera diary (`CameraLog`); nothing in release or on the Lock Screen.
    private func trace(_ what: @autoclosure () -> String) {
        #if DEBUG && !CAPTURE_EXTENSION
        CameraLog.note(what())
        #endif
    }

    private static func ms(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    // MARK: - Lifecycle

    override init() {
        super.init()
        // Hooked up here, while the session is still empty. Hooking a new layer to a running
        // session made the main thread wait on the camera's own queue: up to 9 s as CATCH
        // opened, and iOS killed the app once (2026-12-01).
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        observeSession()
    }

    func isCurrent(_ turn: Int) -> Bool { lock.withLock { _turn == turn } }

    /// Returns this start's turn, for `stop(started:)`.
    @MainActor @discardableResult
    func start() async -> Int {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { status = .denied; return 0 }
        case .authorized: break
        default: status = .denied; return 0
        }
        let turn = lock.withLock { _wantsRunning = true; _turn += 1; return _turn }
        let angle = captureAngle
        if held != angle { held = angle }
        // A stop that came in meanwhile (the phone locking as the camera starts) wins: starting
        // anyway, or writing this start's "running" over the stop, left a black viewfinder
        // with the shutter lit.
        let asked = Date()
        let result: Status? = await withCheckedContinuation { cont in
            sessionQueue.async {
                let began = Date()
                let result = self.isCurrent(turn) ? self.startSession() : nil
                self.trace("start #\(turn): queued \(Self.ms(since: asked) - Self.ms(since: began)) ms, "
                    + (result.map { "took \(Self.ms(since: began)) ms → \($0)" } ?? "a stop overtook it"))
                cont.resume(returning: result)
            }
        }
        if let result, isCurrent(turn) {
            status = result
            if result == .running { resumePreview() }
        }
        return turn
    }

    /// Builds the session ahead of CATCH asking for it, at launch, so the camera only has to
    /// start (#107). Building it doesn't turn the camera on, so no indicator shows meanwhile.
    func prepare(then done: @escaping @Sendable () -> Void = {}) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        sessionQueue.async {
            _ = self.configure()
            done()
        }
    }

    /// With `started`, only if nothing started the camera since that start: the Lock Screen
    /// keeps the extension's process (and this one camera) between openings, and an old
    /// screen can go away after the next one started it, stopping it under a lit shutter (#119).
    func stop(started: Int? = nil) {
        let mine = lock.withLock {
            if let started, started != _turn { return false }
            _wantsRunning = false
            _turn += 1
            return true
        }
        guard mine else { return trace("stop: a newer start keeps it") }
        let asked = Date()
        sessionQueue.async {
            // A quick return can overtake a stop queued behind session configuration.
            guard !self.wantsRunning || self.device?.torchMode == .on else { return self.trace("stop: superseded") }
            guard self.session.isRunning else { return self.trace("stop: wasn't running") }
            let began = Date()
            self.session.stopRunning()
            self.trace("stop: queued \(Self.ms(since: asked) - Self.ms(since: began)) ms, took \(Self.ms(since: began)) ms")
        }
        Task { @MainActor in self.torchOn = false }
    }

    /// Try again after the camera stopped: build the session from scratch.
    @MainActor
    func retry() async {
        trace("retry: building the session again")
        let requested = ContinuousClock.now
        // A slow stop can hold this queue past the watchdog. Don't tear down a newer
        // session or turn the camera back on after the user has left CATCH.
        let turn = lock.withLock { _turn }
        let rebuild = await withCheckedContinuation { cont in
            sessionQueue.async {
                guard self.isCurrent(turn), !self.started(since: requested) else { return cont.resume(returning: false) }
                self.tearDown()
                cont.resume(returning: true)
            }
        }
        guard rebuild, isCurrent(turn) else { return }
        status = .idle
        await start()
    }

    /// CATCH's watchdog saw no picture come through after a start: build it all again.
    @MainActor
    func rebuild(because why: String) async {
        record(why)
        await retry()
    }

    /// …and none after the rebuild either: say so (THE CAMERA STOPPED, with Try again)
    /// rather than leave a black viewfinder with the shutter lit. A start that comes good
    /// late still puts it back to running.
    @MainActor
    func noPicture() {
        record("still no picture after a rebuild")
        status = .failed
    }

    /// Called on sessionQueue.
    private func startSession() -> Status {
        guard configure() else { return Self.hasCamera ? .failed : .unavailable }
        if !session.isRunning { session.startRunning() }
        if !session.isRunning {
            if session.isInterrupted { return .interrupted }
            // Configured before and won't start: rebuild it once before giving up.
            record("session wouldn't start; rebuilding it")
            tearDown()
            guard configure() else { return .failed }
            session.startRunning()
            guard session.isRunning else { return .failed }
        }
        didStart()
        return .running
    }

    private func didStart() {
        lastStart = .now
        sessionQueue.async { self.addLenses() }
    }

    private func started(since request: ContinuousClock.Instant) -> Bool {
        guard let lastStart else { return false }
        return lastStart > request && session.isRunning
    }

    private static var hasCamera: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    /// Called on sessionQueue. Back to nothing, so `configure()` builds it all again.
    private func tearDown() {
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        session.controls.forEach(session.removeControl)
        session.commitConfiguration()
        zoomSlider = nil
        zoomDetents = []
        rotationObservation = nil
        rotation = nil
        pressureObservation = nil
        device = nil
        slowed = nil
        configured = false
        // A shot in flight won't finish now.
        photoContinuation?.resume(returning: CapturedPhoto(data: nil, angle: photoAngle))
        photoContinuation = nil
        Task { @MainActor in self.torchOn = false }
    }

    #if CAPTURE_EXTENSION
    /// On the Lock Screen the rotation coordinator always said 0° (on its side), however the
    /// phone was held (phone test, 2026-11-01): shots came out sideways and uncropped. Which
    /// way is down comes from the accelerometer instead, which needs no permission.
    private func followGravity() {
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        motion.accelerometerUpdateInterval = 0.2
        motion.startAccelerometerUpdates(to: OperationQueue()) { [weak self] data, _ in
            guard let self, let a = data?.acceleration else { return }
            // Lying flat says nothing about which way up: keep the last angle.
            guard max(abs(a.x), abs(a.y)) > 0.35 else { return }
            // The back camera's angles: 90 upright, 0 with the top to the left, 180 to the
            // right, 270 upside down.
            let angle: CGFloat = abs(a.y) >= abs(a.x) ? (a.y < 0 ? 90 : 270) : (a.x > 0 ? 0 : 180)
            lock.withLock { self._captureAngle = angle }
        }
    }
    #endif

    // MARK: - Recovery

    /// Without these, a session that hit an error stayed stopped until the phone restarted:
    /// nothing started it again, and `configured` kept `start()` from rebuilding it.
    private func observeSession() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
            let posted = ContinuousClock.now
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self?.sessionQueue.async { self?.recover(from: error, posted: posted) }
        }
        center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                .flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            // Going to the background interrupts it too, after CATCH has let go: not news.
            guard wantsRunning else { return self.trace("interrupted while let go: \(reason.map(Self.describe) ?? "unknown reason")") }
            record("interrupted: \(reason.map(Self.describe) ?? "unknown reason")")
            Task { @MainActor in self.status = .interrupted }
        }
        center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            guard wantsRunning else {
                // Left on CATCH when the app went away, iOS paused the camera rather than CATCH
                // stopping it, and it carries on by itself once back: behind BOOK, say, if a
                // widget opened the app there.
                trace("interruption ended while let go")
                return sessionQueue.async { if !self.wantsRunning { self.session.stopRunning() } }
            }
            record("interruption ended")
            sessionQueue.async {
                guard self.wantsRunning else { return }
                // iOS may have resumed the main lens itself. startSession still adds the others.
                let status = self.startSession()
                Task { @MainActor in self.status = status }
            }
        }
        #if DEBUG && !CAPTURE_EXTENSION
        center.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: session, queue: nil) { [weak self] _ in
            self?.trace("session running")
        }
        center.addObserver(forName: AVCaptureSession.didStopRunningNotification, object: session, queue: nil) { [weak self] _ in
            self?.trace("session stopped")
        }
        #endif
    }

    /// Called on sessionQueue.
    private func recover(from error: AVError?, posted: ContinuousClock.Instant) {
        record("runtime error \(error.map { "\($0.code.rawValue): \($0.localizedDescription)" } ?? "unknown")")
        // An error from a failed start can arrive after startSession has already
        // rebuilt the camera. Tearing it down again blanks the new picture.
        if wantsRunning, started(since: posted) { return trace("already running after error") }
        // The media server restarted under us: the session may just need starting again.
        if error?.code == .mediaServicesWereReset, wantsRunning {
            session.startRunning()
            if session.isRunning {
                didStart()
                Task { @MainActor in self.status = .running }
                return
            }
        }
        tearDown()
        guard wantsRunning else { return }
        let status = startSession()
        Task { @MainActor in self.status = status }
    }

    /// Camera trouble goes to the system log, and, in debug mode, gets its own folder, so a
    /// tester's ZIP has it next time the camera dies.
    private func record(_ what: String) {
        log.error("\(what, privacy: .public)")
        trace("trouble: \(what)")
        // The Lock Screen camera has no debug mode: it can't see the app's settings.
        #if !CAPTURE_EXTENSION
        DebugRecord.begin(source: "camera", mode: mode)?.update { $0.error = what }
        #endif
    }

    private static func describe(_ reason: AVCaptureSession.InterruptionReason) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: "in background"
        case .audioDeviceInUseByAnotherClient: "audio in use elsewhere"
        case .videoDeviceInUseByAnotherClient: "camera in use elsewhere"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "several apps in the foreground"
        case .videoDeviceNotAvailableDueToSystemPressure: "system pressure"
        case .sensitiveContentMitigationActivated: "sensitive content"
        @unknown default: "reason \(reason.rawValue)"
        }
    }

    /// Called on sessionQueue.
    private func configure() -> Bool {
        if configured { return true }
        trace("building the session")
        // The main lens on its own: it starts in about half the time the multi-lens camera
        // takes (0.6 s against 1.05 s on an iPhone 16 Pro, #107), and a bus doesn't wait.
        // `addLenses` brings in the others once it's running.
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: cam)
        else { return false }

        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(photoOutput) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        session.addOutput(photoOutput)
        // Every shot asks for .balanced: a .quality pipeline only made the session slower to start.
        photoOutput.maxPhotoQualityPrioritization = .balanced
        session.commitConfiguration()
        use(cam)
        configured = true
        return true
    }

    /// Called on sessionQueue, once the main lens is running: swaps in the multi-lens camera,
    /// so 0.5× and 5× are real lenses. A shot asked for meanwhile waits for the swap.
    private func addLenses() {
        guard wantsRunning, configured, session.isRunning, device?.isVirtualDevice == false,
              let cam = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: cam),
              let old = session.inputs.first
        else { return }
        session.beginConfiguration()
        session.removeInput(old)
        guard session.canAddInput(input) else {
            session.addInput(old)
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        session.commitConfiguration()
        trace("multi-lens camera in")
        // The new camera starts on its own frame rate.
        slowed = nil
        use(cam)
        // The main lens's torch went with it.
        Task { @MainActor in self.torchOn = false }
    }

    /// Called on sessionQueue. Everything that follows the camera in use: zoom stops, focus,
    /// Camera Control's slider, which way up the phone is, and how hot it's running.
    private func use(_ cam: AVCaptureDevice) {
        // A virtual (multi-lens) device hands off between the physical cameras by itself as
        // the zoom factor crosses each switch-over point, so 0.5× really is the ultra-wide
        // and 5× the telephoto — not a digital crop of the main lens.
        let switchOvers = cam.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let hasUltraWide = cam.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        let scale = hasUltraWide ? (switchOvers.first ?? 1) : 1
        var stops = Set(([1] + switchOvers).map { ($0 / scale * 10).rounded() / 10 })
        if hasUltraWide { stops.insert(0.5) }
        // The 48MP main sensor gives a clean 2× crop (like the Camera app); add it when the
        // next lens is further than that.
        if let tele = stops.filter({ $0 > 1 }).min(), tele > 2.5 { stops.insert(2) } else if stops.count == 1 { stops.insert(2) }
        let maxUI = min(cam.maxAvailableVideoZoomFactor / scale, max(stops.max() ?? 1, 2) * 3)
        let minUI = cam.minAvailableVideoZoomFactor / scale
        // A bus pulling away is gone before a pinch gets there (#47): one tap to twice the
        // longest lens (10× on a 5× telephoto), where its number is big enough to read.
        if let longest = stops.max() { stops.insert(min(longest * 2, maxUI)) }

        // Buses are big and far: continuous focus, and start on the main lens (1×).
        try? cam.lockForConfiguration()
        if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
        if cam.isSmoothAutoFocusSupported { cam.isSmoothAutoFocusEnabled = true }
        cam.videoZoomFactor = max(cam.minAvailableVideoZoomFactor, min(scale, cam.maxAvailableVideoZoomFactor))
        cam.unlockForConfiguration()
        zoomScale = scale
        let sortedStops = stops.filter { $0 >= minUI - 0.01 && $0 <= maxUI + 0.01 }.sorted()
        Task { @MainActor in
            self.zoomStops = sortedStops
            self.zoomRange = minUI...max(minUI, maxUI)
            self.zoom = 1
        }
        addZoomControl(range: minUI...max(minUI, maxUI), stops: sortedStops)

        #if CAPTURE_EXTENSION
        followGravity()
        #else
        let coordinator = AVCaptureDevice.RotationCoordinator(device: cam, previewLayer: nil)
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) {
            [weak self] c, _ in
            guard let self else { return }
            let angle = c.videoRotationAngleForHorizonLevelCapture
            lock.withLock { self._captureAngle = angle }
            // The latest angle once on the main thread, not this one: these tasks needn't run in
            // order, and a quick turn there and back could leave the screen on the older one.
            Task { @MainActor in
                guard self.wantsRunning else { return }
                let now = self.captureAngle
                if self.held != now { self.held = now }
            }
        }
        rotation = coordinator
        #endif

        // Apple's advice for a hot camera is fewer frames; the viewfinder stays usable at 15.
        pressureObservation = cam.observe(\.systemPressureState, options: [.initial, .new]) { [weak self] d, _ in
            let level = d.systemPressureState.level
            self?.sessionQueue.async { self?.throttle(level) }
        }

        device = cam
    }

    /// Called on sessionQueue.
    private func throttle(_ level: AVCaptureDevice.SystemPressureState.Level) {
        if level.rawValue != pressure { trace("heat \(level.rawValue)") }
        lock.withLock {
            _pressure = level.rawValue
            _hot = level == .serious || level == .critical || level == .shutdown
        }
        setFrameRate()
    }

    /// The viewfinder at half its frames while nobody's using it. The shutter works the same.
    func rest(_ on: Bool) {
        lock.withLock { _resting = on }
        sessionQueue.async { self.setFrameRate() }
    }

    /// Called on sessionQueue. 15 frames a second while the phone is hot or the viewfinder is
    /// resting, the camera's own rate otherwise.
    private func setFrameRate() {
        let slow = lock.withLock { _hot || _resting }
        guard slow != slowed, let d = device, (try? d.lockForConfiguration()) != nil else { return }
        slowed = slow
        trace(slow ? "frame rate 15" : "frame rate usual")
        let fps: Int32 = 15
        if slow, d.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(fps) }) {
            // Longer frames would let the camera expose for longer in poor light, and blur a
            // moving bus's number: hold exposures to what the usual rate allows.
            let usual = d.activeVideoMaxFrameDuration
            let format = d.activeFormat
            if usual.isValid, usual.seconds > 0,
               usual >= format.minExposureDuration, usual <= format.maxExposureDuration {
                d.activeMaxExposureDuration = usual
            }
            d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: fps)
            d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: fps)
        } else {
            // Invalid restores the format's defaults.
            d.activeVideoMinFrameDuration = .invalid
            d.activeVideoMaxFrameDuration = .invalid
            d.activeMaxExposureDuration = .invalid
        }
        d.unlockForConfiguration()
    }

    // MARK: - Controls

    func toggleTorch() {
        guard let d = device, d.hasTorch else { return }
        let on = !torchOn
        sessionQueue.async {
            try? d.lockForConfiguration()
            d.torchMode = on ? .on : .off
            d.unlockForConfiguration()
        }
        torchOn = on
    }

    var hasTorch: Bool { device?.hasTorch ?? false }

    /// Sets the zoom in Camera-app terms (0.5, 1, 2, 5…). Buttons ramp smoothly; pinch
    /// sets it directly so it tracks the fingers.
    func setZoom(_ value: CGFloat, smooth: Bool, fromControl: Bool = false) {
        guard let d = device else { return }
        let ui = min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
        zoom = ui
        // The slider only takes its own steps: show the nearest.
        if !fromControl, let near = zoomDetents.min(by: { abs($0 - Float(ui)) < abs($1 - Float(ui)) }) {
            zoomSlider?.value = near
        }
        let factor = min(max(ui * zoomScale, d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
        sessionQueue.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if smooth { d.ramp(toVideoZoomFactor: factor, withRate: 12) } else { d.videoZoomFactor = factor }
            d.unlockForConfiguration()
        }
    }

    /// Called on sessionQueue. Camera Control (iPhone 16 and later): a light press and a
    /// swipe zooms, as in the Camera app. Our own slider rather than the system one, so it
    /// stops where the zoom buttons and pinch do instead of running into blurry digital zoom.
    /// It moves in 0.1× steps, because a continuous slider only clicks at the lenses.
    private func addZoomControl(range: ClosedRange<CGFloat>, stops: [CGFloat]) {
        guard session.supportsControls else { return }
        var values = Set(stops.map { Float($0) })
        var v = Float(range.lowerBound)
        while v <= Float(range.upperBound) + 0.001 {
            values.insert((v * 10).rounded() / 10)
            v += 0.1
        }
        let detents = values.sorted()
        let slider = AVCaptureSlider(String(localized: "Zoom"), symbolName: "plus.magnifyingglass", values: detents)
        slider.prominentValues = stops.map { Float($0) }
        slider.localizedValueFormat = "%.1f×"
        slider.value = 1
        slider.setActionQueue(.main) { [weak self] value in
            self?.setZoom(CGFloat(value), smooth: true, fromControl: true)
        }
        zoomDetents = detents
        session.beginConfiguration()
        // The main lens's slider, when the other lenses come in.
        session.controls.forEach(session.removeControl)
        if session.canAddControl(slider) { session.addControl(slider) }
        session.commitConfiguration()
        session.setControlsDelegate(self, queue: sessionQueue)
        zoomSlider = slider
    }

    func focus(at devicePoint: CGPoint) {
        guard let d = device else { return }
        sessionQueue.async {
            try? d.lockForConfiguration()
            // Refocus around the tapped point but keep tracking: the next bus is never
            // at the same distance, so a one-shot focus lock would leave it blurry.
            if d.isFocusPointOfInterestSupported {
                d.focusPointOfInterest = devicePoint
                d.focusMode = d.isFocusModeSupported(.continuousAutoFocus) ? .continuousAutoFocus : .autoFocus
            }
            if d.isExposurePointOfInterestSupported {
                d.exposurePointOfInterest = devicePoint
                d.exposureMode = .continuousAutoExposure
            }
            d.unlockForConfiguration()
        }
    }

    /// Full-resolution JPEG/HEIC data, and the angle it was taken at: read once, here, so a
    /// phone turned as the shutter fires can't crop the shot for the other way round.
    func capture() async -> CapturedPhoto {
        await withCheckedContinuation { cont in
            sessionQueue.async {
                let angle = self.captureAngle
                guard self.session.isRunning, self.photoContinuation == nil else {
                    self.lock.withLock {
                        self._lastCaptureError = self.session.isRunning ? "a capture was already in flight" : "session not running"
                    }
                    cont.resume(returning: CapturedPhoto(data: nil, angle: angle))
                    return
                }
                self.photoContinuation = cont
                self.photoAngle = angle
                if let conn = self.photoOutput.connection(with: .video) {
                    if conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
                }
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = .balanced
                if let d = self.device, d.hasFlash { settings.flashMode = .off }
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }
}

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        lock.withLock {
            _lastCaptureError = error.map { $0.localizedDescription } ?? (data == nil ? "no file data in the photo" : nil)
        }
        sessionQueue.async {
            self.photoContinuation?.resume(returning: CapturedPhoto(data: data, angle: self.photoAngle))
            self.photoContinuation = nil
        }
    }
}

/// What `CameraModel.capture()` took: the photo (nil if it failed) and the horizon-level
/// angle it was turned to, as `captureAngle` (90 upright, 0 with the top to the left).
struct CapturedPhoto: Sendable {
    let data: Data?
    let angle: CGFloat
}

// MARK: - Preview

struct CameraPreview: UIViewRepresentable {
    /// `CameraModel.previewLayer`: one layer, hooked to the session once, moved into each new view.
    let layer: AVCaptureVideoPreviewLayer
    /// CATCH is the active tab. Leaving snapshots the live frame under a soft blur so returning
    /// doesn't flash black while the sensor wakes up (~200–300 ms).
    var active = true
    /// When set, hooks `freeze()` onto the model so `leaveCatch` snapshots before `stop()`.
    var model: CameraModel? = nil
    /// The tap in the view's own points, and the same spot as a device point for focusing.
    var onTap: ((_ point: CGPoint, _ devicePoint: CGPoint) -> Void)? = nil
    /// Frames are reaching the screen, or stopped (and false once the view goes): the session
    /// saying it runs isn't proof, a black viewfinder with the camera light on said so.
    var onPreviewing: ((Bool) -> Void)? = nil

    final class PreviewView: UIView {
        /// Matches `Palette.bg` (`#0B0C0E`); defined directly so `TaborCapture` doesn't need `Theme.swift`.
        static let bgColor = UIColor(red: 0x0B / 255.0, green: 0x0C / 255.0, blue: 0x0E / 255.0, alpha: 1)
        var previewLayer: AVCaptureVideoPreviewLayer!
        var onTap: ((CGPoint, CGPoint) -> Void)?
        var onPreviewing: ((Bool) -> Void)?
        var previewingWatch: NSKeyValueObservation?
        var active = true
        /// Softly blurred snapshot of the last live frame while the camera is stopped off CATCH.
        private var cover: UIView?

        override func layoutSubviews() {
            super.layoutSubviews()
            cover?.frame = bounds
            guard previewLayer.superlayer === layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
        }

        /// Captures the live preview frame behind a soft dark blur before `session.stopRunning()`
        /// clears the preview layer to black.
        func freeze() {
            guard bounds.width > 0, bounds.height > 0, cover == nil else { return }
            let container = UIView(frame: bounds)
            container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.isUserInteractionEnabled = false
            container.backgroundColor = Self.bgColor
            if let snap = snapshotView(afterScreenUpdates: false) {
                snap.frame = container.bounds
                snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(snap)
            }
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
            blur.frame = container.bounds
            blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(blur)
            addSubview(container)
            cover = container
        }

        func unfreeze(animated: Bool) {
            guard let existing = cover else { return }
            cover = nil
            guard animated else {
                existing.removeFromSuperview()
                return
            }
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                existing.alpha = 0
            } completion: { _ in
                existing.removeFromSuperview()
            }
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: self)
            onTap?(p, previewLayer.captureDevicePointConverted(fromLayerPoint: p))
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer = layer
        v.layer.addSublayer(layer)
        v.backgroundColor = PreviewView.bgColor
        v.active = active
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(PreviewView.tapped)))
        v.onTap = onTap
        v.onPreviewing = onPreviewing
        model?.previewView = v
        v.previewingWatch = layer.observe(\.isPreviewing, options: [.initial, .new]) { [weak v] layer, _ in
            DispatchQueue.main.async {
                guard let v, layer.superlayer === v.layer else { return }
                let on = layer.isPreviewing
                if on, v.active { v.unfreeze(animated: true) }
                v.onPreviewing?(on)
            }
        }
        return v
    }

    func updateUIView(_ v: PreviewView, context: Context) {
        let wasActive = v.active
        v.active = active
        v.onTap = onTap
        v.onPreviewing = onPreviewing
        guard layer.superlayer === v.layer else { return }
        if !wasActive, active, layer.isPreviewing {
            v.unfreeze(animated: false)
        }
    }

    static func dismantleUIView(_ v: PreviewView, coordinator: ()) {
        v.previewingWatch = nil
        v.unfreeze(animated: false)
        // A newer view may have the layer already; its picture hasn't gone.
        if v.previewLayer.superlayer === v.layer { v.onPreviewing?(false) }
    }
}

extension CameraModel: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        Task { @MainActor in self.controlsFullscreen = true }
    }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        Task { @MainActor in self.controlsFullscreen = false }
    }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        Task { @MainActor in self.controlsFullscreen = false }
    }
}
