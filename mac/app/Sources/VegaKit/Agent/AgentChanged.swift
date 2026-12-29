import CoreGraphics
import Foundation
import ImageIO

/// Compares the raw pictures of two looks, before the pink numbers were drawn.
enum AgentChanged {
    /// What the pixel compare found. `cells` is 0 for unchanged and non-zero for a clear change,
    /// without pointer, caret or clock.
    struct Analysis {
        let width: Int
        let height: Int
        let cells: [UInt8]
        let moving: Bool
        let anyChanged: Bool
    }

    static let gridWidth = 400
    private static let cellNoise = 30
    private static let movingShare = 0.6

    /// The pixel compare of two sights. nil when a raw picture is missing or cannot be read.
    static func analysis(_ old: Sight, _ new: Sight) -> Analysis? {
        guard let a = grey(old.jpeg, size: old.size), let b = grey(new.jpeg, size: new.size),
              a.w == b.w, a.h == b.h else { return nil }
        let w = a.w, h = a.h, count = w * h
        var raw = [UInt8](repeating: 0, count: count)
        var changed = 0
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                raw.withUnsafeMutableBufferPointer { rp in
                    let ap = pa.baseAddress!, bp = pb.baseAddress!, r = rp.baseAddress!
                    var i = 0
                    while i < count {
                        let d = Int(ap[i]) - Int(bp[i])
                        if d > cellNoise || d < -cellNoise {
                            r[i] = 1
                            changed += 1
                        }
                        i += 1
                    }
                }
            }
        }
        let share = Double(changed) / Double(max(1, count))
        // Almost the whole picture differs: a new page or window as well as a video or a game. Always a change.
        if share >= movingShare {
            return Analysis(width: w, height: h, cells: raw, moving: true, anyChanged: true)
        }
        if changed == 0 {
            return Analysis(width: w, height: h, cells: raw, moving: false, anyChanged: false)
        }
        let oldWords = wordBoxes(old), newWords = wordBoxes(new)
        var kept = 0
        var lone = -1
        raw.withUnsafeMutableBufferPointer { rp in
            let r = rp.baseAddress!
            // The taskbar clock and date at the bottom right.
            let clockX = Int(CGFloat(w) * 0.85), clockY = Int(CGFloat(h) * 0.94)
            if clockX < w, clockY < h {
                var y = clockY
                while y < h {
                    let row = y * w
                    var x = clockX
                    while x < w {
                        if r[row + x] != 0 { r[row + x] = 0; changed -= 1 }
                        x += 1
                    }
                    y += 1
                }
            }
            guard changed > 0 else { return }
            let stack = UnsafeMutablePointer<Int>.allocate(capacity: changed)
            let cells = UnsafeMutablePointer<Int>.allocate(capacity: changed)
            defer { stack.deallocate(); cells.deallocate() }
            var start = 0
            while start < count {
                if r[start] == 1 {
                    var top = 1
                    var area = 0
                    stack[0] = start
                    r[start] = 2
                    var minX = w, maxX = -1, minY = h, maxY = -1
                    while top > 0 {
                        top -= 1
                        let index = stack[top]
                        cells[area] = index
                        area += 1
                        let y = index / w
                        let x = index - y * w
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                        var ny = y - 1
                        while ny <= y + 1 {
                            if ny >= 0, ny < h {
                                let row = ny * w
                                var nx = x - 1
                                while nx <= x + 1 {
                                    if nx >= 0, nx < w, nx != x || ny != y {
                                        let next = row + nx
                                        if r[next] == 1 {
                                            r[next] = 2
                                            stack[top] = next
                                            top += 1
                                        }
                                    }
                                    nx += 1
                                }
                            }
                            ny += 1
                        }
                    }
                    let bw = maxX - minX + 1, bh = maxY - minY + 1
                    // Small round or tall spots are the mouse pointer or a blinking caret, unless a word changed there.
                    let caret = bw <= 2 && bh >= 2 && bh <= 8 && area <= 10 && bh >= bw
                    let pointer = bw >= 2 && bh >= 2 && bw <= 5 && bh <= 7 && area <= 28
                    var ignore = false
                    if caret || pointer {
                        let box = CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h),
                                         width: CGFloat(bw) / CGFloat(w), height: CGFloat(bh) / CGFloat(h))
                        ignore = !wordChanged(near: box, old: oldWords, new: newWords)
                    }
                    if ignore {
                        var k = 0
                        while k < area {
                            r[cells[k]] = 0
                            k += 1
                        }
                    } else {
                        kept += area
                        if area == 1 { lone = cells[0] }
                    }
                }
                start += 1
            }
            // One stray cell is noise, not a change.
            if kept == 1, lone >= 0 {
                r[lone] = 0
                kept = 0
            }
        }
        return Analysis(width: w, height: h, cells: raw, moving: false, anyChanged: kept > 0)
    }

    /// Whether anything changed clearly, outside the pointer, caret and clock.
    static func changed(_ old: Sight, _ new: Sight) -> Bool {
        analysis(old, new)?.anyChanged ?? false
    }

    /// Whether the raw pictures changed clearly at this place. nil when they cannot be compared.
    static func changed(_ analysis: Analysis?, at box: CGRect) -> Bool? {
        guard let analysis else { return nil }
        if analysis.moving { return true }
        let w = analysis.width, h = analysis.height
        let rect = box.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        let x0 = min(w - 1, max(0, Int(rect.minX * CGFloat(w))))
        let x1 = min(w - 1, max(x0, Int((rect.maxX * CGFloat(w)).rounded(.up)) - 1))
        let y0 = min(h - 1, max(0, Int(rect.minY * CGFloat(h))))
        let y1 = min(h - 1, max(y0, Int((rect.maxY * CGFloat(h)).rounded(.up)) - 1))
        let total = (x1 - x0 + 1) * (y1 - y0 + 1)
        var hit = 0
        analysis.cells.withUnsafeBufferPointer { cells in
            let p = cells.baseAddress!
            var y = y0
            while y <= y1 {
                let row = y * w
                var x = x0
                while x <= x1 {
                    if p[row + x] != 0 { hit += 1 }
                    x += 1
                }
                y += 1
            }
        }
        return hit >= max(2, total / 40)
    }

    /// Two OCR readings of one word: equal apart from look-alike letters and one or two slips.
    static func readsNearlySame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if AgentEyes.sameReading(a, b) || AgentEyes.sameText(a, b) { return true }
        guard a.count >= 5, b.count >= 5, abs(a.count - b.count) <= 1 else { return false }
        let da = a.filter(\.isNumber), db = b.filter(\.isNumber)
        guard da == db else { return false }
        let x = Array(a), y = Array(b)
        if x.count == y.count { return zip(x, y).count(where: { $0 != $1 }) <= 1 }
        let short = x.count < y.count ? x : y, long = x.count < y.count ? y : x
        var i = 0, j = 0, missed = false
        while i < short.count, j < long.count {
            if short[i] == long[j] { i += 1; j += 1 }
            else if missed { return false }
            else { missed = true; j += 1 }
        }
        return true
    }

    private struct WordBox {
        let text: String
        let box: CGRect
    }

    private static func wordBoxes(_ sight: Sight) -> [WordBox] {
        let w = sight.size.width, h = sight.size.height
        guard w > 0, h > 0 else { return [] }
        return sight.words.compactMap { word in
            let b = word.box.standardized
            let norm = CGRect(x: b.minX / w, y: b.minY / h, width: b.width / w, height: b.height / h)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !norm.isNull, norm.width > 0, norm.height > 0 else { return nil }
            return WordBox(text: word.text, box: norm)
        }
    }

    private static func wordsSame(_ a: WordBox, _ b: WordBox) -> Bool {
        AgentEyes.nearlySamePlace(a.box, b.box) && readsNearlySame(a.text, b.text)
    }

    /// Whether a word inside this small spot was added, changed or is gone.
    private static func wordChanged(near box: CGRect, old: [WordBox], new: [WordBox]) -> Bool {
        let grown = box.insetBy(dx: -0.004, dy: -0.004)
        for word in old where word.box.intersects(grown) {
            if !new.contains(where: { wordsSame(word, $0) }) { return true }
        }
        for word in new where word.box.intersects(grown) {
            if !old.contains(where: { wordsSame($0, word) }) { return true }
        }
        return false
    }

    private static func grey(_ data: Data, size: CGSize) -> (w: Int, h: Int, pixels: [UInt8])? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: gridWidth,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let w = gridWidth
        let aspect = size.width > 0 && size.height > 0
            ? size.height / size.width : CGFloat(thumb.height) / CGFloat(max(1, thumb.width))
        let h = max(1, Int((CGFloat(w) * aspect).rounded()))
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(thumb, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (w, h, pixels)
    }
}
