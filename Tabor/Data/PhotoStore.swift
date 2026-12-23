import ImageIO
import os
import Photos
import UIKit
import UniformTypeIdentifiers

/// Catch photos live in Application Support; stickers load downsampled thumbnails.
enum PhotoStore {
    private static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// For Settings' storage line.
    static var folder: URL { dir }

    struct CacheSnapshot: Sendable {
        let fileGen: UInt64
        let globalGen: UInt64
    }

    private struct CacheState {
        var keys: [String: Set<String>] = [:]
        var aspects: [String: Double] = [:]
        var fileGen: [String: UInt64] = [:]
        var globalGen: UInt64 = 0

        func matches(_ snapshot: CacheSnapshot, for file: String) -> Bool {
            (fileGen[file] ?? 0) == snapshot.fileGen && globalGen == snapshot.globalGen
        }
    }

    private nonisolated(unsafe) static let cache = NSCache<NSString, UIImage>()
    private static let cacheState = OSAllocatedUnfairLock(initialState: CacheState())
    private static let exifDateFormatter = exifFormatter("yyyy:MM:dd HH:mm:ss")
    /// With the photo's own offset from UTC after it, "+02:00".
    private static let exifZonedDateFormatter = exifFormatter("yyyy:MM:dd HH:mm:ssXXX")

    private static func exifFormatter(_ format: String) -> OSAllocatedUnfairLock<DateFormatter> {
        let f = DateFormatter()
        f.dateFormat = format
        f.locale = Locale(identifier: "en_US_POSIX")
        return OSAllocatedUnfairLock(initialState: f)
    }

    private static func cacheKey(_ file: String, maxPixel: Int) -> String { "\(file)@\(maxPixel)" }

    static func snapshot(for file: String) -> CacheSnapshot {
        cacheState.withLock { CacheSnapshot(fileGen: $0.fileGen[file] ?? 0, globalGen: $0.globalGen) }
    }

    static func seedCache(_ image: UIImage, for file: String, maxPixel: Int, snapshot: CacheSnapshot? = nil) {
        if snapshot == nil, !exists(file) { return }
        let key = cacheKey(file, maxPixel: maxPixel)
        cacheState.withLock { state in
            if let snapshot, !state.matches(snapshot, for: file) { return }
            cache.setObject(image, forKey: key as NSString)
            state.keys[file, default: []].insert(key)
        }
    }

    @discardableResult
    private static func storeThumbnail(_ image: UIImage, for file: String, maxPixel: Int, snapshot: CacheSnapshot) -> Bool {
        let key = cacheKey(file, maxPixel: maxPixel)
        return cacheState.withLock { state in
            guard state.matches(snapshot, for: file) else { return false }
            cache.setObject(image, forKey: key as NSString)
            state.keys[file, default: []].insert(key)
            return true
        }
    }

    private static func evictCache(for file: String) {
        cacheState.withLock { state in
            let keys = state.keys.removeValue(forKey: file) ?? []
            for key in keys { cache.removeObject(forKey: key as NSString) }
            state.aspects.removeValue(forKey: file)
            state.fileGen[file, default: 0] &+= 1
        }
    }

    static func save(_ data: Data, ext: String = "jpg") -> String? {
        let name = UUID().uuidString + "." + ext
        do {
            try data.write(to: dir.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func url(_ file: String) -> URL { dir.appendingPathComponent(file) }

    static func exists(_ file: String) -> Bool { FileManager.default.fileExists(atPath: url(file).path) }

    /// Writes a file under a given name (restoring a backup keeps the original names).
    static func write(_ data: Data, name: String) throws {
        try data.write(to: url(name), options: .atomic)
        // Small copies of whatever had the name before aren't of this.
        ThumbStore.remove(name)
        evictCache(for: name)
    }

    static func delete(_ file: String) {
        try? FileManager.default.removeItem(at: url(file))
        ThumbStore.remove(file)
        evictCache(for: file)
    }

    /// Removes every stored photo and sticker (the folder itself stays).
    static func deleteAll() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)
        }
        ThumbStore.removeAll()
        cacheState.withLock { state in
            cache.removeAllObjects()
            state.keys.removeAll()
            state.aspects.removeAll()
            state.fileGen.removeAll()
            state.globalGen &+= 1
        }
    }

    /// The book's own copy of a catch: the app never shows it bigger than a screen, so it keeps
    /// 1600 px on the long side as HEIC, 300–400 KB instead of 1–2 MB of JPEG (JPEG at the same
    /// size would need to look visibly worse). Upright, with its metadata. The shot saved to
    /// Photos stays full size. Nil if it can't be re-encoded or wouldn't be smaller.
    static func compact(_ data: Data, maxPixel: Int = 1600, quality: Double = 0.6) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              var props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        // Drawn upright already: drop the rotation and the old size from the metadata.
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props[kCGImagePropertyPixelWidth] = nil
        props[kCGImagePropertyPixelHeight] = nil
        props[kCGImageDestinationLossyCompressionQuality] = quality
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        // Already small (an old or low-res photo): the original is as good and no bigger.
        return out.length < data.count ? out as Data : nil
    }

    /// A sticker as stored: cut as PNG for its see-through edge, which runs to 0.5–2 MB, while
    /// HEIC keeps the edge too at about a tenth of that. 0.75, not the photos'
    /// 0.6: at 100% the white border's edge and the livery can't be told from the PNG.
    /// Nil if it can't be re-encoded or wouldn't be smaller.
    static func compactSticker(_ png: Data, quality: Double = 0.75) -> Data? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out.length < png.count ? out as Data : nil
    }

    /// "heic" for the book's own copies and imports shot on an iPhone, "jpg" for other shots — so shared
    /// files open everywhere with the right type.
    static func fileExtension(of data: Data) -> String {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let id = CGImageSourceGetType(src),
              let ext = UTType(id as String)?.preferredFilenameExtension
        else { return "jpg" }
        return ext == "jpeg" ? "jpg" : ext
    }

    /// Crops a camera shot to the part shown inside `frame`, given the preview filled a view
    /// of `viewSize` (aspect-fill, like the capture preview). Re-encodes as an upright JPEG,
    /// keeping the EXIF/GPS metadata.
    /// `angle` is the capture's (`Viewfinder.region(…angle:)`): a shot held on its side is
    /// cut to brackets the screen turned with it.
    /// `file` is where the whole shot is kept.
    static func crop(_ data: Data, viewSize: CGSize, frame: CGRect, angle: Double, file: ShotFile) -> (Data, FullShot)? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        guard let (photo, region) = crop(data, region: { size in
            Viewfinder.region(of: frame, in: viewSize, imageSize: size, angle: angle)
        }) else { return nil }
        return (photo, FullShot(file: file, region: region))
    }

    /// Crops to `region`, in 0–1 of the upright image (top-left origin). Same encoding as above.
    static func crop(_ data: Data, region: CGRect) -> Data? {
        crop(data) { _ in region }?.0
    }

    private static func crop(_ data: Data, region: (CGSize) -> CGRect?) -> (Data, CGRect)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // Full-size, upright decode.
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
        ]
        guard let upright = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let iw = CGFloat(upright.width), ih = CGFloat(upright.height)
        guard let r = region(CGSize(width: iw, height: ih)) else { return nil }
        let rect = CGRect(x: r.minX * iw, y: r.minY * ih, width: r.width * iw, height: r.height * ih).integral
        guard rect.width > 100, rect.height > 100, let cut = upright.cropping(to: rect) else { return nil }

        var meta = props
        meta[kCGImagePropertyOrientation] = 1
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        meta[kCGImagePropertyPixelWidth] = nil
        meta[kCGImagePropertyPixelHeight] = nil
        meta[kCGImageDestinationLossyCompressionQuality] = 0.92
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cut, meta as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (out as Data, r) : nil
    }

    /// Decodes a downsampled, upright copy of an image without touching the full-res pixels.
    static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Width over height as the photo is seen (EXIF rotation applied), from its header alone.
    static func aspect(_ file: String) -> Double? {
        let lookup = cacheState.withLock { state -> (aspect: Double?, snapshot: CacheSnapshot) in
            if let cached = state.aspects[file] {
                return (cached, CacheSnapshot(fileGen: 0, globalGen: 0))
            }
            return (nil, CacheSnapshot(fileGen: state.fileGen[file] ?? 0, globalGen: state.globalGen))
        }
        if let cached = lookup.aspect { return cached }
        guard let src = CGImageSourceCreateWithURL(url(file) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double,
              w > 0, h > 0
        else { return nil }
        // Orientations 5–8 are turned a quarter.
        let turned = (props[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        let ratio = turned ? h / w : w / h
        cacheState.withLock { state in
            guard state.matches(lookup.snapshot, for: file) else { return }
            state.aspects[file] = ratio
        }
        return ratio
    }

    static func thumbnail(_ file: String, maxPixel: Int) -> UIImage? {
        let key = cacheKey(file, maxPixel: maxPixel)
        let lookup = cacheState.withLock { state -> (image: UIImage?, snapshot: CacheSnapshot) in
            if let hit = cache.object(forKey: key as NSString) {
                return (hit, CacheSnapshot(fileGen: 0, globalGen: 0))
            }
            return (nil, CacheSnapshot(fileGen: state.fileGen[file] ?? 0, globalGen: state.globalGen))
        }
        if let hit = lookup.image { return hit }
        // A list's size: there may be a small copy ready, far quicker to open than the picture.
        let small = maxPixel <= ThumbStore.limit
        if small, let ready = ThumbStore.load(file, maxPixel: maxPixel) {
            storeThumbnail(ready, for: file, maxPixel: maxPixel, snapshot: lookup.snapshot)
            return ready
        }
        guard let src = CGImageSourceCreateWithURL(url(file) as CFURL, nil),
              let cg = thumbnail(from: src, maxPixel: maxPixel) else { return nil }
        // Decoded once into what the screen draws as it is. A HEIC sticker decodes with straight
        // (not premultiplied) alpha, which the screen otherwise converts again on every redraw:
        // scrolling past stickers jittered.
        let img = UIImage(cgImage: cg).preparingForDisplay() ?? UIImage(cgImage: cg)
        let stored = storeThumbnail(img, for: file, maxPixel: maxPixel, snapshot: lookup.snapshot)
        if small && stored { ThumbStore.keep(cg, of: file, maxPixel: maxPixel) }
        return img
    }

    /// A picture scaled down, upright, as every thumbnail in the app is made.
    static func thumbnail(from src: CGImageSource, maxPixel: Int) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Date and GPS position embedded in a photo, if any (imported shots).
    static func metadata(_ data: Data) -> (date: Date?, latitude: Double?, longitude: Double?) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return (nil, nil, nil) }
        var date: Date?
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            // The time where it was taken, which isn't the phone's when you import a Warsaw photo abroad.
            if let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String {
                date = exifZonedDateFormatter.withLock { $0.date(from: s + offset) }
            }
            date = date ?? exifDateFormatter.withLock { $0.date(from: s) }
        }
        guard let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              var lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              var lon = gps[kCGImagePropertyGPSLongitude] as? Double
        else { return (date, nil, nil) }
        if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
        if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
        return (date, lat, lon)
    }

    /// Adds the full-res shot to the system photo library (add-only permission).
    static func saveToGallery(_ data: Data) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return }
        try? await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }
}

/// Each crop has its own frame, but all copies of a draft share the same original.
struct FullShot: Sendable {
    let file: ShotFile
    var region: CGRect
}

/// A camera shot as the sensor took it, on disk until it's in the book: for CROP, and because iOS
/// closes TABOR in the background when it needs the memory. A shot still being read, in rapid
/// fire's pile or on its reveal went with it, bus long gone. The file goes when the catch is stuck
/// in or turned down, or with the last draft that holds it; one that outlives the app comes back at
/// the next launch, the way the Lock Screen camera's shots do (`CatchView.takePending`).
final class ShotFile: Sendable {
    // A read or discard queued immediately after capture must follow the write.
    private static let queue = DispatchQueue(label: "tabor.fullShots", qos: .utility)
    private static let folder = URL.applicationSupportDirectory.appending(path: "Shots")
    /// What the last launch left behind.
    static let left = URL.applicationSupportDirectory.appending(path: "Shots left")
    /// A shot that has come back this often and still isn't in the book may be what closes the app.
    private static let mostReturns = 3

    private let id: String
    let shot: LockedShot
    private var url: URL { Self.folder.appending(path: "\(id).jpg") }

    /// At launch, before anything is shot.
    static func prepare() {
        queue.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil), !files.isEmpty else { return }
            try? fm.createDirectory(at: left, withIntermediateDirectories: true)
            for file in files {
                // One that was brought back last time is in both: this copy counts how often.
                let to = left.appending(path: file.lastPathComponent)
                try? fm.removeItem(at: to)
                try? fm.moveItem(at: file, to: to)
            }
        }
    }

    /// Whether the last launch left any, once `prepare` is through.
    static func anyLeft() async -> Bool {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: LockedShot.hasShots(in: left)) }
        }
    }

    static func clearLeft() {
        queue.async { try? FileManager.default.removeItem(at: left) }
    }

    init(_ data: Data, shot: LockedShot, id: String = UUID().uuidString) {
        self.id = id
        self.shot = shot
        Self.queue.async { try? shot.save(data, in: Self.folder, id: id) }
    }

    /// Every shot in a Lock Screen session's folder or in `left`, kept as the app's own from here on.
    static func all(in folder: URL) -> [(photo: Data, file: ShotFile)] {
        LockedShot.all(in: folder).compactMap { id, photo, shot in
            var shot = shot
            if folder == left { shot.returns = (shot.returns ?? 0) + 1 }
            guard shot.returns ?? 0 <= mostReturns else { return nil }
            return (photo, ShotFile(photo, shot: shot, id: id))
        }
    }

    /// Notes where it was taken, once that's worked out.
    func placed(_ tag: Geotag) {
        var shot = shot
        shot.latitude = tag.coordinate?.latitude
        shot.longitude = tag.coordinate?.longitude
        shot.street = tag.street
        shot.district = tag.district
        Self.queue.async { [url, id] in
            // Stuck in meanwhile: there's nothing to add to.
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try? shot.save(in: Self.folder, id: id)
        }
    }

    var data: Data? {
        Self.queue.sync { try? Data(contentsOf: url, options: .mappedIfSafe) }
    }

    func discard() {
        Self.queue.async { [url] in
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("json"))
        }
    }

    deinit { discard() }
}
