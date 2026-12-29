import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A piece of text on the PC's screen and exactly where it is, in pixels of the shrunken picture.
public struct Word: Sendable, Equatable {
    public let id: Int
    public let text: String
    public let box: CGRect
    public init(id: Int, text: String, box: CGRect) { self.id = id; self.text = text; self.box = box }
}

public struct Sight: Sendable {
    public let jpeg: Data
    public let size: CGSize
    public let words: [Word]
    /// A tiny grey copy, to notice whether anything changed.
    public let thumb: [UInt8]
    /// What the helper on the PC knows about the front window.
    var controls: ControlList?
}

public enum Eyes {
    /// One picture at a time, each to its end: Apple's text recognition can crash when several run at once.
    actor Reader {
        private var last: Task<[RecognizedTextObservation], any Error>?
        func read(_ image: CGImage) async throws -> [RecognizedTextObservation] {
            let before = last
            let mine = Task {
                _ = await before?.result
                var request = RecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                return try await request.perform(on: image)
            }
            last = mine
            return try await mine.value
        }
    }
    static let reader = Reader()

    static let width = 1280

    /// Reads the text on this Mac. The picture and the words go to the model; nothing is saved.
    /// Without `picture` it leaves out the part that only the model needs.
    public static func see(_ image: CGImage, picture: Bool = true) async throws -> Sight {
        let scale = CGFloat(width) / CGFloat(image.width), shrink = CGAffineTransform(scaleX: scale, y: scale)
        let lines = try await Reading.memory.lines(of: image)
        let height = Int((Double(width) * Double(image.height) / Double(image.width)).rounded())
        let size = CGSize(width: width, height: height)
        let words = order(lines, scale: scale).enumerated().map { Word(id: $0.offset + 1, text: $0.element.text, box: $0.element.box.applying(shrink)) }
        guard picture else { return Sight(jpeg: Data(), size: size, words: words, thumb: thumb(image)) }
        guard let small = draw(image, size), let jpeg = encode(small) else { throw PilotError.pc("The picture of the PC was empty.") }
        return Sight(jpeg: jpeg, size: size, words: words, thumb: thumb(image))
    }

    /// Reading order: rows from top to bottom, and left to right on one row. Pieces of one recognized line share its row.
    static func order(_ lines: [Reading.Line], scale: CGFloat = 1) -> [Reading.Line] {
        lines.sorted { a, b in
            let rowA = (a.row * scale / 12).rounded(), rowB = (b.row * scale / 12).rounded()
            return rowA == rowB ? a.box.minX < b.box.minX : rowA < rowB
        }
    }

    /// Whether the text recognition knows this writing. It reads Latin letters only, so Hindi or Russian words are never found.
    static func reads(_ words: String) -> Bool {
        words.allSatisfy { c in
            guard c.isLetter || c.isNumber, let first = c.unicodeScalars.first?.value else { return true }
            return first < 0x250 || (0x1E00...0x1EFF).contains(first) || (0x2000...0x2BFF).contains(first) || (0xFB00...0xFB06).contains(first)
        }
    }

    /// Where these words begin and end on the picture, 0 to 1, also over several lines. nil if they are not there exactly once,
    /// as whole words. One misread letter in twenty is forgiven, but another digit is another number.
    static func span(_ wanted: String, in image: CGImage) async throws -> (from: CGPoint, to: CGPoint)? {
        struct Line { let text: RecognizedText, string: String, letters: [(Character, String.Index)], box: CGRect }
        func letters(_ text: String) -> [(Character, String.Index)] {
            text.indices.compactMap { text[$0].isLetter || text[$0].isNumber ? (Character(text[$0].lowercased().prefix(1).description), $0) : nil }
        }
        let size = CGSize(width: image.width, height: image.height), want = letters(wanted).map(\.0)
        let lines = try await reader.read(image).compactMap { seen -> Line? in
            guard let best = seen.topCandidates(1).first else { return nil }
            return Line(text: best, string: best.string, letters: letters(best.string), box: seen.boundingBox.toImageCoordinates(size, origin: .upperLeft))
        }
        guard !want.isEmpty else { return nil }
        func sign(_ c: Character) -> Bool { !c.isLetter && !c.isNumber && !c.isWhitespace }
        /// The signs right before and behind the words, if they were asked for too.
        let asked = wanted.trimmingCharacters(in: .whitespacesAndNewlines), ahead = asked.prefix(while: sign).count, behind = asked.reversed().prefix(while: sign).count
        var exact: [(from: CGPoint, to: CGPoint)] = [], close = exact
        for first in lines {
            // The line and the ones right below it, as a paragraph runs on.
            var chain = [first]
            while chain.reduce(0, { $0 + $1.letters.count }) < first.letters.count + want.count, let last = chain.last,
                  let next = lines.filter({ $0.box.midY > last.box.midY + last.box.height * 0.5 && $0.box.midY < last.box.midY + last.box.height * 3 && $0.box.minX < last.box.maxX && $0.box.maxX > last.box.minX }).min(by: { $0.box.midY < $1.box.midY }) { chain.append(next) }
            let all = chain.enumerated().flatMap { n, line in line.letters.map { (n, $0.0, $0.1) } }
            guard all.count >= want.count else { continue }
            for start in 0..<first.letters.count where start + want.count <= all.count {
                let misread = zip(all[start..<start + want.count], want).filter { $0.1 != $1 }
                guard misread.count <= want.count / 20, !misread.contains(where: { $0.1.isNumber && $1.isNumber }) else { continue }
                let a = all[start], z = all[start + want.count - 1], end = chain[z.0]
                var begin = a.2, stop = end.string.index(after: z.2)
                // "late" is not meant in "chocolate" or "later".
                if begin > first.string.startIndex, !sign(first.string[first.string.index(before: begin)]), !first.string[first.string.index(before: begin)].isWhitespace { continue }
                if stop < end.string.endIndex, !sign(end.string[stop]), !end.string[stop].isWhitespace { continue }
                for _ in 0..<ahead where begin > first.string.startIndex && sign(first.string[first.string.index(before: begin)]) { begin = first.string.index(before: begin) }
                for _ in 0..<behind where stop < end.string.endIndex && sign(end.string[stop]) { stop = end.string.index(after: stop) }
                guard let head = caret(begin, behind: false, in: first.text, on: image), let tail = caret(stop, behind: true, in: end.text, on: image) else { continue }
                let part = (from: CGPoint(x: head.x / size.width, y: head.y / size.height), to: CGPoint(x: tail.x / size.width, y: tail.y / size.height))
                if misread.isEmpty { exact.append(part) } else { close.append(part) }
            }
        }
        let found = exact.isEmpty ? close : exact
        return found.count == 1 ? found[0] : nil
    }

    /// Where the text cursor stands before a letter, or behind the one in front of it, in pixels. The text recognition only knows
    /// the box of a whole word with its signs, a few dots too far left. So the gaps on the picture tell where the word begins
    /// and ends, and the usual widths of letters tell the place inside it.
    private static func caret(_ at: String.Index, behind: Bool, in line: RecognizedText, on image: CGImage) -> CGPoint? {
        let all = line.string, size = CGSize(width: image.width, height: image.height), letter = behind ? all.index(before: at) : at
        func box(_ i: String.Index) -> CGRect? { line.boundingBox(for: i..<all.index(after: i))?.boundingBox.toImageCoordinates(size, origin: .upperLeft) }
        guard let word = box(letter), word.width > 0, word.height > 0 else { return nil }
        let from = all[..<letter].lastIndex(where: \.isWhitespace).map { all.index(after: $0) } ?? all.startIndex, to = all[letter...].firstIndex(where: \.isWhitespace) ?? all.endIndex
        let before = all[..<from].lastIndex { !$0.isWhitespace }.flatMap(box), after = all[to...].firstIndex { !$0.isWhitespace }.flatMap(box)
        let part = CGRect(x: word.minX - word.height, y: word.minY, width: word.width + 2 * word.height, height: word.height).integral.intersection(CGRect(origin: .zero, size: size))
        let ink = ink(image, part), reach = word.height * 0.4
        /// The widest gap near that place.
        func gap(_ near: CGFloat) -> Range<CGFloat>? {
            var best = 0..<0, start: Int?
            for x in 0...ink.count {
                if x < ink.count, !ink[x] { start = start ?? x; continue }
                if let start, CGFloat(start) + part.minX < near + reach, CGFloat(x) + part.minX > near - reach, x - start > best.count { best = start..<x }
                start = nil
            }
            return best.isEmpty ? nil : CGFloat(best.lowerBound) + part.minX..<CGFloat(best.upperBound) + part.minX
        }
        var left = gap(before.map { ($0.maxX + word.minX) / 2 } ?? word.minX)?.upperBound ?? word.minX + 1
        var right = gap(after.map { ($0.minX + word.maxX) / 2 } ?? word.maxX)?.lowerBound ?? word.maxX - 1
        if left >= right { (left, right) = (word.minX + 1, word.maxX - 1) }
        func width(_ text: Substring) -> CGFloat {
            let font = CTFontCreateWithName("Helvetica" as CFString, 100, nil)
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: String(text), attributes: [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font])), nil, nil, nil)
        }
        let x = at == from ? left : at == to ? right : left + (right - left) * width(all[from..<at]) / max(1, width(all[from..<to]))
        return CGPoint(x: x, y: word.midY)
    }

    /// Which columns of a part have something on them. A line from end to end, as under a link, does not count.
    static func ink(_ image: CGImage, _ part: CGRect) -> [Bool] {
        let w = Int(part.width), h = Int(part.height)
        guard w > 0, h > 0, let cut = image.cropping(to: part) else { return [] }
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var shades = [Int](repeating: 0, count: 32)
        for byte in bytes { shades[Int(byte / 8)] += 1 }
        let paper = (shades.indices.max { shades[$0] < shades[$1] } ?? 31) * 8 + 4, most = bytes.map { abs(Int($0) - paper) }.max() ?? 0
        func drawn(_ x: Int, _ y: Int) -> Bool { abs(Int(bytes[y * w + x]) - paper) * 3 > most }
        let rows = (0..<h).filter { y in (0..<w).count { drawn($0, y) } * 10 < w * 9 }
        return (0..<w).map { x in rows.contains { drawn(x, $0) } }
    }

    public static func thumb(_ image: CGImage) -> [UInt8] {
        let w = 64, h = 36
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// Share of the picture that changed, 0 to 1. A blinking text cursor stays below 0.002.
    public static func change(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return Double(zip(a, b).count { abs(Int($0) - Int($1)) > 6 }) / Double(a.count)
    }

    /// The places of the tiny copy that differ, each with its neighbours.
    static func places(_ a: [UInt8], _ b: [UInt8], across w: Int = 64) -> Set<Int> {
        guard a.count == b.count else { return [] }
        var found: Set<Int> = []
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 6 {
            for y in -1...1 {
                for x in -1...1 where (0..<w).contains(i % w + x) && a.indices.contains(i + y * w + x) { found.insert(i + y * w + x) }
            }
        }
        return found
    }

    /// Share of the picture that changed outside of the places that move by themselves.
    static func change(_ a: [UInt8], _ b: [UInt8], outside moving: Set<Int>) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return Double(a.indices.count { abs(Int(a[$0]) - Int(b[$0])) > 6 && !moving.contains($0) }) / Double(a.count)
    }

    /// The same for the surroundings of one spot, a tenth of the picture each way.
    static func change(_ a: [UInt8], _ b: [UInt8], around p: CGPoint) -> Double {
        guard a.count == b.count, a.count == 64 * 36 else { return 0 }
        let xs = max(0, Int(p.x * 64) - 3)...min(63, Int(p.x * 64) + 3), ys = max(0, Int(p.y * 36) - 2)...min(35, Int(p.y * 36) + 2)
        let changed = ys.reduce(0) { sum, y in sum + xs.count { abs(Int(a[y * 64 + $0]) - Int(b[y * 64 + $0])) > 6 } }
        return Double(changed) / Double(xs.count * ys.count)
    }

    /// Whether the surroundings of a clicked spot changed: a switch is too small for the tiny copy.
    /// The mouse pointer that now stands there is about 2 % of it and doesn't count.
    static func changed(_ a: CGImage, _ b: CGImage, at p: CGPoint, share: Double = 0.05) -> Bool {
        guard let a = spot(a, p), let b = spot(b, p) else { return false }
        return Double(zip(a, b).count { abs(Int($0) - Int($1)) > 40 }) / Double(a.count) > share
    }

    private static func spot(_ image: CGImage, _ p: CGPoint) -> [UInt8]? {
        let w = 120, h = 40, across = Double(image.width) / 1280
        let part = CGRect(x: p.x * Double(image.width) - 60 * across, y: p.y * Double(image.height) - 20 * across, width: 120 * across, height: 40 * across)
        guard let cut = image.cropping(to: part.integral) else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.interpolationQuality = .medium
            context?.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// One part of the picture, enlarged to the size the model knows. `part` runs from 0 to 1.
    static func part(_ image: CGImage, _ part: CGRect) -> Data? {
        let w = Double(image.width), h = Double(image.height)
        guard let cut = image.cropping(to: CGRect(x: part.minX * w, y: part.minY * h, width: part.width * w, height: part.height * h)) else { return nil }
        let height = (Double(width) * Double(cut.height) / Double(cut.width)).rounded()
        return draw(cut, CGSize(width: Double(width), height: height)).flatMap(encode)
    }

    private static func draw(_ image: CGImage, _ size: CGSize) -> CGImage? {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.interpolationQuality = .high
        context?.draw(image, in: CGRect(origin: .zero, size: size))
        return context?.makeImage()
    }

    private static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
