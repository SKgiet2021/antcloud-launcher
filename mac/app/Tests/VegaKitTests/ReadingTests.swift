import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

/// A made-up screen of 1920 by 1080 with these texts at these places, from the top left.
private func screen(_ texts: [(String, Double, Double)], boxes: [CGRect] = [], shade: Double = 0) -> CGImage {
    let c = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: 0.97, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
    c.setFillColor(gray: 0.85, alpha: 1)
    for box in boxes { c.fill(CGRect(x: box.minX, y: 1080 - box.maxY, width: box.width, height: box.height)) }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    for (text, x, y) in texts {
        (text as NSString).draw(at: CGPoint(x: x, y: 1080 - y - 36), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor(white: shade, alpha: 1)])
    }
    return c.makeImage()!
}
private let names = ["Settings", "Display", "Sound", "Network", "Bluetooth", "Windows Update", "Privacy", "Accounts", "Time and language", "Gaming", "Accessibility", "Documents", "Downloads", "Pictures", "Music", "Videos"]
private let rows = names.enumerated().map { ($0.element, 120.0 + Double($0.offset % 3) * 600, 60.0 + Double($0.offset / 3) * 170) }

@Test func readsOnlyWhatIsNew() async throws {
    let memory = Reading.Memory(), first = screen(rows)
    let start = try await memory.lines(of: first)
    #expect(Set(start.map(\.text)) == Set(names))
    // One name becomes another, and a small box opens: the rest is taken from before, and all of it is right.
    var changed = rows
    changed[4].0 = "Airplane mode"
    let second = screen(changed + [("Save changes?", 1000, 960)], boxes: [CGRect(x: 960, y: 940, width: 340, height: 80)])
    let grey = Reading.grey(second)
    var reading = Reading()
    reading.take(start, in: nil, of: Reading.grey(first), width: 1920, height: 1080)
    let parts = try #require(reading.parts(of: grey, width: 1920, height: 1080))
    #expect(parts.count == 2 && parts.allSatisfy { $0.width * $0.height < 1920 * 1080 / 10 })
    let now = try await memory.lines(of: second), fresh = try await Reading.Memory().lines(of: second)
    #expect(Set(now.map(\.text)) == Set(fresh.map(\.text)))
    #expect(now.contains { $0.text == "Airplane mode" } && !now.contains { $0.text == "Bluetooth" } && now.contains { $0.text == "Save changes?" })
    for line in now {
        let same = try #require(fresh.first { $0.text == line.text })
        #expect(abs(same.box.midX - line.box.midX) < 6 && abs(same.box.midY - line.box.midY) < 6)
    }
}

@Test func theSamePictureIsNotReadAgain() async throws {
    let memory = Reading.Memory(), image = screen(rows)
    let first = try await memory.lines(of: image), start = ContinuousClock.now
    #expect(try await memory.lines(of: screen(rows)) == first)
    print("the same picture again: \((ContinuousClock.now - start) / .milliseconds(1)) ms")
}

@Test func slowChangesAddUp() throws {
    var reading = Reading()
    func grey(_ level: UInt8) -> [UInt8] { [UInt8](repeating: level, count: 640 * 320) }
    reading.take([], in: nil, of: grey(100), width: 640, height: 320)
    #expect(reading.parts(of: grey(110), width: 640, height: 320) == [])
    #expect(reading.parts(of: grey(120), width: 640, height: 320) == nil)
    // Another size is another screen.
    #expect(reading.parts(of: grey(100), width: 320, height: 640) == nil)
}

@Test func aLineIsReadAsAWhole() throws {
    var reading = Reading(), new = [UInt8](repeating: 0, count: 1920 * 1080)
    reading.take([.init(text: "Night light is off", box: CGRect(x: 200, y: 500, width: 400, height: 20)), .init(text: "Far away", box: CGRect(x: 200, y: 900, width: 90, height: 20))], in: nil, of: new, width: 1920, height: 1080)
    for y in 505..<515 { for x in 570..<590 { new[y * 1920 + x] = 255 } }
    let part = try #require(reading.parts(of: new, width: 1920, height: 1080)?.first)
    #expect(part.contains(CGRect(x: 200, y: 500, width: 400, height: 20)) && !part.intersects(CGRect(x: 200, y: 900, width: 90, height: 20)))
}

private func seen(_ text: String, _ x: CGFloat, _ width: CGFloat, y: CGFloat = 102, height: CGFloat = 16) -> Reading.WordBox {
    Reading.WordBox(text: text, box: CGRect(x: x, y: y, width: width, height: height))
}

@Test func aMenuRowIsCutIntoItsWords() {
    let menu = [seen("File", 100, 36), seen("Edit", 164, 30), seen("Format", 222, 64), seen("View", 314, 40), seen("Help", 382, 40)]
    #expect(Reading.cut(menu, height: 20) == [[0], [1], [2], [3], [4]])
}

@Test func twoColumnsOfAListAreCutApart() {
    let columns = [seen("report.txt", 100, 100), seen("12", 264, 20), seen("KB", 289, 20)]
    #expect(Reading.cut(columns, height: 20) == [[0], [1, 2]])
}

@Test func normalSpacesKeepWordsTogether() {
    // Proportional text: a space is about 0.3 of the line's height.
    let sentence = [seen("hello", 100, 44), seen("from", 150, 40), seen("Vega", 196, 40)]
    #expect(Reading.cut(sentence, height: 20) == [[0, 1, 2]])
    let save = [seen("Don't", 100, 42), seen("save", 148, 40)]
    #expect(Reading.cut(save, height: 20) == [[0, 1]])
    // Fixed-width text: a space is about 0.55 of the line's height.
    let code = [seen("func", 100, 72), seen("main", 183, 72), seen("void", 266, 72)]
    #expect(Reading.cut(code, height: 20) == [[0, 1, 2]])
    // Exactly 0.65 of the height is still a space; a wider gap cuts.
    #expect(Reading.cut([seen("A", 0, 20), seen("B", 33, 20)], height: 20) == [[0, 1]])
    #expect(Reading.cut([seen("A", 0, 20), seen("B", 33.5, 20)], height: 20) == [[0], [1]])
}

@Test func missingOrOddBoxesKeepTheWholeLine() {
    let good = [seen("File", 100, 36), seen("Edit", 164, 30), seen("Format", 222, 64)]
    let whole = [[0, 1, 2]]
    #expect(Reading.cut([good[0], Reading.WordBox(text: "Edit", box: nil), good[2]], height: 20) == whole)
    #expect(Reading.cut([good[0], seen("Edit", 164, 0), good[2]], height: 20) == whole)
    #expect(Reading.cut([good[0], Reading.WordBox(text: "Edit", box: CGRect(x: 164, y: 102, width: 30, height: 0)), good[2]], height: 20) == whole)
    #expect(Reading.cut([good[0], seen("Edit", 90, 30), good[2]], height: 20) == whole)
    #expect(Reading.cut([seen("File", 100, 60), seen("Edit", 110, 20), good[2]], height: 20) == whole)
    #expect(Reading.cut(good, height: 0) == whole)
    #expect(Reading.cut([good[0]], height: 20) == [[0]])
    #expect(Reading.cut([], height: 20) == [])
}

@Test func piecesOnOneRowStayInOrderAndAreNotDropped() throws {
    let boxes: [(String, CGRect)] = [
        ("File", CGRect(x: 100, y: 106, width: 36, height: 17)),
        ("Edit", CGRect(x: 164, y: 100, width: 30, height: 18)),
        ("Format", CGRect(x: 222, y: 101, width: 64, height: 17)),
        ("View", CGRect(x: 314, y: 103, width: 40, height: 19)),
        ("Help", CGRect(x: 382, y: 104, width: 40, height: 20)),
    ]
    let row: CGFloat = 111
    var reading = Reading()
    let grey = [UInt8](repeating: 0, count: 640 * 320)
    reading.take(boxes.map { Reading.Line(text: $0.0, box: $0.1, row: row) }, in: nil, of: grey, width: 640, height: 320)
    #expect(reading.lines.map(\.text) == ["File", "Edit", "Format", "View", "Help"])
    // A fresh look at one piece replaces only that piece; it is not merged, duplicated or lost.
    let fresh = [Reading.Line(text: "Format", box: boxes[2].1, row: row)]
    reading.take(fresh, in: [CGRect(x: 210, y: 95, width: 80, height: 30)], of: grey, width: 640, height: 320)
    #expect(reading.lines.count == 5 && reading.lines.filter { $0.text == "Format" }.count == 1)
    #expect(Eyes.order(reading.lines).map(\.text) == ["File", "Edit", "Format", "View", "Help"])
}

@Test func aMenuRowIsReadAsSeparateWords() async throws {
    let menu = screen([("File      Edit      Format      View      Help", 80, 60)])
    let lines = try await Reading.Memory().lines(of: menu)
    #expect(lines.map(\.text) == ["File", "Edit", "Format", "View", "Help"])
    let boxes = lines.map(\.box)
    let span = (boxes.map(\.minX).min() ?? 0)...(boxes.map(\.maxX).max() ?? 0)
    #expect(zip(boxes, boxes.dropFirst()).allSatisfy { pair in pair.0.midX < pair.1.minX })
    #expect(boxes.allSatisfy { $0.width < (span.upperBound - span.lowerBound) / 2 })
}

/// Real Notepad: the boxes of its menu words nearly touch, though the letters stand 14 pixels apart.
@Test func theLettersTellWhereAWordEnds() {
    let menu = [seen("File", 139, 31), seen("Edit", 172, 32), seen("Format", 206, 49), seen("View", 257, 37), seen("Help", 296, 30)]
    let letters: [Range<Int>] = [139..<161, 176..<195, 210..<247, 261..<286, 301..<327]
    let ink = (139..<330).map { x in letters.contains { $0.contains(x) } }
    #expect(Reading.cut(menu, height: 16) == [[0, 1, 2, 3, 4]])
    let tight = Reading.tightened(menu, ink: ink, from: 139, height: 16)
    #expect(Reading.cut(tight, height: 16) == [[0], [1], [2], [3], [4]])
    // The line's own height may come out larger.
    #expect(Reading.cut(tight, height: 19) == [[0], [1], [2], [3], [4]])
    #expect(tight[1].box?.minX == 176 && tight[1].box?.maxX == 195)
    // A normal space stays a space, and without a picture of the letters nothing changes.
    let words = [seen("Good", 100, 36), seen("morning", 137, 60)]
    let near = (100..<200).map { x in (100..<134).contains(x) || (139..<197).contains(x) }
    #expect(Reading.cut(Reading.tightened(words, ink: near, from: 100, height: 20), height: 20) == [[0, 1]])
    #expect(Reading.tightened(menu, ink: [], from: 139, height: 16) == menu)
}
