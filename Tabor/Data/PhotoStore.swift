import ImageIO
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

    private static let cache = NSCache<NSString, UIImage>()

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
    }

    static func delete(_ file: String) {
        try? FileManager.default.removeItem(at: url(file))
        ThumbStore.remove(file)
        cache.removeAllObjects()
    }

    /// Removes every stored photo and sticker (the folder itself stays).
    static func deleteAll() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)
        }
        ThumbStore.removeAll()
        cache.removeAllObjects()
    }

    static let compactedMaxPixel = 1600

    /// The book's own copy of a catch: the app never shows it bigger than a screen, so it keeps
    /// 1600 px on the long side as HEIC, 300–400 KB instead of 1–2 MB of JPEG (JPEG at the same
    /// size would need to look visibly worse). Upright, with its metadata. The shot saved to
    /// Photos stays full size. Nil if it can't be re-encoded or wouldn't be smaller.
    static func compact(_ data: Data, maxPixel: Int = compactedMaxPixel, quality: Double = 0.6) -> Data? {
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
    static func crop(_ data: Data, viewSize: CGSize, frame: CGRect, angle: Double = 90) -> Data? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        return crop(data) { size in Viewfinder.region(of: frame, in: viewSize, imageSize: size, angle: angle) }
    }

    /// Crops to `region`, in 0–1 of the upright image (top-left origin). Same encoding as above.
    static func crop(_ data: Data, region: CGRect) -> Data? {
        crop(data) { _ in region }
    }

    private static func crop(_ data: Data, region: (CGSize) -> CGRect?) -> Data? {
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
        return CGImageDestinationFinalize(dest) ? out as Data : nil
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

    /// Pixel dimensions from the image header alone (no pixel decode).
    static func pixelSize(_ file: String) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url(file) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0
        else { return nil }
        return (w, h)
    }

    /// True if a photo still needs shrinking (non-HEIC, or an uncompacted HEIC > 1600 px).
    static func needsPhotoCompaction(_ file: String) -> Bool {
        if !file.lowercased().hasSuffix(".heic") { return true }
        guard let size = pixelSize(file) else { return false }
        return max(size.width, size.height) > compactedMaxPixel
    }

    /// Width over height as the photo is seen (EXIF rotation applied), from its header alone.
    static func aspect(_ file: String) -> Double? {
        guard let src = CGImageSourceCreateWithURL(url(file) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double,
              w > 0, h > 0
        else { return nil }
        // Orientations 5–8 are turned a quarter.
        let turned = (props[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        return turned ? h / w : w / h
    }

    static func thumbnail(_ file: String, maxPixel: Int) -> UIImage? {
        let key = "\(file)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        // A list's size: there may be a small copy ready, far quicker to open than the picture.
        let small = maxPixel <= ThumbStore.limit
        if small, let ready = ThumbStore.load(file, maxPixel: maxPixel) {
            cache.setObject(ready, forKey: key)
            return ready
        }
        guard let src = CGImageSourceCreateWithURL(url(file) as CFURL, nil),
              let cg = thumbnail(from: src, maxPixel: maxPixel) else { return nil }
        if small { ThumbStore.keep(cg, of: file, maxPixel: maxPixel) }
        // Decoded once into what the screen draws as it is. A HEIC sticker decodes with straight
        // (not premultiplied) alpha, which the screen otherwise converts again on every redraw:
        // scrolling past stickers jittered.
        let img = UIImage(cgImage: cg).preparingForDisplay() ?? UIImage(cgImage: cg)
        cache.setObject(img, forKey: key)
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
            let f = DateFormatter()
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            f.locale = Locale(identifier: "en_US_POSIX")
            date = f.date(from: s)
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
