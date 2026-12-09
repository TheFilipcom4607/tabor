import CoreGraphics

public enum Viewfinder {
    /// Where `frame` (a rect in a view that shows an image aspect-filled) falls in that image,
    /// normalised to 0…1 with a top-left origin and clipped to the image. Nil when the view,
    /// the image or the overlap is empty.
    public static func region(of frame: CGRect, in viewSize: CGSize, imageSize: CGSize) -> CGRect? {
        guard viewSize.width > 0, viewSize.height > 0, imageSize.width > 0, imageSize.height > 0 else { return nil }
        let scale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let offX = (viewSize.width - imageSize.width * scale) / 2
        let offY = (viewSize.height - imageSize.height * scale) / 2
        let r = CGRect(x: (frame.minX - offX) / scale / imageSize.width,
                       y: (frame.minY - offY) / scale / imageSize.height,
                       width: frame.width / scale / imageSize.width,
                       height: frame.height / scale / imageSize.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return r.isNull || r.isEmpty ? nil : r
    }

    /// The same for a shot taken however the phone was held, whose upright photo is turned
    /// from what the (portrait) screen showed. `angle` is the capture's: 90 upright, 0 with
    /// the phone's top to the left, 180 to the right, 270 upside down. The region is found in
    /// the image as the screen showed it, then turned with the photo.
    public static func region(of frame: CGRect, in viewSize: CGSize, imageSize: CGSize, angle: Double) -> CGRect? {
        let sideways = angle == 0 || angle == 180
        let shown = sideways ? CGSize(width: imageSize.height, height: imageSize.width) : imageSize
        guard let r = region(of: frame, in: viewSize, imageSize: shown) else { return nil }
        switch angle {
        // The screen's right edge is the photo's top, its top edge the photo's left.
        case 0: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        // The screen's left edge is the photo's top, its bottom edge the photo's left.
        case 180: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        // Upside down: the photo is the screen turned half round.
        case 270: return CGRect(x: 1 - r.maxX, y: 1 - r.maxY, width: r.width, height: r.height)
        default: return r
        }
    }
}
