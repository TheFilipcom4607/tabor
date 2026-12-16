import SwiftUI

/// Zoom in on a far vehicle the read and the cut both missed (#94): pinch and drag until it
/// fills the frame, and the catch is read again from just that part of the photo.
/// A camera shot also offers the whole picture the sensor took, with the brackets' frame on
/// it to move: a shot taken without aiming often has the vehicle above or below the brackets.
struct CropSheet: View {
    let photo: Data
    let preview: UIImage?
    /// The shot before the cut to the brackets, when there was one.
    var full: FullShot? = nil
    let onRead: (Pick) -> Void

    /// What to read again.
    enum Pick {
        /// A part of the catch's photo, in 0–1 of it.
        case zoom(CGRect)
        /// A new place for the frame on the whole shot, in 0–1 of that.
        case frame(CGRect)
    }

    private enum Mode { case zoom, frame }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.wide) private var wide
    @Environment(\.tall) private var tall

    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseScale: CGFloat = 1
    @State private var baseOffset: CGSize = .zero
    @State private var frame: CGSize = .zero
    @State private var mode = Mode.zoom
    /// The whole shot, and the frame on it (0–1) as moved so far.
    @State private var wholeImage: UIImage?
    @State private var region: CGRect = .zero
    @State private var baseRegion: CGRect = .zero

    private let maxScale: CGFloat = 10
    @Namespace private var modePill

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Text("Cancel")
                        .font(.body)
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 7) {
                Mono("CROP", size: 12, spacing: 0.16, color: Palette.yellow)
                ScreenTitle(text: mode == .zoom ? String(localized: "Zoom in on the vehicle")
                                                : String(localized: "Move the frame"))
                Group {
                    if mode == .zoom {
                        Text("Pinch until it fills the frame, or double-tap it. The number is read again from what's inside.")
                    } else {
                        Text("This is the whole shot. Drag the frame onto the vehicle, or pinch to resize it. The number is read again from what's inside.")
                    }
                }
                .font(TaborFont.grotesk(14.5))
                .foregroundStyle(Palette.sub)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 26)
            .padding(.top, 8)

            if full != nil {
                modeSwitch
                    .padding(.horizontal, 26)
                    .padding(.top, 14)
            }

            if mode == .frame {
                GeometryReader { geo in wholeShot(in: geo.size) }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 18)
            } else {
            GeometryReader { geo in
                let shown = image ?? preview
                let aspect = shown.map { $0.size.width / max($0.size.height, 1) } ?? 0.75
                let fit = Self.fit(aspect: aspect, in: geo.size)
                ZStack {
                    if let shown {
                        Image(uiImage: shown)
                            .resizable()
                            .frame(width: fit.width, height: fit.height)
                            .scaleEffect(scale)
                            .offset(offset)
                    }
                    ViewfinderBrackets().padding(6).allowsHitTesting(false)
                }
                .frame(width: fit.width, height: fit.height)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
                .contentShape(Rectangle())
                .gesture(pinch(fit).simultaneously(with: pan(fit)))
                .onTapGesture(count: 2) { point in zoom(at: point, in: fit) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: fit, initial: true) { _, new in frame = new }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            }

            VStack(spacing: 8) {
                if mode == .frame {
                    Text("Drag the frame, or pinch to resize it.")
                        .font(TaborFont.grotesk(12.5))
                        .foregroundStyle(Palette.sub)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .opacity(moved ? 0 : 1)
                        .accessibilityHidden(moved)
                        .animation(.easeInOut(duration: 0.2), value: moved)
                } else {
                Text("Pinch or double-tap to zoom in before reading.")
                    .font(TaborFont.grotesk(12.5))
                    .foregroundStyle(Palette.sub)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .opacity(scale < 1.3 ? 1 : 0)
                    .accessibilityHidden(scale >= 1.3)
                    .animation(.easeInOut(duration: 0.2), value: scale < 1.3)
                }

                Button {
                    Haptics.shared.tick()
                    onRead(mode == .frame ? .frame(region) : .zoom(Self.region(scale: scale, offset: offset, in: frame)))
                } label: {
                    Text("Read this")
                        .font(TaborFont.grotesk(16, 700))
                        .frame(maxWidth: .infinity)
                        .padding(17)
                        .foregroundStyle(Palette.bg)
                        .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(StickerPressStyle())
                .disabled(!ready)
                .opacity(ready ? 1 : 0.4)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 20)
        }
        .wideColumn(wide || tall)
        .foregroundStyle(Palette.ink)
        .background(Palette.bg.ignoresSafeArea())
        .windowControlsClearance()
        .task {
            // The reveal's preview is only 900 px: too coarse to aim at a far vehicle.
            let photo = photo
            image = await Task.detached(priority: .userInitiated) {
                PhotoStore.downsample(photo, maxPixel: 2400).map(UIImage.init(cgImage:))
            }.value
        }
        .task {
            guard let full else { return }
            region = full.region
            baseRegion = full.region
            wholeImage = await Task.detached(priority: .userInitiated) {
                full.data.flatMap { PhotoStore.downsample($0, maxPixel: 2400) }.map(UIImage.init(cgImage:))
            }.value
        }
    }

    private var ready: Bool { mode == .frame ? moved && wholeImage != nil : scale >= 1.3 }

    /// The frame isn't where the shutter put it any more.
    private var moved: Bool {
        guard let full else { return false }
        let a = full.region, b = region
        return abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) > 0.005
    }

    // MARK: - Moving the frame

    /// ZOOM or MOVE FRAME, like CATCH's modes.
    private var modeSwitch: some View {
        HStack(spacing: 0) {
            ForEach([Mode.zoom, .frame], id: \.self) { m in
                let on = m == mode
                Button {
                    guard !on else { return }
                    Haptics.shared.tick()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { mode = m }
                } label: {
                    Text(m == .zoom ? String(localized: "Zoom in") : String(localized: "Move the frame"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? Palette.bg : Palette.ink.opacity(0.78))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if on { Capsule().fill(Palette.yellow).matchedGeometryEffect(id: "cropMode", in: modePill) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Palette.card, in: Capsule())
        .overlay(Capsule().stroke(Palette.hairline))
    }

    /// The whole shot with the frame on it, dimmed outside.
    @ViewBuilder
    private func wholeShot(in space: CGSize) -> some View {
        let aspect = wholeImage.map { $0.size.width / max($0.size.height, 1) } ?? 0.75
        let fit = Self.fit(aspect: aspect, in: space)
        let box = CGRect(x: region.minX * fit.width, y: region.minY * fit.height,
                         width: region.width * fit.width, height: region.height * fit.height)
        ZStack(alignment: .topLeading) {
            if let wholeImage {
                Image(uiImage: wholeImage)
                    .resizable()
                    .frame(width: fit.width, height: fit.height)
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: fit))
                    p.addRect(box)
                }
                .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(.white.opacity(0.5), lineWidth: 1)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                ViewfinderBrackets()
                    .padding(4)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
            } else {
                Palette.card
                ProgressView().frame(width: fit.width, height: fit.height)
            }
        }
        .frame(width: fit.width, height: fit.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.hairline))
        .contentShape(Rectangle())
        .gesture(moveFrame(fit).simultaneously(with: resizeFrame()))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(wholeImage != nil)
    }

    private func moveFrame(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard size.width > 0, size.height > 0 else { return }
                var r = baseRegion
                r.origin.x += value.translation.width / size.width
                r.origin.y += value.translation.height / size.height
                region = Self.keepInside(r)
            }
            .onEnded { _ in baseRegion = region }
    }

    /// Bigger or smaller about its middle, keeping its shape.
    private func resizeFrame() -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let b = baseRegion
                // At least a fifth of the photo across; at most what fits in it.
                let most = min(1 / max(b.width, 0.01), 1 / max(b.height, 0.01))
                let s = min(most, max(0.2 / max(b.width, 0.01), value.magnification))
                let w = b.width * s, h = b.height * s
                region = Self.keepInside(CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h))
            }
            .onEnded { _ in baseRegion = region }
    }

    /// The frame stays on the photo.
    static func keepInside(_ r: CGRect) -> CGRect {
        let w = min(r.width, 1), h = min(r.height, 1)
        return CGRect(x: min(max(r.minX, 0), 1 - w), y: min(max(r.minY, 0), 1 - h), width: w, height: h)
    }

    // MARK: - Gestures

    private func pinch(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let s = min(maxScale, max(1, baseScale * value.magnification))
                // The spot between your fingers stays under them, as in Photos.
                let p = value.startLocation
                let u = CGSize(width: (p.x - size.width / 2 - baseOffset.width) / baseScale,
                               height: (p.y - size.height / 2 - baseOffset.height) / baseScale)
                scale = s
                offset = Self.clamp(CGSize(width: p.x - size.width / 2 - u.width * s,
                                           height: p.y - size.height / 2 - u.height * s), scale: s, in: size)
            }
            .onEnded { _ in commit() }
    }

    private func pan(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let o = CGSize(width: baseOffset.width + value.translation.width, height: baseOffset.height + value.translation.height)
                offset = Self.clamp(o, scale: scale, in: size)
            }
            .onEnded { _ in commit() }
    }

    private func commit() {
        baseScale = scale
        baseOffset = offset
    }

    /// Double-tap: zoom in a step with the tapped spot brought to the middle; at full zoom, back out.
    private func zoom(at point: CGPoint, in size: CGSize) {
        Haptics.shared.tick()
        let s = scale >= maxScale * 0.9 ? 1 : min(maxScale, scale * 2.5)
        // The tapped spot, from the photo's middle, in unzoomed points.
        let u = CGSize(width: (point.x - size.width / 2 - offset.width) / scale,
                       height: (point.y - size.height / 2 - offset.height) / scale)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            scale = s
            offset = Self.clamp(CGSize(width: -u.width * s, height: -u.height * s), scale: s, in: size)
        }
        commit()
    }

    // MARK: - Geometry

    /// The photo's frame: as big as fits, at the photo's own shape.
    static func fit(aspect: CGFloat, in space: CGSize) -> CGSize {
        guard space.width > 0, space.height > 0 else { return .zero }
        return space.width / space.height > aspect
            ? CGSize(width: space.height * aspect, height: space.height)
            : CGSize(width: space.width, height: space.width / aspect)
    }

    /// The photo always covers the frame.
    static func clamp(_ o: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let mx = (scale - 1) * size.width / 2, my = (scale - 1) * size.height / 2
        return CGSize(width: min(mx, max(-mx, o.width)), height: min(my, max(-my, o.height)))
    }

    /// What the frame shows, in 0–1 of the photo.
    static func region(scale: CGFloat, offset: CGSize, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let w = 1 / scale
        return CGRect(x: 0.5 - w / 2 - offset.width / (scale * size.width),
                      y: 0.5 - w / 2 - offset.height / (scale * size.height),
                      width: w, height: w)
    }
}

/// A camera shot as the sensor took it, before the cut to the brackets, and where that cut
/// sits in it. Kept on disk, not in memory: a rapid fire burst holds one for every shot.
struct FullShot: Sendable {
    let url: URL
    /// The catch's photo in the whole shot, in 0–1 of the upright shot.
    var region: CGRect

    var data: Data? { try? Data(contentsOf: url, options: .mappedIfSafe) }

    private static var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: "FullShots", directoryHint: .isDirectory)
    }

    /// Writes the shot away; nil if it couldn't be. Shots from earlier days go: nothing
    /// crops those any more.
    static func keep(_ data: Data, region: CGRect) -> FullShot? {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dayAgo = Date().addingTimeInterval(-86_400)
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where ((try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) < dayAgo {
            try? fm.removeItem(at: old)
        }
        let url = folder.appending(path: "\(UUID().uuidString).jpg")
        guard (try? data.write(to: url)) != nil else { return nil }
        return FullShot(url: url, region: region)
    }
}
