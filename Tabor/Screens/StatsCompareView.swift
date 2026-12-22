import PhotosUI
import SwiftUI
import UIKit
@preconcurrency import AVFoundation
import CoreImage.CIFilterBuiltins
import Vision

/// Where the stats sheet goes from its share menu.
enum StatsRoute: Hashable {
    case code
    case scan(ScanProblem?)
    case compare(mine: SharedStats, theirs: SharedStats)
    case vehicles(mine: SharedStats, theirs: SharedStats)
}

/// Where in the comparison a vehicle was tapped.
enum StatsSpot: Hashable {
    case records
    case vehicles(StatsVehiclesView.Tab, VehicleKey)
}

struct StatsReturn {
    let id = UUID()
    let path: [StatsRoute]
    let spot: StatsSpot
    let book: [BookRoute]
}

enum ScanProblem: Hashable {
    case notTabor, newer, broken, own, noCode

    init(_ p: StatsCode.Problem) {
        self = switch p {
        case .notTabor: .notTabor
        case .newer: .newer
        case .broken: .broken
        }
    }

    var title: String {
        switch self {
        case .notTabor: String(localized: "Not a TABOR code")
        case .newer: String(localized: "A code from a newer TABOR")
        case .broken: String(localized: "This code is damaged")
        case .own: String(localized: "That's your own code")
        case .noCode: String(localized: "No code in this photo")
        }
    }

    var detail: String {
        switch self {
        case .notTabor: String(localized: "Your friend finds theirs in their stats, under the share button.")
        case .newer: String(localized: "Update TABOR to compare these stats.")
        case .broken: String(localized: "Ask your friend to show it again.")
        case .own: String(localized: "Ask a friend to scan it on their phone.")
        case .noCode: String(localized: "Pick one that shows the whole QR code.")
        }
    }
}

extension SharedStats {
    var displayName: String { name ?? String(localized: "Friend") }

    static func today() -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: .now)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// "22 Dec 2026", or nil when the code didn't say.
    var dayDisplay: String? {
        let n = day.split(separator: "-").compactMap { Int($0) }
        guard n.count == 3, let d = Calendar(identifier: .gregorian).date(from: DateComponents(year: n[0], month: n[1], day: n[2])) else { return nil }
        return d.formatted(.dateTime.day().month(.abbreviated).year().locale(.app))
    }
}

/// Whose column it is: red for yours, blue for theirs.
private enum Side {
    case me, friend
    var fill: Color { self == .me ? Palette.red : Palette.friend }
    var ink: Color { .white }
}

private extension View {
    /// The frame the stats' own cards have.
    func statsFrame() -> some View {
        background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
    }
}

/// Models by vehicle, worked out on first use and kept while a page is open.
private final class VehicleIndex {
    private lazy var models = Fleet.catalog.vehiclesByKey()
    func model(_ k: VehicleKey) -> VehicleModel? { models[k] }
}

private struct BigButton: View {
    let title: LocalizedStringKey
    let icon: String
    var filled = true

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold))
            Text(title).font(TaborFont.grotesk(16, 700)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(filled ? Palette.bg : Palette.ink)
        .frame(maxWidth: .infinity)
        .frame(height: 54)
        .background(filled ? Palette.yellow : Palette.thumb, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Your code

struct StatsCodeView: View {
    let periods: [StatsPeriod]
    let figures: (StatsPeriod) -> SharedStats
    let collection: () -> Set<VehicleKey>
    @State var period: StatsPeriod
    @AppStorage("statsCodeName") private var name = ""
    @AppStorage("statsCodeList") private var withList = false
    @State private var stats: SharedStats?
    @State private var code: UIImage?
    @State private var picture: UIImage?
    @State private var listLeftOut = false
    @FocusState private var naming: Bool
    @Namespace private var pill

    private struct Key: Equatable {
        let period: StatsPeriod
        let name: String
        let withList: Bool
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                StatsCodeCard(stats: stats, code: code) { nameField }
                    .padding(.horizontal, 22)

                SlidingPillBar(options: periods, selected: period, namespace: pill, title: StatsSheet.label) { period = $0 }

                Toggle(isOn: $withList) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Include the list of vehicles").font(TaborFont.grotesk(16, 600))
                        Text(listLeftOut ? "Your list no longer fits in a code, so this one goes without it."
                                         : "Your friend sees what they haven't caught yet. Fleet numbers only, no places or photos.")
                            .font(TaborFont.grotesk(13))
                            .foregroundStyle(Palette.sub)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Palette.yellow)
                .padding(16)
                .statsFrame()
                .padding(.horizontal, 22)

                NavigationLink(value: StatsRoute.scan(nil)) {
                    BigButton(title: "Scan a friend's code", icon: "qrcode.viewfinder")
                }
                .buttonStyle(StickerPressStyle())
                .padding(.horizontal, 22)

                if let picture {
                    let title = String(localized: "My TABOR stats")
                    ShareLink(item: Image(uiImage: picture), preview: SharePreview(title, image: Image(uiImage: picture))) {
                        Label("Send the code as a picture", systemImage: "square.and.arrow.up")
                            .font(TaborFont.grotesk(16, 600))
                            .frame(minHeight: 44)
                    }
                    .tint(Palette.yellow)
                }
            }
            .padding(.vertical, 14)
            .fitScrollWidth()
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.bg)
        .navigationTitle("Your code")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: name) { _, n in
            let fits = SharedStats.clipped(n)
            if fits != n { name = fits }
        }
        .task(id: Key(period: period, name: name, withList: withList)) { await draw() }
    }

    /// Looks like something to type in, with a pencil, or nobody finds out the name can change.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: 7) {
            Mono("NAME ON THE CODE", size: 10, weight: 500, spacing: 0.1, color: Palette.sub)
            HStack(spacing: 10) {
                TextField("", text: $name, prompt: Text("Add your name").foregroundStyle(Palette.sub))
                    .font(TaborFont.grotesk(20, 650))
                    .foregroundStyle(Palette.ink)
                    .tint(Palette.yellow)
                    .textContentType(.givenName)
                    .submitLabel(.done)
                    .focused($naming)
                    .accessibilityLabel(Text("Your name"))
                Button { naming.toggle() } label: {
                    Image(systemName: naming ? "checkmark" : "pencil")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.bg)
                        .frame(width: 34, height: 34)
                        .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(naming ? Text("Done") : Text("Edit"))
            }
            .padding(.leading, 14)
            .padding(.trailing, 3)
            .background(Palette.slot, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(naming ? Palette.yellow : Palette.ink.opacity(0.2)))
            .contentShape(Rectangle())
            .onTapGesture { naming = true }
        }
    }

    private func draw() async {
        // Not for every letter of the name.
        if code != nil, naming { try? await Task.sleep(for: .milliseconds(300)) }
        guard !Task.isCancelled else { return }
        var s = stats?.period == period ? stats! : figures(period)
        s.name = name
        s.day = SharedStats.today()
        s.collection = withList ? collection() : nil
        var text = StatsCode.encode(s)
        let tooLong = text.utf8.count > StatsCode.maxShown
        if tooLong {
            s.collection = nil
            text = StatsCode.encode(s)
        }
        let dense = s.collection != nil
        let image = await Task.detached(priority: .userInitiated) { StatsQR.image(text, dense: dense) }.value
        guard !Task.isCancelled else { return }
        stats = s
        code = image
        listLeftOut = tooLong
        let card = StatsCodeCard(stats: s, code: image) {
            Text(s.name ?? "TABOR").font(TaborFont.grotesk(24, 700)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(width: 360)
        .padding(16)
        .background(Palette.bg)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        picture = renderer.uiImage
    }
}

/// The card with the code on it: on screen, and as the picture sent to a friend.
private struct StatsCodeCard<Name: View>: View {
    let stats: SharedStats?
    let code: UIImage?
    @ViewBuilder let name: () -> Name

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            name()
            // Always dark on white: many readers can't take a code the other way round.
            Group {
                if let code {
                    Image(uiImage: code).interpolation(.none).resizable()
                        .accessibilityLabel(Text("QR code with your stats"))
                } else {
                    Color.white
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .padding(9)
            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity)
            HStack(spacing: 1) {
                figure(stats?.catches, "CATCHES")
                figure(stats?.vehicles, "VEHICLES")
                figure(stats?.models, "MODELS")
            }
            .background(Palette.hairline)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.hairline))
            if let stats {
                Mono([StatsSheet.label(stats.period), stats.dayDisplay].compactMap { $0 }.joined(separator: " · ").uppercased(with: .app),
                     size: 10, spacing: 0.1, color: Palette.sub)
                    .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(Palette.ink)
        .padding(14)
        .statsFrame()
    }

    private func figure(_ n: Int?, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(n.map { $0.formatted() } ?? " ").font(TaborFont.mono(20, 700)).lineLimit(1).minimumScaleFactor(0.6)
            Mono(label, size: 9, spacing: 0.1, color: Palette.sub)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .background(Palette.slot)
        .accessibilityElement(children: .combine)
    }
}

enum StatsQR {
    /// Error correction is lowest with the list in: bigger squares read better off a screen.
    static func image(_ text: String, dense: Bool) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = dense ? "L" : "M"
        guard let qr = f.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let image = CIContext().createCGImage(qr, from: qr.extent) else { return nil }
        return UIImage(cgImage: image)
    }

    /// The codes in a photo; a TABOR one first if it's there.
    static func read(_ data: Data) -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(data: data).perform([request])
        var found = (request.results ?? []).compactMap(\.payloadStringValue)
        // Core Image's reader when Vision finds none: it never does in the simulator.
        if found.isEmpty, let photo = CIImage(data: data, options: [.applyOrientationProperty: true]) {
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            found = (detector?.features(in: photo) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        }
        return found.first { if case .failure(.notTabor) = StatsCode.decode($0) { false } else { true } } ?? found.first
    }
}

// MARK: - Scanning

struct StatsScanView: View {
    @State var problem: ScanProblem?
    /// Yours for the same stretch as theirs.
    let figures: (StatsPeriod) -> SharedStats
    let onCompare: (SharedStats) -> Void
    @State private var found: SharedStats?
    @State private var lastRead: String?
    @State private var scanner = QRScanner()
    @State private var item: PhotosPickerItem?
    /// When the camera last had the code in view. Nil for one out of a photo, which stays.
    @State private var lastSeen: Date?
    @State private var reading: Task<Void, Never>?

    /// How long a code stays up once the camera has lost it.
    private static let keep: TimeInterval = 6

    var body: some View {
        ZStack {
            if scanner.status == .running {
                ScannerPreview(session: scanner.session).ignoresSafeArea()
                    .accessibilityHidden(true)
            }
            VStack(spacing: 14) {
                Text("The code is in your friend's stats, under the share button.")
                    .font(TaborFont.grotesk(16, 500))
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 16)
                    .background(Palette.bg.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.top, 14)
                Spacer(minLength: 0)
                switch scanner.status {
                case .running:
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(Palette.yellow, lineWidth: 4)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 290)
                        .accessibilityHidden(true)
                case .denied:
                    VStack(spacing: 12) {
                        Text("Camera access is off").font(TaborFont.grotesk(18, 650))
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .font(TaborFont.grotesk(16, 600))
                        .frame(minHeight: 44)
                    }
                case .unavailable:
                    Text("No camera here. Pick a photo of the code.")
                        .font(TaborFont.grotesk(16)).foregroundStyle(Palette.sub).multilineTextAlignment(.center)
                case .idle:
                    ProgressView()
                }
                Spacer(minLength: 0)
                // Its room is always kept, so the frame stays put when a card comes and goes.
                ZStack(alignment: .bottom) {
                    if let found { foundCard(found) } else if let problem { problemCard(problem) }
                }
                .frame(height: 100, alignment: .bottom)
                PhotosPicker(selection: $item, matching: .images) {
                    BigButton(title: "Choose from Photos", icon: "photo", filled: false)
                }
                .buttonStyle(StickerPressStyle())
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.bg)
        .navigationTitle("Scan the code")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.snappy(duration: 0.25), value: found)
        .animation(.snappy(duration: 0.25), value: problem)
        .task {
            scanner.onRead = { seen($0) }
            await scanner.start()
        }
        .task(id: lastRead) { await forgetWhenLost() }
        .onDisappear {
            scanner.onRead = { _ in }
            scanner.stop()
            reading?.cancel()
            // Coming back is a new scan.
            clear()
        }
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            reading?.cancel()
            reading = Task {
                let data = try? await picked.loadTransferable(type: Data.self)
                let text = await Task.detached(priority: .userInitiated) { data.flatMap(StatsQR.read) }.value
                guard !Task.isCancelled else { return }
                item = nil
                lastRead = nil
                lastSeen = nil
                if let text { read(text) } else { show(.noCode) }
            }
        }
    }

    private func seen(_ text: String) {
        // A code from a photo stays until the camera finds another.
        if text == lastRead, lastSeen == nil { return }
        lastSeen = .now
        read(text)
    }

    private func forgetWhenLost() async {
        while let last = lastSeen, !Task.isCancelled {
            let left = Self.keep - Date.now.timeIntervalSince(last)
            guard left > 0 else { return clear() }
            try? await Task.sleep(for: .seconds(left))
        }
    }

    private func clear() {
        found = nil
        problem = nil
        lastRead = nil
        lastSeen = nil
        item = nil
    }

    /// The camera reads the same code many times a second; only a new one counts.
    private func read(_ text: String) {
        guard text != lastRead else { return }
        lastRead = text
        switch StatsCode.decode(text) {
        case .failure(let p): show(ScanProblem(p))
        case .success(let s):
            guard !(s.catches > 0 && s.sameFigures(as: figures(s.period))) else { return show(.own) }
            problem = nil
            found = s
            Haptics.shared.numberLocked(isNew: true)
        }
    }

    private func show(_ p: ScanProblem) {
        found = nil
        problem = p
        Haptics.shared.nope()
        AccessibilityNotification.Announcement(p.title).post()
    }

    private func foundCard(_ s: SharedStats) -> some View {
        Button { onCompare(s) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.displayName).font(TaborFont.grotesk(18, 700)).lineLimit(1)
                    Text("Catches: \(s.catches), vehicles: \(s.vehicles)")
                        .font(TaborFont.grotesk(14)).foregroundStyle(Palette.stickerSub)
                }
                Spacer(minLength: 0)
                Text("Compare")
                    .font(TaborFont.grotesk(15, 700))
                    .padding(.horizontal, 15)
                    .frame(height: 44)
                    .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .foregroundStyle(Palette.stickerInk)
            .padding(14)
            .background(Palette.ink, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(StickerPressStyle())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func problemCard(_ p: ScanProblem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(p.title).font(TaborFont.grotesk(17, 650))
            Text(p.detail).font(TaborFont.grotesk(14.5)).foregroundStyle(Palette.routeInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Palette.thumb, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A camera of its own for codes. CATCH's is set up for stills of buses, and is off by the
/// time the stats are open.
@Observable
private final class QRScanner: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    enum Status { case idle, running, denied, unavailable }

    @MainActor private(set) var status: Status = .idle
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored @MainActor var onRead: (String) -> Void = { _ in }
    @ObservationIgnored private let queue = DispatchQueue(label: "tabor.stats.scanner")
    /// Off screen: a start still waiting must not turn the camera on. Only touched on `queue`.
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var configured = false

    @MainActor
    func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else { status = .denied; return }
        guard !Task.isCancelled else { return }
        let ok = await withCheckedContinuation { cont in
            queue.async {
                self.wanted = true
                let ok = self.configure()
                if ok, !self.session.isRunning { self.session.startRunning() }
                cont.resume(returning: ok)
            }
        }
        if Task.isCancelled { return stop() }
        status = ok ? .running : .unavailable
    }

    func stop() {
        queue.async {
            self.wanted = false
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure() -> Bool {
        if configured { return true }
        // The multi-lens ones change to the ultra-wide by themselves for something held close.
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
        guard let device = kinds.lazy.compactMap({ AVCaptureDevice.default($0, for: .video, position: .back) }).first,
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { session.removeInput(input); return false }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        // A code with the vehicles in has small squares.
        for preset in [AVCaptureSession.Preset.hd4K3840x2160, .hd1920x1080] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        if (try? device.lockForConfiguration()) != nil {
            if let main = device.virtualDeviceSwitchOverVideoZoomFactors.first { device.videoZoomFactor = CGFloat(truncating: main) }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.unlockForConfiguration()
        }
        configured = true
        return true
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        MainActor.assumeIsolated { onRead(text) }
    }
}

private struct ScannerPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class View: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> View {
        let v = View()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ view: View, context: Context) {}
}

// MARK: - Side by side

struct StatsCompareView: View {
    let mine: SharedStats
    let theirs: SharedStats
    var spot: StatsSpot?
    let onOpen: (BookRoute, StatsSpot) -> Void
    @State private var index = VehicleIndex()
    @State private var placed = false

    var body: some View {
        ScrollViewReader { scroll in
            page.onAppear {
                guard !placed else { return }
                placed = true
                if spot == .records { scroll.scrollTo(StatsSpot.records, anchor: .bottom) }
            }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    hero(.me, String(localized: "You"), mine.catches)
                    hero(.friend, theirs.displayName, theirs.catches)
                }
                Text([StatsSheet.label(theirs.period), theirs.dayDisplay].compactMap { $0 }.joined(separator: " · "))
                    .font(TaborFont.grotesk(14))
                    .foregroundStyle(Palette.sub)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)

                figures
                collections
                if mine.catches + theirs.catches > 0 {
                    heading("Time of day")
                    hours
                    heading("Days of the week")
                    weekdays
                }
                tops
                VStack(alignment: .leading, spacing: 0) { records }.id(StatsSpot.records)
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 40)
            .fitScrollWidth()
        }
        .scrollIndicators(.hidden)
        .background(Palette.bg)
        .navigationTitle("Comparison")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func hero(_ side: Side, _ name: String, _ catches: Int) -> some View {
        let trailing = side == .friend
        return VStack(alignment: trailing ? .trailing : .leading, spacing: 0) {
            Text(name).font(TaborFont.grotesk(16, 700)).lineLimit(1).minimumScaleFactor(0.7)
            Text(catches.formatted()).font(TaborFont.grotesk(52, 600)).em(-0.04, size: 52).lineLimit(1).minimumScaleFactor(0.5)
            Mono("CATCHES", size: 10.5, weight: 600, color: side.ink)
        }
        .foregroundStyle(side.ink)
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        .padding(14)
        .background(side.fill, in: UnevenRoundedRectangle(cornerRadii: .init(
            topLeading: trailing ? 4 : 20, bottomLeading: trailing ? 4 : 20,
            bottomTrailing: trailing ? 20 : 4, topTrailing: trailing ? 20 : 4), style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(TaborFont.grotesk(20, 650))
            .padding(.top, 30)
            .padding(.bottom, 12)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Figures

    private var figures: some View {
        VStack(spacing: 0) {
            row("Share of the fleet", mine.fleetShare, theirs.fleetShare) { fleetShareText(Double($0) / 10_000) }
            row("Vehicles", mine.vehicles, theirs.vehicles)
            row("Models", mine.models, theirs.models)
            row("Days out", mine.daysOut, theirs.daysOut)
            row("Lines", mine.lines, theirs.lines)
            row("Depots", mine.depots, theirs.depots)
            row("Buses", mine.buses, theirs.buses)
            row("Trams", mine.trams, theirs.trams)
            row("Event wraps", mine.wraps, theirs.wraps)
            row("Best streak", mine.bestStreak, theirs.bestStreak)
            row("Most in a day", mine.busiestDay, theirs.busiestDay)
        }
    }

    private func row(_ label: LocalizedStringKey, _ a: Int, _ b: Int, text: (Int) -> String = { $0.formatted() }) -> some View {
        let most = max(a, b, 1)
        return VStack(spacing: 7) {
            HStack {
                value(text(a), .me, wins: a > 0 && a >= b).frame(maxWidth: .infinity, alignment: .leading)
                Text(label).font(TaborFont.grotesk(14)).foregroundStyle(Palette.routeInk).lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                value(text(b), .friend, wins: b > 0 && b >= a).frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 3) {
                bar(Double(a) / Double(most), .me)
                bar(Double(b) / Double(most), .friend)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Palette.track).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("You: \(text(a)), \(theirs.displayName): \(text(b))"))
    }

    @ViewBuilder
    private func value(_ text: String, _ side: Side, wins: Bool) -> some View {
        let t = Text(text).font(TaborFont.mono(19, 700)).lineLimit(1).minimumScaleFactor(0.6)
        if wins {
            t.foregroundStyle(side.ink).padding(.horizontal, 8).background(side.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            t.foregroundStyle(Palette.routeInk)
        }
    }

    private func bar(_ share: Double, _ side: Side) -> some View {
        Rectangle().fill(side.fill)
            .scaleEffect(x: share, anchor: side == .me ? .trailing : .leading)
            .background(Palette.thumb)
            .frame(height: 6)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    // MARK: Collections

    @ViewBuilder
    private var collections: some View {
        heading("Collections")
        if let their = theirs.collection, let my = mine.collection {
            let both = my.intersection(their).count
            HStack(spacing: 3) {
                part(my.count - both, "Only yours", Side.me.fill, Side.me.ink)
                part(both, "Shared", Palette.ink, Palette.bg)
                part(their.count - both, "Yet to catch", Side.friend.fill, Side.friend.ink)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            NavigationLink(value: StatsRoute.vehicles(mine: mine, theirs: theirs)) {
                BigButton(title: "See what's yet to catch", icon: "bus.fill")
            }
            .buttonStyle(StickerPressStyle())
            .padding(.top, 12)
        } else {
            Text("This code comes without the list of vehicles. To see what you haven't caught yet, ask for one with the list turned on.")
                .font(TaborFont.grotesk(14.5))
                .foregroundStyle(Palette.routeInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .statsFrame()
        }
    }

    private func part(_ n: Int, _ label: LocalizedStringKey, _ fill: Color, _ ink: Color) -> some View {
        VStack(spacing: 1) {
            Text(n.formatted()).font(TaborFont.mono(20, 700))
            Text(label).font(TaborFont.grotesk(13, 500)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .background(fill)
        .accessibilityElement(children: .combine)
    }

    // MARK: When

    private var hours: some View {
        let most = Double(max(share(mine.hours).max() ?? 0, share(theirs.hours).max() ?? 0, 0.001))
        func half(_ h: [Int], _ side: Side) -> some View {
            let s = share(h)
            return HStack(alignment: side == .me ? .bottom : .top, spacing: 3) {
                ForEach(0..<24, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(side.fill)
                        .frame(height: s[i] > 0 ? max(2, 62 * s[i] / most) : 0)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 62, alignment: side == .me ? .bottom : .top)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if let h = peak(mine.hours) { Text("You, mostly around \(h)").font(TaborFont.grotesk(14)) }
            VStack(spacing: 4) {
                half(mine.hours, .me)
                HStack {
                    ForEach(["00", "06", "12", "18", "23"], id: \.self) { t in
                        Mono(t, size: 10, color: Palette.sub)
                        if t != "23" { Spacer() }
                    }
                }
                half(theirs.hours, .friend)
            }
            .accessibilityHidden(true)
            if let h = peak(theirs.hours) { Text("\(theirs.displayName), mostly around \(h)").font(TaborFont.grotesk(14)) }
        }
        .padding(14)
        .statsFrame()
    }

    /// Out of each one's own catches: with 50 against 2,000 the smaller book would be a flat line.
    private func share(_ n: [Int]) -> [Double] {
        let all = Double(max(n.reduce(0, +), 1))
        return n.map { Double($0) / all }
    }

    private func peak(_ hours: [Int]) -> String? {
        guard let most = hours.max(), most > 0, let h = hours.firstIndex(of: most) else { return nil }
        return WhenCard.hourName(h)
    }

    private var weekdays: some View {
        var cal = Calendar.current
        cal.locale = .app
        let order = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 }
        let a = share(mine.weekdays), b = share(theirs.weekdays)
        let most = max(a.max() ?? 0, b.max() ?? 0, 0.001)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(order, id: \.self) { i in
                VStack(spacing: 6) {
                    HStack(alignment: .bottom, spacing: 2) {
                        RoundedRectangle(cornerRadius: 3).fill(Side.me.fill).frame(width: 12, height: max(2, 62 * a[i] / most))
                        RoundedRectangle(cornerRadius: 3).fill(Side.friend.fill).frame(width: 12, height: max(2, 62 * b[i] / most))
                    }
                    .frame(height: 62, alignment: .bottom)
                    Text(cal.shortStandaloneWeekdaySymbols[i]).font(TaborFont.grotesk(12.5)).foregroundStyle(Palette.routeInk)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(cal.standaloneWeekdaySymbols[i])
                .accessibilityValue(Text("You: \(mine.weekdays[i].formatted()), \(theirs.displayName): \(theirs.weekdays[i].formatted())"))
            }
        }
        .padding(14)
        .statsFrame()
    }

    // MARK: Tops

    @ViewBuilder
    private var tops: some View {
        let models = { (s: SharedStats) in
            s.topModels.map { SharedStats.Ranked(name: index.model($0.key)?.name ?? "#\($0.key.number)", count: $0.count) }
        }
        top("Top models", models(mine), models(theirs))
        top("Top lines", mine.topLines, theirs.topLines)
        top("Top depots", mine.topDepots, theirs.topDepots)
        top("Operators", mine.operators, theirs.operators)
    }

    @ViewBuilder
    private func top(_ title: LocalizedStringKey, _ a: [SharedStats.Ranked], _ b: [SharedStats.Ranked]) -> some View {
        if !a.isEmpty || !b.isEmpty {
            heading(title)
            HStack(alignment: .top, spacing: 8) {
                column(.me, String(localized: "You"), a)
                column(.friend, theirs.displayName, b)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func column(_ side: Side, _ name: String, _ items: [SharedStats.Ranked]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name)
                .font(TaborFont.grotesk(14, 700))
                .lineLimit(1)
                .foregroundStyle(side.ink)
                .padding(.horizontal, 13)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .background(side.fill)
            ForEach(items.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    Text(items[i].name).font(TaborFont.grotesk(14, 500)).lineLimit(2).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Text(items[i].count.formatted()).font(TaborFont.mono(14, 700))
                }
                .padding(.horizontal, 13)
                .frame(minHeight: 46)
                .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Palette.track).frame(height: 1) } }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.hairline))
    }

    // MARK: Records

    private struct Record {
        let title: String
        var detail = ""
        var key: VehicleKey?
    }

    @ViewBuilder
    private var records: some View {
        let rows: [(LocalizedStringKey, Record?, Record?)] = [
            ("Rarest", mine.rarest.map { vehicle($0) }, theirs.rarest.map { vehicle($0) }),
            ("Most seen", mine.mostSeen.map { vehicle($0.key, "\($0.count)×") }, theirs.mostSeen.map { vehicle($0.key, "\($0.count)×") }),
            ("Oldest", mine.oldest.map { vehicle($0.key, String($0.count)) }, theirs.oldest.map { vehicle($0.key, String($0.count)) }),
            ("Newest", mine.newest.map { vehicle($0.key, String($0.count)) }, theirs.newest.map { vehicle($0.key, String($0.count)) }),
            ("Average age", mine.averageAge.map(age), theirs.averageAge.map(age)),
            ("Coldest catch", mine.coldest.map(degrees), theirs.coldest.map(degrees)),
            ("Warmest catch", mine.warmest.map(degrees), theirs.warmest.map(degrees)),
        ].filter { $0.1 != nil || $0.2 != nil }
        if !rows.isEmpty {
            heading("Records")
            ForEach(rows.indices, id: \.self) { i in
                VStack(spacing: 4) {
                    Text(rows[i].0).font(TaborFont.grotesk(13)).foregroundStyle(Palette.sub)
                    HStack(alignment: .top, spacing: 14) {
                        cell(rows[i].1, .leading)
                        cell(rows[i].2, .trailing)
                    }
                }
                .padding(.vertical, 11)
                .overlay(alignment: .top) { Rectangle().fill(Palette.track).frame(height: 1) }
            }
        }
    }

    private func vehicle(_ k: VehicleKey, _ more: String? = nil) -> Record {
        let number = "#\(FleetNumber.label(k.number))"
        guard let model = index.model(k) else { return Record(title: number, detail: more ?? "") }
        return Record(title: model.name, detail: [number, more].compactMap { $0 }.joined(separator: " · "), key: k)
    }

    private func age(_ tenths: Int) -> Record {
        let n = (Double(tenths) / 10).formatted(.number.precision(.fractionLength(1)).locale(.app))
        return Record(title: String(localized: "\(n) yrs"))
    }

    private func degrees(_ tenths: Int) -> Record {
        Record(title: (Double(tenths) / 10).formatted(.number.precision(.fractionLength(0...1)).locale(.app)) + "°")
    }

    @ViewBuilder
    private func cell(_ r: Record?, _ side: HorizontalAlignment) -> some View {
        let text = VStack(alignment: side, spacing: 2) {
            Text(r?.title ?? "–").font(TaborFont.grotesk(16, 600)).multilineTextAlignment(side == .leading ? .leading : .trailing)
            if let d = r?.detail, !d.isEmpty { Mono(d, size: 12, weight: 500, spacing: 0, color: Palette.sub) }
        }
        .frame(maxWidth: .infinity, alignment: side == .leading ? .leading : .trailing)
        .contentShape(Rectangle())
        if let k = r?.key, let model = index.model(k) {
            Button { onOpen(.vehicle(modelId: model.id, number: k.number), .records) } label: { text }
                .buttonStyle(RowPressStyle())
        } else {
            text
        }
    }
}

// MARK: - Vehicles

/// What one of you has and the other doesn't, rarest first. Each opens its page in the book.
struct StatsVehiclesView: View {
    let mine: SharedStats
    let theirs: SharedStats
    var spot: StatsSpot?
    let onOpen: (BookRoute, StatsSpot) -> Void
    @State private var tab: Tab = .toCatch
    @State private var lists: [Tab: [Item]] = [:]
    @Namespace private var pill

    enum Tab: CaseIterable {
        case toCatch, onlyMine, shared

        var label: String {
            switch self {
            case .toCatch: String(localized: "Yet to catch")
            case .onlyMine: String(localized: "Only yours")
            case .shared: String(localized: "Shared")
            }
        }
    }

    struct Item: Identifiable {
        let key: VehicleKey
        let model: VehicleModel?
        var id: Int { key.raw }
    }

    var body: some View {
        ScrollViewReader { scroll in
            page.onAppear {
                guard lists.isEmpty else { return }
                lists = Self.sorted(mine: mine.collection ?? [], theirs: theirs.collection ?? [])
                guard case .vehicles(let was, let key) = spot else { return }
                tab = was
                // Once the list is in.
                Task { scroll.scrollTo(key.raw, anchor: .center) }
            }
        }
    }

    private var page: some View {
        let items = lists[tab] ?? []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SlidingPillBar(options: Tab.allCases, selected: tab, namespace: pill, title: \.label) { tab = $0 }
                    .padding(.horizontal, -22)
                Text("\(tab.label): \(items.count.formatted())")
                    .font(TaborFont.grotesk(26, 650))
                    .padding(.top, 22)
                Text(note)
                    .font(TaborFont.grotesk(15))
                    .foregroundStyle(Palette.routeInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
                ForEach(items) { item in row(item) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 40)
            .fitScrollWidth()
        }
        .scrollIndicators(.hidden)
        .background(Palette.bg)
        .navigationTitle("Collections")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var note: String {
        switch tab {
        case .toCatch: String(localized: "In \(theirs.displayName)'s book, but not in yours yet. Rarest first.")
        case .onlyMine: String(localized: "In your book, but not in \(theirs.displayName)'s. Rarest first.")
        case .shared: String(localized: "In both books. Rarest first.")
        }
    }

    private static func sorted(mine: Set<VehicleKey>, theirs: Set<VehicleKey>) -> [Tab: [Item]] {
        let models = Fleet.catalog.vehiclesByKey()
        func list(_ keys: Set<VehicleKey>) -> [Item] {
            keys.map { Item(key: $0, model: models[$0]) }.sorted { a, b in
                let fa = a.model?.fleet ?? .max, fb = b.model?.fleet ?? .max
                return fa != fb ? fa < fb : a.key < b.key
            }
        }
        return [.toCatch: list(theirs.subtracting(mine)), .onlyMine: list(mine.subtracting(theirs)), .shared: list(mine.intersection(theirs))]
    }

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        let content = HStack(spacing: 12) {
            Image(systemName: item.model?.kind == .tram ? "tram.fill" : "bus.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tab == .shared ? Palette.bg : .white)
                .frame(width: 44, height: 44)
                .background(tab == .toCatch ? Side.friend.fill : tab == .onlyMine ? Side.me.fill : Palette.ink,
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.model?.name ?? String(localized: "Not in your fleet data yet")).font(TaborFont.grotesk(16, 600)).lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 7) {
                    TierNumber(number: item.key.number, tier: item.model?.tier ?? .common, size: 12)
                    if let model = item.model {
                        Text("\(model.fleet) in the fleet").font(TaborFont.grotesk(13)).foregroundStyle(Palette.sub)
                    }
                }
            }
            Spacer(minLength: 0)
            if item.model != nil {
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.sub)
            }
        }
        .frame(minHeight: 72)
        .overlay(alignment: .top) { Rectangle().fill(Palette.track).frame(height: 1) }
        .contentShape(Rectangle())
        if let model = item.model {
            Button { onOpen(.vehicle(modelId: model.id, number: item.key.number), .vehicles(tab, item.key)) } label: { content }
                .buttonStyle(RowPressStyle())
        } else {
            content
        }
    }
}
