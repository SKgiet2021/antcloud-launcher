import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The moments between two screenshots: a snap preview, a menu, an error box that was gone before the next look.
/// Kept as small pictures, so that a whole step costs only one extra picture to the model.
actor Film {
    struct Shot: Sendable {
        let image: CGImage
        let thumb: [UInt8]
        let at: ContinuousClock.Instant
    }

    /// How much of the picture must change before another moment is kept.
    static let leastChange = 0.004
    /// Most moments kept at once.
    static let most = 12
    /// Each kept picture is at most this wide.
    static let width = 480

    /// Kept moments, oldest first.
    private(set) var shots: [Shot] = []

    /// Keeps a small copy of this picture, unless it looks like the one kept last.
    func add(_ image: CGImage) {
        let thumb = Eyes.thumb(image)
        if let last = shots.last, Eyes.change(last.thumb, thumb) <= Self.leastChange { return }
        shots.append(Shot(image: Self.small(image), thumb: thumb, at: .now))
        // Never the first or the last, and of the others the one nearest to its neighbours.
        while shots.count > Self.most {
            let cut = (1..<(shots.count - 1)).min { a, b in
                let nearA = Self.nearest(shots[a], shots[a - 1], shots[a + 1])
                let nearB = Self.nearest(shots[b], shots[b - 1], shots[b + 1])
                return nearA == nearB ? a < b : nearA < nearB
            }
            guard let cut else { break }
            shots.remove(at: cut)
        }
    }

    /// Up to 4 moments that differ most from both ends, in order of time, as one 2 x 2 grid of small pictures.
    /// nil when nothing in between differed from both: then there is nothing to tell.
    func strip(before: CGImage?, after: CGImage) -> Data? {
        guard !shots.isEmpty else { return nil }
        let first = before.map(Eyes.thumb), last = Eyes.thumb(after)
        var ranked: [(index: Int, score: Double)] = []
        for (i, shot) in shots.enumerated() {
            let fromBefore = first.map { Eyes.change($0, shot.thumb) } ?? 1
            let score = min(fromBefore, Eyes.change(shot.thumb, last))
            if score > Self.leastChange { ranked.append((i, score)) }
        }
        guard !ranked.isEmpty else { return nil }
        let chosen = ranked.sorted { $0.score > $1.score }.prefix(4).map { $0.index }.sorted()
        guard let grid = Self.grid(chosen.map { shots[$0].image }) else { return nil }
        return Self.encode(grid)
    }

    func clear() { shots.removeAll() }

    /// How different it is from the moments right beside it in time.
    private static func nearest(_ shot: Shot, _ before: Shot, _ after: Shot) -> Double {
        max(Eyes.change(before.thumb, shot.thumb), Eyes.change(shot.thumb, after.thumb))
    }

    private static func small(_ image: CGImage) -> CGImage {
        let width = min(Self.width, image.width), height = max(1, Int((Double(width) * Double(image.height) / Double(image.width)).rounded()))
        guard width > 0, let context = bitmap(width, height) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return context.makeImage() ?? image
    }

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.interpolationQuality = .high
        return context
    }

    /// 2 columns and 2 rows at most, numbered 1 to 4 in the top left corner of each.
    private static func grid(_ images: [CGImage]) -> CGImage? {
        guard let first = images.first, first.width > 0 else { return nil }
        let cellW = Self.width, columns = min(2, images.count), rows = (images.count + 1) / 2
        let cellH = max(1, Int((Double(cellW) * Double(first.height) / Double(first.width)).rounded()))
        let width = columns * cellW, height = rows * cellH
        guard let context = bitmap(width, height) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        for (i, image) in images.enumerated() {
            let cell = CGRect(x: CGFloat((i % 2) * cellW), y: CGFloat(height - (i / 2 + 1) * cellH), width: CGFloat(cellW), height: CGFloat(cellH))
            context.saveGState()
            context.clip(to: cell)
            context.draw(image, in: cell)
            context.restoreGState()
            number(i + 1, in: cell, on: context)
        }
        return context.makeImage()
    }

    private static func number(_ n: Int, in cell: CGRect, on context: CGContext) {
        let text = NSAttributedString(string: "\(n)", attributes: [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 34, nil),
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(text as CFAttributedString)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pad: CGFloat = 8
        let box = CGRect(x: cell.minX + 10, y: cell.maxY - 10 - ascent - descent - pad * 2, width: textW + pad * 2, height: ascent + descent + pad * 2)
        context.setFillColor(CGColor(gray: 0, alpha: 0.75))
        context.fill(box)
        context.textPosition = CGPoint(x: box.minX + pad, y: box.minY + pad + descent)
        CTLineDraw(line, context)
    }

    private static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
