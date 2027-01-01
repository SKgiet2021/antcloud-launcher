import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes the second picture for the voice: a close-up of the place in use, without pink numbers.
public enum AgentCloseUp {
    static let least = CGSize(width: 0.45, height: 0.40)
    static let most = CGSize(width: 0.62, height: 0.62)
    /// Room kept between the target and the edge of the close-up where the screen allows.
    static let edge: CGFloat = 0.05
    /// A target over this share of the screen gets no close-up.
    static let largestShare: CGFloat = 0.75
    /// A changed area over this share of the screen is not compact.
    static let compactShare: CGFloat = 0.5
    static let maxWidth = 1280
    static let maxBytes = 250_000
    static let quality = 0.8
    static let thumbWidth = 64
    static let thumbHeight = 36

    /// Where the close-up looks, all in 0...1; nil when there is nothing worth a close-up.
    public static func area(view: AgentView, previous: AgentView? = nil, focus: CGPoint? = nil) -> CGRect? {
        var target: CGRect?
        if let focus, focus.x.isFinite, focus.y.isFinite {
            target = CGRect(x: min(max(focus.x, 0), 1), y: min(max(focus.y, 0), 1), width: 0, height: 0)
        }
        if target == nil, let previous, let changed = changedRegion(previous, view), changed.width * changed.height <= compactShare {
            target = changed
        }
        if target == nil, let controls = view.sight.controls {
            target = windowBounds(controls)
        }
        guard let target else { return nil }
        return fit(target)
    }

    /// The close-up as JPEG data for this view, or nil when no area makes sense or the picture cannot be read.
    public static func closeUp(view: AgentView, previous: AgentView?, focus: CGPoint?) -> Data? {
        guard let rect = area(view: view, previous: previous, focus: focus) else { return nil }
        return closeUp(view: view, area: rect)
    }

    /// A fixed close-up of a third of the screen's width and height around a place, moved inside the screen at its edges.
    static func fixedArea(around point: CGPoint) -> CGRect {
        let side: CGFloat = 1 / 3
        let x = min(max(point.x - side / 2, 0), 1 - side)
        let y = min(max(point.y - side / 2, 0), 1 - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// The close-up of exactly this area, from the raw picture when it is there, never enlarged.
    static func closeUp(view: AgentView, area: CGRect) -> Data? {
        if let source = view.source, let data = render(source, area: area) { return data }
        return render(jpeg: view.sight.jpeg, area: area)
    }

    /// Crops the area from a raw picture in memory. Never upscales and is never wider than 1280 px.
    static func render(jpeg: Data, area: CGRect) -> Data? {
        guard !jpeg.isEmpty, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return render(image, area: area)
    }

    static func render(_ image: CGImage, area: CGRect) -> Data? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0, area.width > 0, area.height > 0 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let part = CGRect(x: area.minX * w, y: area.minY * h, width: area.width * w, height: area.height * h).integral.intersection(bounds)
        guard part.width >= 1, part.height >= 1, let cut = image.cropping(to: part) else { return nil }
        var picture = cut
        if cut.width > maxWidth {
            guard let shrunk = scaled(cut, width: maxWidth) else { return nil }
            picture = shrunk
        }
        var level = Self.quality
        for _ in 0..<12 {
            guard let data = encode(picture, quality: level) else { return nil }
            if data.count <= maxBytes { return data }
            if level > 0.35 {
                level = max(0.35, level - 0.1)
            } else if picture.width > 64 {
                level = 0.6
                picture = scaled(picture, width: max(1, Int(CGFloat(picture.width) * 0.8))) ?? picture
            } else {
                return data
            }
        }
        return encode(picture, quality: 0.3)
    }

    private static func scaled(_ image: CGImage, width: Int) -> CGImage? {
        let w = max(1, min(width, image.width))
        let h = max(1, Int((CGFloat(w) * CGFloat(image.height) / CGFloat(image.width)).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func encode(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// The bounding box of the tiny copy's changed cells, in 0...1. nil when nothing changed or none is there.
    static func changedRegion(_ old: AgentView, _ new: AgentView) -> CGRect? {
        let a = old.sight.thumb, b = new.sight.thumb
        let w = thumbWidth, h = thumbHeight
        guard a.count == w * h, b.count == w * h else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w
            for x in 0..<w where abs(Int(a[row + x]) - Int(b[row + x])) > 6 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h),
                      width: CGFloat(maxX - minX + 1) / CGFloat(w), height: CGFloat(maxY - minY + 1) / CGFloat(h))
    }

    /// The front window's bounds as the helper's enabled controls show them.
    static func windowBounds(_ controls: ControlList) -> CGRect? {
        let screen = CGRect(x: 0, y: 0, width: 1, height: 1)
        var union: CGRect?
        for c in controls.all where c.enabled {
            let b = c.box.standardized.intersection(screen)
            guard !b.isNull, !b.isEmpty, b.width > 0, b.height > 0 else { continue }
            union = union.map { $0.union(b) } ?? b
        }
        return union
    }

    /// Grows a target to the close-up's size range, inside the screen and with room around it.
    static func fit(_ raw: CGRect) -> CGRect? {
        let target = raw.standardized
        guard target.minX.isFinite, target.minY.isFinite, target.width.isFinite, target.height.isFinite else { return nil }
        guard target.width * target.height <= largestShare else { return nil }
        let w = min(most.width, max(least.width, target.width + 2 * edge))
        let h = min(most.height, max(least.height, target.height + 2 * edge))
        let x = min(max(target.midX - w / 2, 0), 1 - w)
        let y = min(max(target.midY - h / 2, 0), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
