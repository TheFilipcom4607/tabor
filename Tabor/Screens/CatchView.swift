import AVKit
import CoreLocation
import LockedCameraCapture
import PhotosUI
import SwiftData
import SwiftUI

/// Everything the reveal screen needs about a fresh catch.
struct CatchDraft: Identifiable {
    let id = UUID()
    var photo: Data
    var number: Int?
    var modelId: String?
    var line: String?
    /// The line the live feed filled in; re-filled after a correction unless you changed it.
    var autoLine: String?
    /// Models that share the number when nothing could tell them apart: the reveal asks which
    /// one it is instead of guessing (#66). Picking one from here isn't a manual assignment.
    var choices: [VehicleModel] = []
    /// True when the user picked the model themselves — saved as a manual assignment.
    var modelPickedByHand = false
    /// Now for camera shots; the photo's own EXIF date for imports.
    var date = Date()
    /// Camera shots get saved to Photos; imports already live there.
    var fromCamera: Bool
    var geotag: Task<Geotag?, Never>?
    /// Die-cut sticker, generated in the background while the reveal plays.
    var sticker: Task<StickerCut?, Never>?
    /// Screen-sized copy of the photo; decoding the full-res shot on every frame of the
    /// reveal's animations would stutter on device.
    var preview: UIImage?
    /// Debug-mode record for this shot (nil when debug mode is off).
    var debug: DebugRecord?
    /// A coupled tram's other car, added as a catch of its own when this one is stuck.
    var partner: Int?
    /// Numbers to offer for the other car, likeliest first.
    var partnerSuggestions: [CoupledSet.Suggestion] = []
    /// Live vehicles around you at the shutter (fresh camera shots only).
    var nearby: [NearbyVehicle] = []
    /// Every number read in the photo, best first.
    var photoNumbers: Task<[Int], Never>?
    /// The whole read of the photo: where each number is written, for other vehicles in it.
    var photoRead: Task<TextReader.Report, Never>?
    /// Other vehicles read in the photo, offered on the reveal (`AlsoInShot`).
    var alsoInShot: [AlsoInShot.Vehicle] = []
    /// Numbers of those you added: each becomes a catch of its own.
    var alsoAdded: [Int] = []
    /// The camera's mode at the shutter: a works car's code is only asked for outside BUS.
    var mode: CatchMode = .auto
    /// The book just before this catch, which the reveal counts from.
    var book = BookBefore()
    /// An event wrap this vehicle may wear on the catch's date, and what the photo says.
    var wrapFinding: WrapFinding?
    /// The wrap it's caught in: shown by the photo, or confirmed on the reveal's chip.
    var wrap: Wrap?
    /// A camera shot as the sensor took it, before the cut to the brackets: CROP moves the
    /// frame over it when the vehicle ended up outside them.
    var full: FullShot?
    /// Every camera shot's file, until it's in the book: iOS may close the app before then.
    var file: ShotFile?
}

/// What the reveal's check found about a wrap the caught vehicle may wear (`WrapCheck`).
struct WrapFinding: Equatable {
    let wrap: Wrap
    let verdict: WrapVerdict
}

/// The book as it stood at the shutter. The reveal counts from this rather than a live query:
/// once the catch is stuck in, a live count saw it twice (#2 of a vehicle seen once), and
/// recounting the whole book on every frame of the hold stuttered on a busy phone.
struct BookBefore {
    var stats = CollectionStats(sightings: [])
    /// Days in a row, counting this catch's day.
    var streak = 0

    /// The book as it is now, for a catch made on `date`. Counted off the main thread, which
    /// is about to bring the reveal in.
    static func now(for date: Date) async -> BookBefore {
        let rows = await BookState.shared.current()
        return await Task.detached(priority: .userInitiated) {
            BookBefore(stats: CollectionStats(sightings: rows.map(\.record)), streak: Streak.days(rows.map(\.date) + [date]))
        }.value
    }
}

struct CatchView: View, Equatable {
    nonisolated static func == (a: CatchView, b: CatchView) -> Bool { true }

    /// The book's size, for the control tip: counted when CATCH appears, not a live query
    /// of every catch, which slowed the camera's start (#107).
    @State private var catches = 0
    @AppStorage("saveToGallery") private var saveToGallery = true
    @AppStorage("geotag") private var geotag = true
    @AppStorage(DebugRecord.enabledKey) private var debugMode = false
    @AppStorage(CatchControlTip.seenKey) private var controlTipSeen = false
    /// Rapid fire: shots stack up and are dealt out as cards once you finish (#107).
    @AppStorage("rapidFire") private var rapid = false
    @State private var showControlHowTo = false
    @AppStorage(RapidTip.seenKey) private var rapidTipSeen = false
    @State private var showRapidTip = false

    private let camera = CameraModel.shared
    private let live = LiveFleetService.shared
    /// Lets the camera slow down, then stop, while nobody's using it.
    @State private var rest = CameraRest()
    /// Checks a picture comes through after each start (`startCamera`).
    @State private var watchdog: Task<Void, Never>?
    @State private var mode: CatchMode = .auto
    @State private var flash = false
    /// The shot being read, held still in the brackets until the reveal opens: the live
    /// preview carrying on looked like the shutter hadn't fired.
    @State private var frozen: UIImage?
    @State private var pickingPhoto = false
    @State private var pickingPhotos = false
    @State private var pickerItem: PhotosPickerItem?
    /// Rapid fire picks several photos at once.
    @State private var pickerItems: [PhotosPickerItem] = []
    @Environment(\.modelContext) private var context
    @State private var focusPoint: CGPoint?
    @State private var shutterDown = false
    /// Sticking a catch jumps to the Book tab while the reveal is still up; the cover's
    /// dismissal must not wake the camera behind a screen that's gone.
    @State private var visible = false
    /// The viewfinder and the brackets inside it (screen coordinates): shots are cropped to
    /// the brackets, so what you framed is what gets saved.
    @State private var finderFrame: CGRect = .zero
    @State private var bracketGlobal: CGRect = .zero
    /// On a phone: the header and brackets' area (screen coordinates), and the brackets in it
    /// as laid out before it's turned with the phone (`turn`). `bracketGlobal` comes from these.
    @State private var upperGlobal: CGRect = .zero
    /// Which way iOS says the phone is held. It stays upright while the rotation lock is on, and
    /// so do CATCH's pieces; the camera's own angle, which turns the photo, ignores the lock.
    @State private var held = UIDeviceOrientation.portrait
    @State private var bracketUpright: CGRect = .zero
    /// The rapid toggle and modes' width, so SPOTTING beside them can shrink to fit.
    @State private var modesWidth: CGFloat = 0
    /// SPOTTING's width (RAPID's, with DEBUG beside it): on its side, the hint only shares its
    /// row when it fits beside it.
    @State private var spottingWidth: CGFloat = 80
    /// Brief confirmation in the hint pill ("GEOTAG OFF").
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @Namespace private var modePill
    /// Zoom when the current pinch started.
    @State private var pinchStart: CGFloat?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall
    @Environment(\.tabActive) private var onScreen
    @Bindable var router: Router
    @State private var pendingImport = false

    var body: some View {
        ZStack {
            // Full bleed: the camera runs up under the Dynamic Island, like the Camera app.
            viewfinder
                .overlay {
                    if let p = focusPoint {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Palette.yellow, lineWidth: 1.5)
                            .frame(width: 64, height: 64)
                            .position(p)
                            .transition(.scale(scale: 1.4).combined(with: .opacity))
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { finderFrame = $0 }
                .ignoresSafeArea(edges: [.top, .horizontal])

            Color.black.opacity(frozen == nil ? 0 : 0.6)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            LinearGradient(stops: [
                .init(color: Palette.bg.opacity(0.8), location: 0),
                .init(color: Palette.bg.opacity(0.05), location: 0.24),
                .init(color: .clear, location: 0.5),
                .init(color: Palette.bg.opacity(0.35), location: 0.72),
                .init(color: Palette.bg, location: 0.99),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: [.top, .horizontal])
            .allowsHitTesting(false)

            if wide {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        topBar
                            .padding(.top, 6)
                            .padding(.horizontal, 20)
                        hintPill
                            .padding(.top, 14)
                        brackets
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                            .frame(maxHeight: .infinity)
                            .allowsHitTesting(false)
                        controlTip
                            .frame(maxWidth: WideLayout.column, maxHeight: 78, alignment: .bottomLeading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 14)
                    }
                    sideControls
                }
            } else if tall {
                // Upright or half folded: the brackets above the fold, the controls below it,
                // a thumb's reach across rather than out at the edges.
                FoldSplit {
                    VStack(spacing: 0) {
                        topBar
                            .padding(.top, 6)
                            .padding(.horizontal, 20)
                        hintPill
                            .padding(.top, 14)
                        brackets
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                            .frame(maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                } bottom: {
                    VStack(spacing: 0) {
                        Spacer(minLength: 12)
                        controlTip
                            .frame(maxWidth: WideLayout.column, maxHeight: 78, alignment: .bottomLeading)
                            .padding(.horizontal, 20)
                        controls
                            .frame(maxWidth: 460)
                            .padding(.top, 16)
                            .padding(.bottom, 12)
                        Spacer(minLength: 12)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    upper

                    // Fixed slot, so the brackets don't jump when the tip comes and goes. A
                    // card the width of the screen can't turn where it is: it waits out a
                    // sideways phone.
                    controlTip
                        .frame(maxWidth: .infinity, maxHeight: 78, alignment: .bottomLeading)
                        .padding(.horizontal, 20)
                        .opacity(turn == 0 ? 1 : 0)
                        .allowsHitTesting(turn == 0)

                    controls
                        .padding(.top, 16)
                        .padding(.bottom, 16)
                }
                .animation(.spring(response: 0.45, dampingFraction: 0.86), value: turn)
            }

            Color.white.opacity(flash ? 0.85 : 0)
                .ignoresSafeArea(edges: [.top, .horizontal])
                .allowsHitTesting(false)
        }
        .background(Palette.bg.ignoresSafeArea())
        .background { if onScreen { LocationTap(live: live) } }
        .environment(\.overCamera, true)
        .onChange(of: onScreen, initial: true) { _, on in
            if on {
                LaunchTiming.mark("catch")
                CameraLog.note("CATCH on screen")
                visible = true
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
                followTurn()
                Haptics.shared.warmUp()
                // A share that came in during a reveal you left for BOOK waits for CATCH.
                if pendingImport { takePending() }
            } else {
                leaveCatch()
            }
        }
        .task(id: onScreen) {
            guard onScreen else { return }
            camera.mode = mode
            if !router.hasReveal { live.start("camera") }
            await startCamera("CATCH opened")
            // Left again while the camera was starting: the rest watcher would run behind BOOK.
            guard !Task.isCancelled else { return }
            catches = (try? context.fetchCount(FetchDescriptor<Sighting>())) ?? 0
            // Ask for location now, while spotting — never in the middle of a reveal.
            if geotag { LocationService.shared.requestPermission() }
            rest.start()
        }
        .onDisappear { leaveCatch() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if visible { followTurn() }
        }
        .onChange(of: restBusy, initial: true) { _, busy in
            rest.busy = busy
            if !busy { rest.poke() }
        }
        .onChange(of: rest.level) { old, level in
            camera.rest(level != .awake)
            if level == .asleep {
                // The feed and the GPS are only here for the next shot: they rest too.
                camera.stop()
                live.stop("camera")
            } else if old == .asleep, visible, !router.hasReveal, scenePhase == .active {
                // Locking the phone wakes it too (not active counts as busy), but starting the
                // camera on the way out raced the background's stop: coming back is what starts it.
                live.start("camera")
                Task { await startCamera("woke from a rest") }
            } else if old == .asleep {
                CameraLog.note("woke from a rest, no start: visible \(visible), reveal \(router.hasReveal), scene \(scenePhase)")
            }
        }
        // Using a control is using the camera.
        .onChange(of: camera.torchOn) { rest.poke() }
        .onChange(of: mode) { rest.poke() }
        .onChange(of: rapid) { rest.poke() }
        .onChange(of: focusPoint) { rest.poke() }
        .onChange(of: toast) { rest.poke() }
        // The volume buttons (and Camera Control) fire the shutter, as in the Camera app:
        // quicker than finding the button on screen with a bus pulling away. The system
        // only hands them over while the camera runs, so volume works as usual elsewhere.
        .onChange(of: hardwareShutterEnabled) { _, enabled in
            if !enabled { shutterDown = false }
        }
        .onCameraCaptureEvent(isEnabled: hardwareShutterEnabled) { event in
            switch event.phase {
            case .began: shutterDown = true
            case .ended:
                shutterDown = false
                Task { await shoot() }
            default: shutterDown = false
            }
        }
        .onChange(of: scenePhase) { old, phase in
            CameraLog.note("scene \(phase)")
            if phase == .active, visible, !router.hasReveal {
                live.start("camera")
                // An Action Button start can capture an inactive scene in the watchdog task.
                if camera.wantsRunning { watch() }
            }
            // On the way back in rather than once active: the app is in front for a third to
            // half a second before it's active, and the camera takes about a quarter to start.
            if old == .background, phase != .background, !router.hasReveal, visible {
                Task { await startCamera("back to the app") }
            }
            if phase == .background {
                watchdog?.cancel()
                camera.stop()
                live.stop("camera")
            }
        }
        .onChange(of: router.incomingPhotos, initial: true) { takePending() }
        .onChange(of: router.capturing || router.finishing) { _, busy in
            guard !busy, !router.hasReveal else { return }
            if pendingImport { takePending() }
            // Back on CATCH while a rapid fire shot was still being cut: the start on the way
            // in was turned down, so it happens now.
            if visible, scenePhase != .background, rest.level != .asleep, !camera.wantsRunning {
                Task { await startCamera("shot done") }
            }
        }
        .onChange(of: picking) { _, busy in
            guard !busy else { return }
            Task {
                await Task.yield()
                guard !picking, router.canCapture else { return }
                if pendingImport { takePending() }
                if visible, scenePhase != .background, !camera.wantsRunning {
                    await startCamera("picker dismissed")
                }
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $pickerItem, matching: .images)
        .photosPicker(isPresented: $pickingPhotos, selection: $pickerItems, maxSelectionCount: 30,
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            guard router.canCapture else {
                pickerItem = nil
                return
            }
            router.capturing = true
            // The picker is still sliding away; a reveal presented under it comes out laid out
            // with no safe area (header under the status bar), for as long as it's up.
            let pickerGone = ContinuousClock.now + .milliseconds(600)
            Task {
                defer { router.capturing = false }
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await begin(with: data, fromCamera: false, presentAfter: pickerGone)
                } else {
                    Haptics.shared.nope()
                    DebugRecord.begin(source: "import", mode: mode)?.update { $0.error = "couldn't load the picked photo" }
                }
                pickerItem = nil
            }
        }
        .sheet(isPresented: $showControlHowTo) { CatchControlHowTo() }
        .sheet(isPresented: $showRapidTip) { RapidTipSheet() }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            guard router.canCapture else {
                pickerItems = []
                return
            }
            router.finishing = true
            let pickerGone = ContinuousClock.now + .milliseconds(600)
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        addImport(data)
                    } else {
                        Haptics.shared.nope()
                        DebugRecord.begin(source: "import", mode: mode)?.update { $0.error = "couldn't load the picked photo" }
                    }
                }
                try? await Task.sleep(until: pickerGone)
                router.finishing = false
                await finishBurst()
                pickerItems = []
            }
        }
        .fullScreenCover(item: $router.cards, onDismiss: revealClosed) { c in
            BurstRevealView(cards: c, reread: { old, cropped in await reread(old, cropped: cropped) })
                .windowControlsClearance()
        }
        .fullScreenCover(item: $router.draft, onDismiss: revealClosed) { d in
            RevealView(draft: d, reread: { old, cropped in await reread(old, cropped: cropped) })
                .windowControlsClearance()
        }
    }

    // MARK: - Pieces

    @ViewBuilder private var frozenShot: some View {
        if let frozen {
            Image(uiImage: frozen)
                .resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .padding(18)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                .transition(.scale(scale: 1.04).combined(with: .opacity))
                .accessibilityElement()
                .accessibilityLabel(Text("READING THE NUMBER…"))
        }
    }

    private var noCameraSymbol: String {
        switch camera.status {
        case .denied: "camera.badge.ellipsis"
        case .interrupted: "pause.circle"
        case .failed: "exclamationmark.triangle"
        default: "camera.metering.unknown"
        }
    }

    private var noCameraText: LocalizedStringKey {
        switch camera.status {
        case .denied: "CAMERA ACCESS IS OFF"
        case .interrupted: "CAMERA IN USE ELSEWHERE"
        case .failed: "THE CAMERA STOPPED"
        default: "NO CAMERA ON THIS DEVICE"
        }
    }

    /// Starts the camera and makes sure a picture comes through. Once (2026-11-16) a camera
    /// woken from a rest came back with its light on and the viewfinder black, and stayed so
    /// until CATCH was left. If nothing's drawn a few seconds on, the session is built again
    /// from scratch; if that draws nothing either, CATCH says the camera stopped (with Try
    /// again) instead of showing black.
    private func startCamera(_ why: String) async {
        guard router.canCapture, !picking, router.tab == .catchTab, scenePhase != .background else {
            LaunchTiming.cancel()
            return
        }
        HangLog.mark("camera: \(why)")
        CameraLog.note("start: \(why)")
        watch()
        let turn = await camera.start()
        guard camera.isCurrent(turn) else { return }
        if camera.status == .running { LaunchTiming.mark("running") } else { LaunchTiming.cancel() }
    }

    private func watch(rebuilt: Bool = false) {
        watchdog?.cancel()
        watchdog = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, wantsPicture, !camera.resumePreview() else { return }
            if rebuilt {
                camera.noPicture()
            } else {
                await camera.rebuild(because: "no picture 5 s after a start (status \(camera.status))")
                if !Task.isCancelled { watch(rebuilt: true) }
            }
        }
    }

    /// The viewfinder should be showing the camera now. Idle counts, for a start stuck before
    /// it could say how it went; not while the camera permission prompt waits on someone, nor
    /// once a shot has stopped it for the reveal (the read takes a second before `draft` is set,
    /// and the camera was rebuilt behind the reveal for nothing).
    private var wantsPicture: Bool {
        visible && scenePhase == .active && !router.hasReveal && rest.level != .asleep
            && camera.wantsRunning
            && (camera.status == .running || camera.status == .idle)
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    /// The camera stopped itself after a while of nobody using it; a tap or a lift wakes it.
    private var asleep: Bool { rest.level == .asleep && camera.status == .running }

    /// Nothing for the camera to rest from: a shot being read, a reveal up, no camera running.
    private var restBusy: Bool {
        !onScreen || picking || !router.canCapture || camera.status != .running || scenePhase != .active
    }

    private func leaveCatch() {
        guard visible else { return }
        let t = CACurrentMediaTime()
        LaunchTiming.cancel()
        HangLog.mark("leave CATCH")
        CameraLog.note("CATCH off screen")
        camera.freezePreview()
        visible = false
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        watchdog?.cancel()
        rest.stop()
        camera.rest(false)
        camera.stop()
        live.stop("camera")
        TabTiming.step("leaveCatch", since: t)
    }

    /// Manual number-to-model overrides, fetched only when reading a shot rather than held as a
    /// live `@Query` on CATCH.
    private func manualMap() -> [Int: String] {
        ((try? context.fetch(FetchDescriptor<ManualAssignment>())) ?? []).map
    }

    private var resting: some View {
        ZStack {
            Palette.bg
            let sign = VStack(spacing: 14) {
                Image(systemName: "moon.zzz")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Palette.faint)
                Mono("THE CAMERA IS RESTING", size: 11, color: Palette.sub)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            if tall {
                FoldSplit { sign } bottom: { Color.clear }
            } else {
                sign.rotationEffect(.degrees(turn))
                    .animation(.spring(response: 0.45, dampingFraction: 0.86), value: turn)
                    .padding(.top, portraitOverlayTopPadding)
                    .padding(.bottom, portraitOverlayBottomPadding)
                    .padding(.trailing, wide ? Self.sideColumn : 0)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { rest.poke() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wake the camera")
        .accessibilityAddTraits(.isButton)
    }

    private var portraitOverlayTopPadding: CGFloat {
        guard !wide, !tall else { return 0 }
        return max(upperGlobal.minY - finderFrame.minY, 0) + 72
    }

    private var portraitOverlayBottomPadding: CGFloat {
        guard !wide, !tall else { return 0 }
        guard finderFrame.height > 0, upperGlobal.height > 0 else { return 180 }
        return max(finderFrame.maxY - upperGlobal.maxY, 150)
    }

    @ViewBuilder private var viewfinder: some View {
        switch camera.status {
        case .running where asleep:
            resting
        case .running:
            CameraPreview(layer: camera.previewLayer, active: onScreen, model: camera, onTap: { point, devicePoint in
                // Only inside the brackets: a hurried tap that just misses the shutter or a
                // zoom button used to refocus on whatever was behind it and spoil the shot.
                let brackets = bracketGlobal.offsetBy(dx: -finderFrame.minX, dy: -finderFrame.minY)
                guard brackets.contains(point) else { return }
                camera.focus(at: devicePoint)
                withAnimation(.spring(response: 0.3)) { focusPoint = point }
                Task {
                    try? await Task.sleep(for: .seconds(0.9))
                    withAnimation(.easeOut) { focusPoint = nil }
                }
            }, onPreviewing: { on in
                if on != camera.previewing { CameraLog.note(on ? "picture on screen" : "picture gone") }
                camera.previewing = on
            })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { v in
                    rest.poke()
                    let start = pinchStart ?? camera.zoom
                    if pinchStart == nil { pinchStart = start }
                    let before = camera.zoom
                    camera.setZoom(start * v.magnification, smooth: false)
                    // Click as the zoom crosses onto another lens.
                    if camera.zoomStops.contains(where: { (before - $0) * (camera.zoom - $0) < 0 }) { Haptics.shared.tick() }
                }
                .onEnded { _ in pinchStart = nil })
        case .idle:
            Palette.bg
        case .denied, .unavailable, .interrupted, .failed:
            ZStack {
                Palette.bg
                // Centred on the brackets: clear of the side column on a wide screen, above
                // the fold on a tall one.
                if tall {
                    FoldSplit { noCamera } bottom: { Color.clear }
                } else {
                    noCamera
                        .rotationEffect(.degrees(turn))
                        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: turn)
                        .padding(.top, portraitOverlayTopPadding)
                        .padding(.bottom, portraitOverlayBottomPadding)
                        .padding(.trailing, wide ? Self.sideColumn : 0)
                }
            }
        }
    }

    /// Why there's no camera, with the way round it.
    private var noCamera: some View {
        VStack(spacing: 14) {
            Image(systemName: noCameraSymbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Palette.faint)
            Mono(noCameraText, size: 11, color: Palette.sub)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if camera.status == .denied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Text("Open Settings")
                        .font(TaborFont.grotesk(14, 600))
                        .foregroundStyle(Palette.yellow)
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                        .controlGlass(Capsule(), interactive: true)
                }
                .buttonStyle(StickerPressStyle())
            }
            if camera.status == .failed {
                Button {
                    Task { await camera.retry() }
                } label: {
                    Text("Try again")
                        .font(TaborFont.grotesk(14, 600))
                        .foregroundStyle(Palette.yellow)
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                        .controlGlass(Capsule(), interactive: true)
                }
                .buttonStyle(StickerPressStyle())
            }
            let importPill = Text(String(localized: "IMPORT A PHOTO INSTEAD").sentenceCased)
                .font(TaborFont.grotesk(14, 700))
                .foregroundStyle(Palette.bg)
                .padding(.horizontal, 20)
                .frame(height: 44)
                .background(Palette.yellow, in: Capsule())
            Button {
                openPicker()
            } label: {
                importPill
            }
            .buttonStyle(StickerPressStyle())
            .disabled(!router.canCapture)
        }
    }

    @ViewBuilder private var controlTip: some View {
        if !rapidTipSeen, catches > 0 {
            // Only for people who had TABOR before rapid fire: the intro shows it to the rest.
            RapidTipCard {
                showRapidTip = true
                rapidTipSeen = true
            } dismiss: {
                withAnimation(.snappy) { rapidTipSeen = true }
            }
        } else if !controlTipSeen, catches >= CatchControlTip.afterCatches {
            CatchControlTipCard {
                showControlHowTo = true
                controlTipSeen = true
            } dismiss: {
                withAnimation(.snappy) { controlTipSeen = true }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            spottingLabel
            Spacer()
            modeControls
        }
    }

    /// SPOTTING or RAPID, and DEBUG beside it when that's on.
    private var spottingLabel: some View {
        HStack(spacing: 8) {
            // Short, beside the toggle and the modes on a 390 pt phone in Polish.
            Mono(rapid ? "RAPID" : "SPOTTING", size: 12, spacing: 0.16, color: rapid ? Palette.yellow : .white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.opacity)
            if debugMode {
                Mono("DEBUG", size: 9.5, weight: 700, spacing: 0.1, color: .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(Palette.red, in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }

    /// The rapid fire toggle and the modes.
    private var modeControls: some View {
        HStack(spacing: 8) {
            rapidToggle
            // One segmented control with a highlight that slides between modes.
            HStack(spacing: 0) {
                ForEach(CatchMode.allCases, id: \.self) { m in
                    let on = m == mode
                    Button {
                        guard !on else { return }
                        Haptics.shared.tick()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { mode = m }
                        camera.mode = m
                    } label: {
                        Text(m.name.sentenceCased)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(on ? Palette.bg : .white.opacity(0.78))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background {
                                if on { Capsule().fill(Palette.yellow).matchedGeometryEffect(id: "mode", in: modePill) }
                            }
                            .contentShape(Capsule())
                            .hitArea(top: 6, bottom: 6, sides: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .frame(height: Self.barHeight)
            .controlGlass(Capsule(), interactive: true)
            .fixedSize()
        }
    }

    private var hintPill: some View {
        hintCapsule(fitting: nil)
            .padding(.horizontal, 20)
    }

    /// The hint pill; given a width, kept to one line within it, the words shrinking to fit.
    private func hintCapsule(fitting width: CGFloat?) -> some View {
        let text = toast ?? hint
        return HStack(spacing: 7) {
            LiveDot(color: .white, glows: false, breathing: onScreen && camera.status == .running && !asleep && !router.hasReveal)
                .frame(width: 5.5, height: 5.5)
            Text(text)
                .font(TaborFont.mono(10.5, 500))
                .em(0.12, size: 10.5)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .contentTransition(.opacity)
        }
        .padding(.vertical, 6)
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .controlGlass(Capsule())
        .animation(.easeInOut(duration: 0.2), value: text)
        .frame(maxWidth: width)
    }

    // A 3:2 landscape frame, like a photo: the shot is cropped to it.
    private var brackets: some View {
        bracketFrame
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bracketGlobal = $0 }
    }

    private var bracketFrame: some View {
        ViewfinderBrackets()
            .opacity(camera.status == .running && !asleep ? 1 : 0)
            .overlay { frozenShot }
            .aspectRatio(3 / 2, contentMode: .fit)
    }

    /// How far CATCH's pieces turn to stay upright for a phone held on its side. The screen
    /// itself stays portrait, like the Camera app's: the header and the brackets turn as one
    /// (still a 3:2 landscape frame, the way the phone is held), and every label and icon
    /// below turns where it is. Foldables keep their own layouts.
    private var turn: Double {
        guard !wide, !tall else { return 0 }
        switch held {
        // The phone's top to the left, then to the right.
        case .landscapeLeft: return 90
        case .landscapeRight: return -90
        default: return 0
        }
    }

    /// Lying flat says nothing about which way up it is: the last one stays.
    private func followTurn() {
        let now = UIDevice.current.orientation
        if now.isPortrait || now.isLandscape, now != held { held = now }
    }

    private static let upright = "catchUpright"

    /// A phone's header, hint and brackets, laid out the way the phone is held: across the
    /// screen upright, along its length on its side, then turned to match.
    private var upper: some View {
        GeometryReader { g in
            let side = turn != 0
            let size = side ? CGSize(width: g.size.height, height: g.size.width) : g.size
            // On its side the hint goes up in SPOTTING's row, centred, if that leaves it room
            // enough clear of SPOTTING (most phones); on a narrow one, in a row of its own.
            let besideRoom = size.width - 2 * (20 + spottingWidth + 12)
            let beside = side && besideRoom >= Self.hintBesideMin
            let box = Self.bracketBox(in: size, side: side, hintBeside: beside)
            // One of each piece, whichever way the phone is held, each placed for it: turning
            // the phone slides them from one place to the other instead of swapping layouts.
            ZStack(alignment: .topLeading) {
                measuredBrackets
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)

                spottingLabel
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { spottingWidth = $0 }
                    .frame(height: Self.barHeight)
                    .frame(maxWidth: side ? 160 : max(size.width - 48 - modesWidth, 60), alignment: .leading)
                    .padding(.top, 6)
                    .padding(.leading, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                // Upright, beside SPOTTING; on its side, down in the bottom-left corner.
                modeControls
                    .frame(height: Self.barHeight)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { modesWidth = $0 }
                    .padding(side ? EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 0)
                                  : EdgeInsets(top: 6, leading: 0, bottom: 0, trailing: 20))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side ? .bottomLeading : .topTrailing)

                // Centred over the brackets, whichever way the phone is held. Kept to one line within
                // the available width so long Polish hints/toasts never overflow the edges.
                hintCapsule(fitting: max(beside ? besideRoom : size.width - 40, 0))
                    .frame(height: Self.barHeight)
                    .padding(.top, Self.hintTop(side: side, beside: beside))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(.named(Self.upright))
            .rotationEffect(.degrees(turn))
            .frame(width: g.size.width, height: g.size.height)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            upperGlobal = $0
            placeBrackets()
        }
        .onChange(of: turn) { placeBrackets() }
    }

    /// The header rows' height: SPOTTING, the modes, and the hint pill's slot.
    private static let barHeight: CGFloat = 36

    /// The hint's slot. Upright, under SPOTTING and the modes. On its side, up in SPOTTING's
    /// row by the screen's edge, so the brackets below get that height too; or, where that
    /// row is too narrow, just under it.
    private static func hintTop(side: Bool, beside: Bool) -> CGFloat {
        side ? (beside ? 6 : 6 + barHeight) : 6 + barHeight + 8
    }

    /// The least room beside SPOTTING the hint takes before it gets a row of its own: about
    /// the shortest hint, at the smallest size it shrinks to.
    private static let hintBesideMin: CGFloat = 200

    /// Where the 3:2 brackets go in `upper`'s area, as laid out before it's turned. Upright:
    /// as wide as the screen allows, centred below the header. On its side: from just under
    /// the hint down to just above the modes in the corner, as big as that leaves room for.
    /// (A 402 × 874 pt iPhone held sideways: about 444 × 296 pt, the hint centred over it.)
    private static func bracketBox(in size: CGSize, side: Bool, hintBeside: Bool) -> CGRect {
        let top = hintTop(side: side, beside: hintBeside) + barHeight + (side ? 8 : 12)
        let bottom: CGFloat = side ? size.height - 10 - barHeight - 10 : size.height - 12
        let room = max(bottom - top, 40)
        let width = min(size.width - 40, room * 3 / 2)
        let height = width * 2 / 3
        return CGRect(x: (size.width - width) / 2, y: top + (room - height) / 2, width: width, height: height)
    }

    /// The brackets, measured where they're laid out, before `upper` turns them.
    private var measuredBrackets: some View {
        bracketFrame
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.upright)) } action: {
                bracketUpright = $0
                placeBrackets()
            }
            .allowsHitTesting(false)
    }

    /// Where the brackets are on screen once `upper` is turned: the shot's crop and the
    /// tap-to-focus area follow them.
    private func placeBrackets() {
        guard upperGlobal.width > 0, bracketUpright.width > 0 else { return }
        let side = turn != 0
        let laid = side ? CGSize(width: upperGlobal.height, height: upperGlobal.width) : upperGlobal.size
        let dx = bracketUpright.midX - laid.width / 2, dy = bracketUpright.midY - laid.height / 2
        // A quarter turn clockwise takes (x, y) to (−y, x) on a screen whose y runs down.
        let (x, y): (CGFloat, CGFloat) = turn > 0 ? (-dy, dx) : turn < 0 ? (dy, -dx) : (dx, dy)
        let w = side ? bracketUpright.height : bracketUpright.width
        let h = side ? bracketUpright.width : bracketUpright.height
        bracketGlobal = CGRect(x: upperGlobal.midX + x - w / 2, y: upperGlobal.midY + y - h / 2, width: w, height: h)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            HStack(spacing: 0) {
                geotagToggle
                Spacer(minLength: 4)
                if showsZoom { CatchZoomBar(camera: camera, turn: turn) { rest.poke() } }
                Spacer(minLength: 4)
                galleryToggle
            }

            HStack {
                importOrStack
                Spacer()
                shutter
                Spacer()
                torch
            }
        }
        .padding(.horizontal, 28)
    }

    /// An opened foldable: the controls in a column down the side, like the Camera app held
    /// sideways, so the brackets get the whole width of the screen beside them.
    private var sideControls: some View {
        VStack(spacing: 0) {
            geotagToggle
            Spacer(minLength: 12)
            VStack(spacing: 12) {
                torch
                if showsZoom { CatchZoomBar(camera: camera, turn: turn, vertical: true) { rest.poke() } }
            }
            shutter
                .padding(.vertical, 14)
            importOrStack
            Spacer(minLength: 12)
            galleryToggle
        }
        .padding(.vertical, 16)
        .frame(width: Self.sideColumn)
        .frame(maxHeight: .infinity)
        // Darker towards the edge, so the controls read over a bright street.
        .background {
            LinearGradient(colors: [Palette.bg.opacity(0), Palette.bg.opacity(0.7)],
                           startPoint: .leading, endPoint: .trailing)
                .ignoresSafeArea(edges: [.top, .trailing])
                .allowsHitTesting(false)
        }
    }

    private static let sideColumn: CGFloat = 116

    private var showsZoom: Bool { camera.status == .running && camera.zoomStops.count > 1 }

    private var geotagToggle: some View {
        settingToggle($geotag, name: String(localized: "GEOTAG"), on: "location.fill", off: "location.slash.fill")
    }

    private var galleryToggle: some View {
        settingToggle($saveToGallery, name: String(localized: "SAVE TO PHOTOS"), on: "photo.badge.arrow.down.fill", off: "photo.badge.arrow.down")
    }

    private var importButton: some View {
        Button {
            openPicker()
        } label: {
            importIcon
        }
        .buttonStyle(StickerPressStyle())
        .disabled(!router.canCapture)
        .accessibilityLabel(rapid ? "Import photos" : "Import a photo")
    }

    private func pauseCamera() {
        guard camera.wantsRunning else { return }
        watchdog?.cancel()
        camera.freezePreview()
        camera.stop()
    }

    private func openPicker() {
        guard router.canCapture, !picking else { return }
        pauseCamera()
        if rapid { pickingPhotos = true } else { pickingPhoto = true }
    }

    private var importIcon: some View {
        Image(systemName: rapid ? "photo.stack" : "photo.on.rectangle.angled")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .contentTransition(.symbolEffect(.replace))
            .rotationEffect(.degrees(turn))
            .frame(width: 50, height: 50)
            .controlGlass(Circle(), interactive: true)
    }

    /// The import button, or once rapid fire has shots waiting, the stack of them: tap it
    /// to finish and deal them out.
    private var importOrStack: some View {
        Group {
            if router.burst.isEmpty { importButton } else { burstStack }
        }
        .frame(width: 60)
    }

    private var burstStack: some View {
        let burst = router.burst
        let thumbs = Array(burst.shots.suffix(3).enumerated())
        return Button {
            Task { await finishBurst() }
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    ForEach(thumbs, id: \.element.id) { i, shot in
                        let back = Double(thumbs.count - 1 - i)
                        Group {
                            if let img = shot.thumb {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color(hex: 0x1A1D22)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.white, lineWidth: 2))
                        .rotationEffect(.degrees(back * -7))
                        .offset(x: back * -3, y: back * -2)
                    }
                }
                .frame(width: 50, height: 50)
                .overlay(alignment: .topTrailing) {
                    Mono("\(burst.count)" as String, size: 11, weight: 700, spacing: 0, color: Palette.bg)
                        .padding(.vertical, 2)
                        .padding(.horizontal, 6)
                        .background(Palette.yellow, in: Capsule())
                        .offset(x: 8, y: -6)
                        .contentTransition(.numericText())
                }
                Text("Finish")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            // The pile and its Finish label turn together, as one label.
            .rotationEffect(.degrees(turn))
            .opacity(router.canCapture ? 1 : 0.5)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: burst.count)
        }
        .buttonStyle(StickerPressStyle())
        .disabled(!router.canCapture)
        .accessibilityLabel("Finish")
        .accessibilityValue("\(burst.count) shots")
    }

    private var rapidToggle: some View {
        Button {
            Haptics.shared.tick()
            withAnimation(.snappy) { rapid.toggle() }
            let name = String(localized: "RAPID FIRE")
            showToast(rapid ? String(localized: "\(name) ON") : String(localized: "\(name) OFF"))
        } label: {
            Image(systemName: "square.stack.3d.down.right.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(rapid ? Palette.bg : .white.opacity(0.78))
                .frame(width: 36, height: 36)
                .controlGlass(Circle(), tint: rapid ? Palette.yellow : nil, interactive: true)
                .hitArea(top: 6, bottom: 6, sides: 2)
        }
        .buttonStyle(StickerPressStyle())
        .accessibilityLabel("Rapid fire")
        .accessibilityValue(rapid ? "On" : "Off")
    }

    private var shutter: some View {
        Button {
            if asleep { return rest.poke() }
            Task { await shoot() }
        } label: {
            ZStack {
                Circle().stroke(.white.opacity(0.92), lineWidth: 4)
                    .frame(width: 76, height: 76)
                Circle().fill(Palette.red)
                    .frame(width: 60, height: 60)
                    .scaleEffect(shutterDown ? 0.86 : 1)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: shutterDown)
            // Hit in a hurry without looking: a 100 pt target around the 76 pt ring.
            .contentShape(Circle().inset(by: -12))
        }
        .buttonStyle(ShutterStyle(pressed: $shutterDown))
        .disabled(!router.canCapture || camera.status != .running)
        .opacity(router.finishing || camera.status != .running ? 0.4 : asleep ? 0.55 : 1)
        .accessibilityLabel("Catch")
    }

    private var torch: some View {
        Button {
            Haptics.shared.tick()
            camera.toggleTorch()
        } label: {
            Image(systemName: camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(camera.torchOn ? Palette.bg : .white.opacity(0.85))
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(turn))
                .frame(width: 50, height: 50)
                .controlGlass(Circle(), tint: camera.torchOn ? Palette.yellow : nil, interactive: true)
        }
        .buttonStyle(StickerPressStyle())
        .frame(width: 60)
        .opacity(camera.hasTorch ? 1 : 0.35)
        .disabled(!camera.hasTorch)
        .accessibilityLabel("Torch")
        .accessibilityValue(camera.torchOn ? "On" : "Off")
    }

    /// "0.5", "1", "2.4", "5".
    static func zoomLabel(_ z: CGFloat) -> String {
        let r = (z * 10).rounded() / 10
        // "0.5", or "0,5" in Polish, like the system Camera app.
        return r == r.rounded() ? String(Int(r)) : Double(r).formatted(FloatingPointFormatStyle<Double>(locale: .app).precision(.fractionLength(1)))
    }

    /// Icon toggle for a capture setting; the hint pill confirms which way it went.
    private func settingToggle(_ value: Binding<Bool>, name: String, on: String, off: String) -> some View {
        let isOn = value.wrappedValue
        return Button {
            Haptics.shared.tick()
            value.wrappedValue.toggle()
            showToast(value.wrappedValue ? String(localized: "\(name) ON") : String(localized: "\(name) OFF"))
        } label: {
            Image(systemName: isOn ? on : off)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? Palette.green : .white.opacity(0.5))
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(turn))
                .frame(width: 36, height: 36)
                .controlGlass(Circle(), interactive: true)
                .overlay(Circle().stroke(Palette.green.opacity(isOn ? 0.35 : 0)))
                .hitArea(top: 6, bottom: 6, sides: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name.sentenceCased)
        .accessibilityValue(isOn ? "On" : "Off")
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    private var hint: String {
        // The full-res read (and tile pass) can take a second or two on device.
        if router.finishing, router.burst.reading > 0 { return String(localized: "READING \(router.burst.reading) MORE…") }
        if router.capturing, !rapid { return String(localized: "READING THE NUMBER…") }
        switch camera.status {
        case .running where asleep: return String(localized: "TAP OR LIFT THE PHONE TO WAKE IT")
        case .running: break
        case .idle: return String(localized: "WAKING THE CAMERA")
        case .interrupted: return String(localized: "WAITING FOR THE CAMERA")
        default: return String(localized: "IMPORT A SHOT TO CATCH IT")
        }
        if rapid {
            return router.burst.isEmpty ? String(localized: "SHOOT AWAY, REVEAL THEM AFTER") : String(localized: "TAP FINISH TO REVEAL THEM")
        }
        return String(localized: "GET THE WHOLE VEHICLE IN FRAME")
    }

    // MARK: - Actions

    private var picking: Bool {
        pickingPhoto || pickingPhotos || pickerItem != nil || !pickerItems.isEmpty
    }

    private var hardwareShutterEnabled: Bool {
        onScreen && !router.hasReveal && !router.finishing && !picking && camera.status == .running && scenePhase == .active
    }

    private func shoot() async {
        guard router.canCapture else { return }
        router.capturing = true
        defer { router.capturing = false }
        // The feed polls slowly on this screen; top it up for the next shot if it's aging.
        if live.fresh(maxAge: 20) == nil { Task { await live.refresh() } }
        Haptics.shared.shutter()
        withAnimation(.easeOut(duration: 0.06)) { flash = true }
        // The brackets as they were at the shutter: they slide about if the phone turns now.
        let bracketsAtShutter = bracketGlobal, finderAtShutter = finderFrame, turnAtShutter = turn
        let isBurst = rapid
        let photo = await camera.capture()
        withAnimation(.easeOut(duration: 0.35)) { flash = false }
        let record = DebugRecord.begin(source: "camera", mode: mode)
        // The angle the photo was actually taken at, not the one now.
        let angle = Double(photo.angle), torch = camera.torchOn, pressure = camera.pressure
        record?.update {
            $0.captureAngle = angle
            $0.torch = torch
            $0.pressure = pressure
        }
        guard var data = photo.data else {
            let why = camera.lastCaptureError ?? "unknown"
            record?.update { $0.error = "capture failed: \(why)" }
            Haptics.shared.nope()
            return
        }
        // From the shutter on, not once the number's read: where you stood, and in sooner.
        let place = geotag ? Task { await LocationService.shared.geotag() } : nil
        if !isBurst { pauseCamera() }
        var shot = LockedShot(date: Date(), angle: angle)
        // Keep only what's inside the brackets (plus a little breathing room), turned with the
        // photo: on a phone, whichever way it's held (`Viewfinder.region` maps what the screen
        // showed onto the photo for each angle). A foldable held any way but upright keeps the
        // whole frame, as before: its brackets don't turn. So does a phone on its side with the
        // rotation lock on.
        var wholeShot: FullShot?
        let cropsTurned = !wide && !tall && (angle == 270 || turnAtShutter != 0 && (angle == 0 || angle == 180))
        if angle == 90 || cropsTurned, bracketsAtShutter.width > 0, finderAtShutter.width > 0 {
            let brackets = bracketsAtShutter.offsetBy(dx: -finderAtShutter.minX, dy: -finderAtShutter.minY)
            shot.crop = brackets.insetBy(dx: -brackets.width * 0.04, dy: -brackets.height * 0.04)
            shot.viewSize = finderAtShutter.size
        }
        let file = ShotFile(data, shot: shot)
        if let place { Task { [weak file] in await place.value.map { file?.placed($0) } } }
        if let frame = shot.crop, let size = shot.viewSize {
            let full = data
            if let (cropped, kept) = await Task.detached(priority: .userInitiated, operation: {
                PhotoStore.crop(full, viewSize: size, frame: frame, angle: angle, file: file)
            }).value {
                data = cropped
                wholeShot = kept
                record?.attach(original: full)
                record?.update { $0.crop = "brackets \(frame.integral) in \(size.width)×\(size.height) viewfinder" }
            }
        }
        guard isBurst else {
            return await begin(with: data, fromCamera: true, record: record, full: wholeShot, file: file, place: place)
        }
        // Rapid fire: into the stack, read in the background, and the camera carries on.
        let nearby = live.fresh() != nil ? live.nearby : []
        router.burst.add(data, fromCamera: true, date: Date(), mode: mode, nearby: nearby, geotag: place,
                         full: wholeShot, file: file, record: record, manual: manualMap())
    }

    /// A photo picked from the library in rapid fire: its own date and place, no feed.
    private func addImport(_ data: Data) {
        let meta = PhotoStore.metadata(data)
        let tag: Task<Geotag?, Never>? = if geotag, let lat = meta.latitude, let lon = meta.longitude {
            Task { await LocationService.shared.geotag(CLLocation(latitude: lat, longitude: lon)) }
        } else { nil }
        router.burst.add(data, fromCamera: false, date: meta.date ?? Date(), mode: mode, nearby: [], geotag: tag,
                         record: DebugRecord.begin(source: "import", mode: mode), manual: manualMap())
    }

    private func revealClosed() {
        frozen = nil
        guard router.tab == .catchTab else { return }
        takePending()
        if visible, router.canCapture {
            live.start("camera")
            Task { await startCamera("reveal closed") }
        }
    }

    /// Leave incoming files in place while another shot is being read or shown.
    private func takePending() {
        guard router.tab == .catchTab, router.canCapture, !picking else {
            pendingImport = true
            return
        }
        pendingImport = false
        if !ShareInbox.isEmpty {
            guard let data = ShareInbox.take() else {
                Haptics.shared.nope()
                DebugRecord.begin(source: "share", mode: mode)?.update { $0.error = "couldn't load the shared photo" }
                return
            }
            router.capturing = true
            Task {
                defer { router.capturing = false }
                await begin(with: data, fromCamera: false, record: DebugRecord.begin(source: "share", mode: mode))
            }
            return
        }
        // The app's own shots from before iOS closed it are kept as the Lock Screen camera's are.
        let folders = ((router.shotsLeft ? [ShotFile.left] : []) + router.lockedFolders)
            .filter { !router.readingLockedFolders.contains($0) && LockedShot.hasShots(in: $0) }
        guard !folders.isEmpty else { return }
        router.readingLockedFolders.formUnion(folders)
        router.finishing = true
        Task {
            defer { router.readingLockedFolders.subtract(folders) }
            // Off the main thread: full-size photos, as many as you shot.
            let shots = await Task.detached(priority: .userInitiated) { folders.flatMap { ShotFile.all(in: $0) } }.value
            guard !shots.isEmpty else {
                done(with: folders)
                router.finishing = false
                if visible, router.canCapture {
                    live.start("camera")
                    await startCamera("empty locked folder")
                }
                return
            }
            pauseCamera()
            if shots.count == 1, let one = shots.first {
                await revealLocked(one.photo, one.file)
                router.finishing = false
            } else {
                for (photo, file) in shots { await addLocked(photo, file) }
                router.finishing = false
                await finishBurst()
            }
            // Only retire the sessions we read, after the reveal is ready.
            guard router.hasReveal else { return }
            done(with: folders)
            for folder in folders where folder != ShotFile.left {
                try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: folder)
            }
        }
    }

    private func done(with folders: [URL]) {
        router.lockedFolders.removeAll { folders.contains($0) }
        guard folders.contains(ShotFile.left) else { return }
        router.shotsLeft = false
        ShotFile.clearLeft()
    }

    /// A single locked shot, caught like one from CATCH (#114): no card deck, and no waiting
    /// for the sticker before the reveal starts.
    private func revealLocked(_ photo: Data, _ file: ShotFile) async {
        let p = await prepareLocked(photo, file)
        let preview = freeze(p.data)
        var d = await CatchReader.read(p.data, fromCamera: true, date: file.shot.date, record: p.record, nearby: p.nearby, mode: .auto,
                                       manual: manualMap())
        d.preview = await preview.value
        d.date = file.shot.date
        d.geotag = p.geotag
        d.full = p.full
        d.file = file
        d.book = await .now(for: d.date)
        router.draft = d
    }

    private func addLocked(_ photo: Data, _ file: ShotFile) async {
        let p = await prepareLocked(photo, file)
        router.burst.add(p.data, fromCamera: true, date: file.shot.date, mode: .auto, nearby: p.nearby, geotag: p.geotag, full: p.full,
                         file: file, record: p.record, manual: manualMap())
    }

    /// A locked shot's crop, debug record, the vehicles around and where it was taken.
    private func prepareLocked(_ photo: Data, _ file: ShotFile) async
        -> (data: Data, record: DebugRecord?, nearby: [NearbyVehicle], geotag: Task<Geotag?, Never>?, full: FullShot?) {
        var data = photo
        let shot = file.shot
        let record = DebugRecord.begin(source: shot.returns == nil ? "locked" : "left", mode: .auto)
        var full: FullShot?
        if let crop = shot.crop, let size = shot.viewSize, let (cropped, kept) = await Task.detached(priority: .userInitiated, operation: {
            PhotoStore.crop(photo, viewSize: size, frame: crop, angle: shot.angle ?? 90, file: file)
        }).value {
            data = cropped
            full = kept
            record?.attach(original: photo)
            record?.update { $0.crop = "brackets \(crop.integral) in \(size.width)×\(size.height) viewfinder" }
        }
        if let angle = shot.angle { record?.update { $0.captureAngle = angle } }
        let age = Date().timeIntervalSince(shot.date)
        // Taken a moment ago: you're still about where the shot was, and so are the vehicles.
        let nearby = age < 180 && live.fresh() != nil ? live.nearby : []
        let tag: Task<Geotag?, Never>? = if !geotag {
            nil
        } else if shot.street != nil || shot.district != nil {
            // One of the app's own, its place worked out before iOS closed it.
            Task {
                Geotag(coordinate: shot.latitude.flatMap { lat in shot.longitude.map { .init(latitude: lat, longitude: $0) } },
                       street: shot.street, district: shot.district)
            }
        } else if let lat = shot.latitude, let lon = shot.longitude {
            Task {
                await LocationService.shared.geotag(CLLocation(latitude: lat, longitude: lon), approximate: shot.approximate == true)
            }
        } else if age < 600 {
            Task { await LocationService.shared.geotag() }
        } else { nil }
        return (data, record, nearby, tag, full)
    }

    /// Rapid fire's shots, once they're all read, dealt out as cards.
    private func finishBurst() async {
        guard router.canCapture, !router.burst.isEmpty else { return }
        router.finishing = true
        defer { router.finishing = false }
        let book = (try? context.fetch(FetchDescriptor<Sighting>())) ?? []
        pauseCamera()
        let dealt = await router.burst.finish(book: book)
        guard !dealt.isEmpty else { return }
        router.cards = BurstCards(cards: dealt)
    }

    private func begin(with data: Data, fromCamera: Bool, record: DebugRecord? = nil,
                       presentAfter: ContinuousClock.Instant? = nil, full: FullShot? = nil, file: ShotFile? = nil,
                       place: Task<Geotag?, Never>? = nil) async {
        if !fromCamera { pauseCamera() }
        let preview = freeze(data)
        let record = record ?? DebugRecord.begin(source: fromCamera ? "camera" : "import", mode: mode)
        // An imported photo could be from anywhere, any day: only fresh shots use the feed.
        let nearby = fromCamera && self.live.fresh() != nil ? self.live.nearby : []
        var d = await CatchReader.read(data, fromCamera: fromCamera, record: record, nearby: nearby, mode: mode, manual: manualMap())
        d.preview = await preview.value
        d.full = full
        d.file = file
        if fromCamera {
            d.geotag = place
        } else {
            let meta = PhotoStore.metadata(data)
            if let date = meta.date { d.date = date }
            if geotag, let lat = meta.latitude, let lon = meta.longitude {
                d.geotag = Task { await LocationService.shared.geotag(CLLocation(latitude: lat, longitude: lon)) }
            }
        }
        d.book = await .now(for: d.date)
        if let presentAfter { try? await Task.sleep(until: presentAfter) }
        router.draft = d
    }

    /// The shot, held on screen while it's read. Made beside the reading, not before it.
    private func freeze(_ data: Data) -> Task<UIImage?, Never> {
        Task {
            let preview = await CatchReader.preview(data)
            withAnimation(.easeOut(duration: 0.2)) { frozen = preview }
            return preview
        }
    }

    /// The same catch, read again from a crop of its photo (#94): where and when it was caught,
    /// and the book it counts from, stay as they were.
    private func reread(_ old: CatchDraft, cropped data: Data) async -> CatchDraft {
        var d = await CatchReader.read(data, fromCamera: old.fromCamera, date: old.date, record: old.debug, nearby: old.nearby,
                                       mode: old.mode, manual: manualMap())
        d.preview = await CatchReader.preview(data)
        d.date = old.date
        d.geotag = old.geotag
        d.book = old.book
        d.file = old.file
        return d
    }
}

extension View {
    /// Grows the tappable area past what's drawn, without moving anything.
    func hitArea(top: CGFloat, bottom: CGFloat, sides: CGFloat, trailing: CGFloat? = nil) -> some View {
        let trailing = trailing ?? sides
        return padding(EdgeInsets(top: top, leading: sides, bottom: bottom, trailing: trailing))
            .contentShape(Rectangle())
            .padding(EdgeInsets(top: -top, leading: -sides, bottom: -bottom, trailing: -trailing))
    }

    /// Dark glass for controls floating over the map.
    func glass<S: Shape>(_ shape: S) -> some View { modifier(Glass(shape: shape)) }
}

private struct Glass<S: Shape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .background(Color(hex: 0x0A0C0E, opacity: 0.35), in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.1), lineWidth: 1))
            .environment(\.colorScheme, .dark)
    }
}

/// Watches GPS updates outside `CatchView.body` so location ticks don't re-run the camera UI.
private struct LocationTap: View {
    let live: LiveFleetService
    private let location = LocationService.shared

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: location.latest) { live.locationMoved() }
    }
}

/// One button per lens, like the Camera app: the active one shows the exact zoom.
/// Observes `camera` locally so 60–120 Hz pinch updates don't re-run `CatchView.body`.
private struct CatchZoomBar: View {
    let camera: CameraModel
    let turn: Double
    var vertical = false
    let onZoom: () -> Void
    @Namespace private var zoomPill
    /// A slide along the bar has the finger: the button under it mustn't jump to its lens.
    @State private var dialing = false

    var body: some View {
        let stops = camera.zoomStops
        let active = stops.last { camera.zoom >= $0 - 0.05 } ?? stops.first ?? 1
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            ForEach(stops, id: \.self) { s in
                let on = s == active
                Button {
                    guard !dialing, abs(camera.zoom - s) > 0.01 else { return }
                    Haptics.shared.tick()
                    camera.setZoom(s, smooth: true)
                } label: {
                    Text(on ? CatchView.zoomLabel(camera.zoom) + "×" : CatchView.zoomLabel(s))
                        .font(TaborFont.mono(on ? 12 : 11, on ? 700 : 500))
                        .foregroundStyle(on ? Palette.bg : .white.opacity(0.8))
                        .fixedSize()
                        .padding(.horizontal, on ? 4 : 0)
                        .rotationEffect(.degrees(turn))
                        .frame(minWidth: on ? (turn != 0 ? 42 : 44) : 34,
                               minHeight: vertical ? (on ? 32 : 28) : (on ? (turn != 0 ? 42 : 34) : 30))
                        .background {
                            if on {
                                Capsule()
                                    .fill(Palette.yellow)
                                    .matchedGeometryEffect(id: "zoomPill", in: zoomPill)
                            }
                        }
                        .contentShape(Capsule())
                        .contentTransition(.numericText())
                        // Taller targets than they look; less below, where the shutter's is.
                        .hitArea(top: vertical ? 2 : 10, bottom: vertical ? 2 : 6, sides: vertical ? 10 : 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom \(CatchView.zoomLabel(s)) times")
            }
        }
        .padding(3)
        .controlGlass(Capsule(), interactive: true)
        .zoomDial(camera: camera, vertical: vertical, engaged: $dialing, label: CatchView.zoomLabel) {
            Haptics.shared.tick()
        }
        .animation(.snappy(duration: 0.2), value: active)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: turn)
        .opacity(camera.controlsFullscreen ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: camera.controlsFullscreen)
        .onChange(of: camera.zoom) { onZoom() }
    }
}

/// Reports press state so the shutter can squish the moment a finger lands.
private struct ShutterStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, down in
                pressed = down
                if down { Haptics.shared.warmUp() }
            }
    }
}
