import CoreGraphics
import Foundation
import Vision

/// What was read last. A new picture is only read where it differs from that: all of it takes this Mac 0.3 to 0.6 s,
/// a small part a third of that, and a picture that is the same nothing.
struct Reading {
    struct Line: Sendable, Equatable {
        let text: String
        /// In pixels of the picture, from the top left.
        let box: CGRect
        /// The middle height of the whole recognized line, so its pieces stay together in reading order.
        let row: CGFloat

        init(text: String, box: CGRect, row: CGFloat? = nil) {
            self.text = text
            self.box = box
            self.row = row ?? box.midY
        }

        static func == (a: Line, b: Line) -> Bool { a.text == b.text && a.box == b.box }
    }

    /// One word of a recognized line, with its box in pixels of the picture from the top left. nil when Vision gave none.
    struct WordBox: Equatable, Sendable {
        let text: String
        let box: CGRect?
    }

    /// A gap between neighbouring words is a break when it is wider than this share of the line's height.
    /// Measured between the letters on pictures of the real PC: a space in a sentence is at most 0.5 of the height,
    /// in a fixed-width font too; between the words of a menu it is 0.75 to 0.9.
    static let breakGap: CGFloat = 0.65

    /// Splits the words of one recognized line into pieces at gaps wider than `breakGap` times `height`.
    /// Returns groups of indices into `words`, in reading order. One group means the line stays whole:
    /// either no gap is wide enough, or a box is missing or odd, so the caller keeps the original line.
    static func cut(_ words: [WordBox], height: CGFloat) -> [[Int]] {
        guard !words.isEmpty else { return [] }
        let whole = [Array(words.indices)]
        guard words.count > 1, height.isFinite, height > 0 else { return whole }
        var boxes: [CGRect] = []
        for word in words {
            guard let box = word.box, box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite,
                  box.width > 0, box.height > 0 else { return whole }
            if let before = boxes.last {
                // Words run left to right; a box that goes backwards is not to be trusted.
                guard box.minX >= before.minX, box.maxX > before.maxX else { return whole }
            }
            boxes.append(box)
        }
        var groups: [[Int]] = [[0]]
        for n in 1..<words.count {
            let gap = boxes[n].minX - boxes[n - 1].maxX
            if gap > Self.breakGap * height { groups.append([n]) } else { groups[groups.count - 1].append(n) }
        }
        return groups
    }

    /// Text recognition lets the boxes of neighbouring words meet halfway, so the space between them cannot be seen
    /// from them. The letters themselves tell: between two words the widest strip without ink near the place where
    /// their boxes meet is the space, and the boxes end there. `ink` says for each column from `start` on whether
    /// anything is drawn in it.
    static func tightened(_ words: [WordBox], ink: [Bool], from start: CGFloat, height: CGFloat) -> [WordBox] {
        guard words.count > 1, !ink.isEmpty, height > 0 else { return words }
        var words = words
        for n in 1..<words.count {
            guard let a = words[n - 1].box, let b = words[n].box, b.minX >= a.minX else { continue }
            let meet = (a.maxX + b.minX) / 2 - start, reach = height / 2
            let from = max(0, Int((meet - reach).rounded(.down))), to = min(ink.count - 1, Int((meet + reach).rounded(.up)))
            guard from <= to else { continue }
            var best = 0..<0, x = from
            while x <= to {
                guard !ink[x] else { x += 1; continue }
                var low = x, high = x + 1
                while low > 0, !ink[low - 1] { low -= 1 }
                while high < ink.count, !ink[high] { high += 1 }
                if high - low > best.count { best = low..<high }
                x = high
            }
            let left = start + CGFloat(best.lowerBound), right = start + CGFloat(best.upperBound)
            guard !best.isEmpty, left > a.minX, right < b.maxX else { continue }
            words[n - 1] = WordBox(text: words[n - 1].text, box: CGRect(x: a.minX, y: a.minY, width: left - a.minX, height: a.height))
            words[n] = WordBox(text: words[n].text, box: CGRect(x: right, y: b.minY, width: b.maxX - right, height: b.height))
        }
        return words
    }

    private(set) var lines: [Line] = []
    /// Every place as it was when it was read, so that slow changes add up until they count.
    private var grey: [UInt8] = []
    private var width = 0, height = 0
    private static let tile = 32

    static func grey(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// The parts of this picture that have to be read. nil = all of it.
    func parts(of new: [UInt8], width w: Int, height h: Int) -> [CGRect]? {
        guard w == width, h == height, new.count == grey.count, !new.isEmpty else { return nil }
        let across = (w + Self.tile - 1) / Self.tile
        var found: [CGRect] = []
        grey.withUnsafeBufferPointer { old in
            new.withUnsafeBufferPointer { new in
                for top in stride(from: 0, to: h, by: Self.tile) {
                    var count = [Int](repeating: 0, count: across)
                    for y in top..<min(h, top + Self.tile) where memcmp(old.baseAddress! + y * w, new.baseAddress! + y * w, w) != 0 {
                        for x in 0..<w where abs(Int(old[y * w + x]) - Int(new[y * w + x])) > 16 { count[x / Self.tile] += 1 }
                    }
                    for (n, many) in count.enumerated() where many > 1 {
                        found.append(CGRect(x: n * Self.tile, y: top, width: Self.tile, height: Self.tile))
                    }
                }
            }
        }
        // Whole lines, with some room: a text that is cut in two is read wrongly.
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        var parts = Self.joined(found.map { $0.insetBy(dx: -40, dy: -16) })
        while true {
            let whole = Self.joined(parts.map { part in lines.filter { $0.box.intersects(part) }.reduce(part) { $0.union($1.box.insetBy(dx: -8, dy: -6)) } })
            if whole == parts { break }
            parts = whole
        }
        parts = parts.map { $0.intersection(all).integral }
        // Every reading has a fixed price of its own.
        let price = parts.reduce(0) { $0 + 0.28 + 0.72 * $1.width * $1.height / all.width / all.height }
        return price < 0.9 ? parts : nil
    }

    /// One box for all that touch.
    private static func joined(_ boxes: [CGRect]) -> [CGRect] {
        var done: [CGRect] = []
        for var box in boxes {
            while let n = done.firstIndex(where: { $0.intersects(box) }) { box = box.union(done.remove(at: n)) }
            done.append(box)
        }
        return done
    }

    /// Takes over what was read in these parts, or in all of the picture.
    mutating func take(_ read: [Line], in parts: [CGRect]?, of new: [UInt8], width w: Int, height h: Int) {
        guard let parts else { (lines, grey, width, height) = (read, new, w, h); return }
        lines = lines.filter { line in !parts.contains { $0.intersects(line.box) } } + read
        for part in parts {
            for y in Int(part.minY)..<Int(part.maxY) {
                let row = y * w + Int(part.minX)..<y * w + Int(part.maxX)
                grey.replaceSubrange(row, with: new[row])
            }
        }
    }

    /// The lines of one recognized text: several pieces when the line has wide gaps, otherwise the line as it is.
    private static func pieces(_ best: RecognizedText, box: CGRect, in image: CGImage, offset: CGPoint) -> [Line] {
        let size = CGSize(width: image.width, height: image.height)
        let string = best.string
        var words: [(range: Range<String.Index>, text: String)] = []
        var i = string.startIndex
        while i < string.endIndex {
            while i < string.endIndex, string[i].isWhitespace { i = string.index(after: i) }
            guard i < string.endIndex else { break }
            let start = i
            while i < string.endIndex, !string[i].isWhitespace { i = string.index(after: i) }
            words.append((start..<i, String(string[start..<i])))
        }
        // One word needs no closer look: it is the line itself.
        guard words.count > 1 else { return [Line(text: string, box: box)] }
        let line = box.offsetBy(dx: -offset.x, dy: -offset.y).insetBy(dx: -2, dy: 0).integral.intersection(CGRect(origin: .zero, size: size))
        let rough = words.map { WordBox(text: $0.text, box: best.boundingBox(for: $0.range)?.boundingBox.toImageCoordinates(size, origin: .upperLeft)) }
        let seen = tightened(rough, ink: Eyes.ink(image, line), from: line.minX, height: box.height)
            .map { WordBox(text: $0.text, box: $0.box?.offsetBy(dx: offset.x, dy: offset.y)) }
        let groups = cut(seen, height: box.height)
        guard groups.count > 1 else { return [Line(text: string, box: box)] }
        return groups.map { group in
            let text = String(string[words[group[0]].range.lowerBound..<words[group[group.count - 1]].range.upperBound])
            let piece = group.compactMap { seen[$0].box }.reduce(CGRect.null) { $0.union($1) }
            return Line(text: text, box: piece, row: box.midY)
        }
    }

    /// The one memory for all pictures. It goes by what they show, so it does not matter whose they are.
    static let memory = Memory()

    actor Memory {
        private var reading = Reading(), last: Task<[Line], any Error>?, waiting = 0

        /// One picture after the other: each is compared with the one before.
        private func start(_ image: CGImage) -> Task<[Line], any Error> {
            let before = last
            waiting += 1
            let mine = Task {
                _ = await before?.result
                defer { waiting -= 1 }
                return try await work(image)
            }
            last = mine
            return mine
        }

        func lines(of image: CGImage) async throws -> [Line] { try await start(image).value }

        /// Starts reading a picture that will probably be needed. Never lets one wait for another.
        func ahead(_ image: CGImage) { if waiting == 0 { _ = start(image) } }

        private func work(_ image: CGImage) async throws -> [Line] {
            let w = image.width, h = image.height, new = Reading.grey(image)
            let parts = reading.parts(of: new, width: w, height: h)
            var read: [Line] = []
            for part in parts ?? [CGRect(x: 0, y: 0, width: w, height: h)] {
                guard let cut = parts == nil ? image : image.cropping(to: part) else { throw PilotError.pc("The picture of the PC was empty.") }
                let size = CGSize(width: cut.width, height: cut.height)
                read += try await Eyes.reader.read(cut).flatMap { seen -> [Line] in
                    guard let best = seen.topCandidates(1).first, best.confidence > 0.25 else { return [] }
                    let box = seen.boundingBox.toImageCoordinates(size, origin: .upperLeft).offsetBy(dx: part.minX, dy: part.minY)
                    return Reading.pieces(best, box: box, in: cut, offset: CGPoint(x: part.minX, y: part.minY))
                }
            }
            reading.take(read, in: parts, of: new, width: w, height: h)
            return reading.lines
        }
    }
}
