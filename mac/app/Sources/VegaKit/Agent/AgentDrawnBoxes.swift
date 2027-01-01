import CoreGraphics
import Foundation

/// Finds empty boxes that a page draws itself: an even inside with a border all around, right of or below a label.
/// It goes from the label to the first edge, steps inside and walks to the other three, so it looks at few pixels.
enum AgentDrawnBoxes {
    struct Found: Sendable {
        /// Index of the label in the list that was given.
        let label: Int
        /// The box in pixels of the picture, top left first.
        let box: CGRect
    }

    /// Empty boxes beside or below labels, and boxes drawn around short texts (chips, tabs, page dropdowns).
    struct Located: Sendable {
        let boxes: [Found]
        let around: [Found]
    }

    /// `labels` are in pixels of the picture, with the same top left origin.
    /// Boxes beside a label come first, the nearest ahead: a word above a box is only its label when none stands beside it.
    static func find(in image: CGImage, labels: [CGRect], most: Int = 40) -> [Found] {
        locate(in: image, labels: labels, texts: [], most: most).boxes
    }

    /// Finds both in one pass over the picture's pixels.
    static func locate(in image: CGImage, labels: [CGRect], texts: [CGRect], most: Int = 40, mostTexts: Int = 24) -> Located {
        let w = image.width, h = image.height
        guard w >= 64, h >= 64, !labels.isEmpty || !texts.isEmpty, let grey = grey(image) else {
            return Located(boxes: [], around: [])
        }
        return grey.withUnsafeBufferPointer { buffer in
            guard let p = buffer.baseAddress else { return Located(boxes: [], around: []) }
            let scan = Scan(p: p, w: w, h: h)
            var beside: [(found: Found, gap: CGFloat)] = [], below: [(found: Found, gap: CGFloat)] = []
            for (i, label) in labels.prefix(most).enumerated() where label.width > 0 && label.height > 0 {
                if let box = scan.beside(label) { beside.append((Found(label: i, box: box), box.minX - label.maxX)) }
                if let box = scan.below(label) { below.append((Found(label: i, box: box), box.minY - label.maxY)) }
            }
            var out: [Found] = []
            for (found, _) in beside.sorted(by: { $0.gap < $1.gap }) + below.sorted(by: { $0.gap < $1.gap }) {
                let core = found.box.insetBy(dx: 2, dy: 2)
                if !out.contains(where: { $0.box.intersects(core) }) { out.append(found) }
            }
            var around: [Found] = []
            for (i, text) in texts.prefix(mostTexts).enumerated() where text.width > 0 && text.height > 0 {
                guard let box = scan.around(text) else { continue }
                let core = box.insetBy(dx: 2, dy: 2)
                if !out.contains(where: { $0.box.intersects(core) }) && !around.contains(where: { $0.box.intersects(core) }) {
                    around.append(Found(label: i, box: box))
                }
            }
            return Located(boxes: out, around: around)
        }
    }

    /// Whether each empty area shows a drawn frame or a line: a long edge on any side.
    /// Used beside a row label when no full box was found, so nothing is invented on blank paper.
    static func framed(in image: CGImage, areas: [CGRect]) -> [Bool] {
        let w = image.width, h = image.height
        guard w >= 16, h >= 16, !areas.isEmpty, let grey = grey(image) else {
            return [Bool](repeating: false, count: areas.count)
        }
        return grey.withUnsafeBufferPointer { buffer in
            guard let p = buffer.baseAddress else { return [Bool](repeating: false, count: areas.count) }
            let edge = 12
            func at(_ x: Int, _ y: Int) -> Int { Int(p[y * w + x]) }
            return areas.map { area in
                let x0 = max(0, Int(area.minX.rounded())), x1 = min(w - 1, Int(area.maxX.rounded()))
                let y0 = max(0, Int(area.minY.rounded())), y1 = min(h - 1, Int(area.maxY.rounded()))
                guard x1 - x0 >= 8, y1 - y0 >= 6 else { return false }
                func horizontal(_ y: Int, inside dy: Int) -> Bool {
                    guard y >= 0, y < h else { return false }
                    let samples = 16
                    var hits = 0
                    for i in 0..<samples {
                        let x = x0 + (x1 - x0) * (i + 1) / (samples + 1)
                        let inner = min(y1, max(y0, y + dy))
                        if abs(at(x, y) - at(x, inner)) > edge { hits += 1 }
                    }
                    return hits * 10 >= samples * 6
                }
                func vertical(_ x: Int, inside dx: Int) -> Bool {
                    guard x >= 0, x < w else { return false }
                    let samples = 12
                    var hits = 0
                    for i in 0..<samples {
                        let y = y0 + (y1 - y0) * (i + 1) / (samples + 1)
                        let inner = min(x1, max(x0, x + dx))
                        if abs(at(x, y) - at(inner, y)) > edge { hits += 1 }
                    }
                    return hits * 10 >= samples * 6
                }
                func band(_ line: Int, step: Int, test: (Int, Int) -> Bool) -> Bool {
                    for d in -2...2 where test(line + d, step * 3) { return true }
                    return false
                }
                if band(y0, step: 1, test: horizontal) || band(y1, step: -1, test: horizontal) { return true }
                if band(x0, step: 1, test: { x, dx in vertical(x, inside: dx) }) { return true }
                if band(x1, step: -1, test: { x, dx in vertical(x, inside: dx) }) { return true }
                return false
            }
        }
    }

    /// One 8-bit grey copy at the picture's own size.
    private static func grey(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? bytes : nil
    }

    private struct Scan {
        let p: UnsafePointer<UInt8>
        let w: Int, h: Int
        let minH: Int, maxH: Int, minW: Int, maxW: Int
        /// Round corners and the blur beside a border are left out of the checks.
        let corner: Int
        let edge = 12

        init(p: UnsafePointer<UInt8>, w: Int, h: Int) {
            self.p = p; self.w = w; self.h = h
            let s = min(Double(w) / 1920, Double(h) / 1080)
            minH = max(8, Int(14 * s)); maxH = Int(90 * s)
            minW = max(16, Int(40 * s)); maxW = Int(0.6 * Double(w))
            corner = max(3, Int((6 * s).rounded()))
        }

        func at(_ x: Int, _ y: Int) -> Int { Int(p[y * w + x]) }
        func differs(_ x: Int, _ y: Int, from shade: Int) -> Bool { abs(at(x, y) - shade) > edge }

        func beside(_ label: CGRect) -> CGRect? {
            let y = Int(label.midY)
            let from = Int(label.maxX) + 2, to = min(w - 8, Int(label.maxX + 0.12 * CGFloat(w)))
            guard y > 2, y < h - 3, from > 0, from < to else { return nil }
            return walk(from: from, to: to, value: { at($0, y) }) { seed in
                guard let box = box(around: seed, y), CGFloat(box.minX) >= label.maxX - 2 else { return nil }
                return box
            }
        }

        func below(_ label: CGRect) -> CGRect? {
            let from = Int(label.maxY) + 2, to = min(h - 8, Int(label.maxY + 0.03 * CGFloat(h)))
            guard from > 0, from < to else { return nil }
            for part in [0.25, 0.6] {
                let x = Int(label.minX + part * label.width)
                guard x > 2, x < w - 3 else { continue }
                let hit = walk(from: from, to: to, value: { at(x, $0) }) { seed in
                    guard let box = box(around: x, seed), CGFloat(box.minY) >= label.maxY - 2 else { return nil }
                    return box
                }
                if let hit { return hit }
            }
            return nil
        }

        /// Along a line away from the label: behind each edge, where the shade is calm again, a box may begin.
        func walk(from: Int, to: Int, value: (Int) -> Int, test: (Int) -> CGRect?) -> CGRect? {
            var shade = value(from), i = from + 1, edges = 0
            while i <= to {
                guard abs(value(i) - shade) > edge else { i += 1; continue }
                edges += 1
                if edges > 6 { return nil }
                var j = i + 1
                let last = min(i + corner + 4, to + 6)
                while j < last, abs(value(j) - value(j + 1)) > 4 || abs(value(j) - value(j - 1)) > 4 { j += 1 }
                if let box = test(j) { return box }
                shade = value(j)
                i = j + 1
            }
            return nil
        }

        /// A drawn box that holds this short text, like a chip, a tab or a page-made dropdown.
        func around(_ text: CGRect) -> CGRect? {
            let y = Int(text.midY)
            guard y > 1, y < h - 2 else { return nil }
            let maxGap = max(8, Int(0.15 * Double(w)))
            let from = max(0, Int(text.minX) - maxGap), to = max(0, Int(text.minX) - 2)
            guard from < to else { return nil }
            let center = CGPoint(x: text.midX, y: text.midY)
            return walk(from: from, to: to, value: { at($0, y) }) { seed in
                guard let box = box(around: seed, y, allowWords: true), box.contains(center) else { return nil }
                guard CGFloat(box.minX) <= text.minX + 2, CGFloat(box.maxX) >= text.maxX - 2 else { return nil }
                guard CGFloat(box.minY) <= text.minY + 2, CGFloat(box.maxY) >= text.maxY - 2 else { return nil }
                return box
            }
        }

        /// The box whose even inside holds this point, or nil when its border or size is not that of an empty field.
        func box(around x: Int, _ y: Int, allowWords: Bool = false) -> CGRect? {
            guard x > 1, x < w - 2, y > 1, y < h - 2 else { return nil }
            let shade = at(x, y)
            // Up and down a little inside, away from a round corner.
            let sx = min(x + corner, w - 2)
            guard !differs(sx, y, from: shade) else { return nil }
            var top = y
            while top > 0, y - top <= maxH, !differs(sx, top, from: shade) { top -= 1 }
            var bottom = y
            while bottom < h - 1, bottom - y <= maxH, !differs(sx, bottom, from: shade) { bottom += 1 }
            let height = bottom - top - 1
            guard height >= minH, height <= maxH, differs(sx, top, from: shade), differs(sx, bottom, from: shade) else { return nil }
            let rows = (top + 1 + corner)...(max(top + 1 + corner, bottom - 1 - corner))

            /// How many of the middle rows are not the inside shade in this column.
            func marked(_ x: Int) -> Int { rows.reduce(0) { $0 + (differs(x, $1, from: shade) ? 1 : 0) } }
            func isBorder(_ x: Int) -> Bool { marked(x) * 10 >= rows.count * 9 && nearEnds(x) }
            func capped(_ x: Int) -> Bool { (top - 1...top + 1).contains { $0 >= 0 && differs(x, $0, from: shade) } }
            // A text caret is nearly as high as the rows. A side border reaches the lines above and below, or, at a
            // round corner, ends the line above.
            func nearEnds(_ x: Int) -> Bool {
                if differs(x, top + 3, from: shade), differs(x, bottom - 3, from: shade) { return true }
                return !capped(min(max(x + (x > sx ? 1 : -1) * (corner + 2), 0), w - 1))
            }

            var left = sx
            while left > 0, sx - left <= maxW, !isBorder(left) { left -= 1 }
            guard isBorder(left) else { return nil }
            var right = left + 1, noise = 0, arrow: [Int] = []
            while right < w - 1, right <= left + 2, isBorder(right) { right += 1 }
            while right < w - 1, right - left <= maxW, !isBorder(right) {
                let n = marked(right)
                noise += n
                arrow.append(n)
                right += 1
            }
            let width = right - left - 1
            guard width >= minW, width <= maxW, width * 2 >= height * 3, isBorder(right) else { return nil }
            // A small arrow at the right end is allowed, words are not. A caret is one or two thin columns.
            if !allowWords {
                let end = max(height, width / 8)
                let atEnd = arrow.suffix(end).reduce(0, +)
                let caret = arrow.dropLast(end).filter { $0 * 2 >= rows.count }.prefix(3).reduce(0, +)
                guard (noise - atEnd - caret) * 25 <= width * rows.count, atEnd * 4 <= end * rows.count else { return nil }
            }
            var above = 0, under = 0, all = 0
            for x in (left + corner)...(right - corner) {
                all += 1
                if capped(x) { above += 1 }
                if (bottom - 1...bottom + 1).contains(where: { $0 < h && differs(x, $0, from: shade) }) { under += 1 }
            }
            guard above * 100 >= all * 90, under * 100 >= all * 90 else { return nil }
            guard !isCell(left: left, right: right, top: top, bottom: bottom) else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }

        /// A cell of a table: its lines go on past the corners.
        func isCell(left: Int, right: Int, top: Int, bottom: Int) -> Bool {
            func line(_ x: Int, _ y: Int, across: Bool) -> Bool {
                let d = 4
                guard x >= d, y >= d, x < w - d, y < h - d else { return false }
                let around = across ? [at(x, y - d), at(x, y + d)] : [at(x - d, y), at(x + d, y)]
                return (-1...1).contains { o in
                    let v = across ? at(x, y + o) : at(x + o, y)
                    return abs(v - around[0]) > edge && abs(v - around[1]) > edge
                }
            }
            // Right behind the corner and further on: the border of the next field starts after a gap.
            let steps = [4, corner + 6]
            let sides = [-1, 1].filter { way in
                steps.allSatisfy { d in
                    let x = way < 0 ? left - d : right + d
                    return line(x, top, across: true) && line(x, bottom, across: true)
                }
            }
            let ends = [-1, 1].filter { way in
                steps.allSatisfy { d in
                    let y = way < 0 ? top - d : bottom + d
                    return line(left, y, across: false) && line(right, y, across: false)
                }
            }
            return !sides.isEmpty || !ends.isEmpty
        }
    }
}
