import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import VegaKit

private let pictureSize = CGSize(width: 1920, height: 1080)

private func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect {
    CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
}

private func shade(_ v: CGFloat) -> CGColor {
    CGColor(red: v, green: v, blue: v, alpha: 1)
}

private func roundTrip(_ image: CGImage, quality: Double = 0.6) -> CGImage {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    _ = CGImageDestinationFinalize(destination)
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    return CGImageSourceCreateImageAtIndex(source, 0, nil)!
}

/// A 1920x1080 picture drawn in top-left coordinates, then blurred by a JPEG round trip.
private func page(background: CGFloat = 1, draw: (CGContext) -> Void) -> CGImage {
    let w = Int(pictureSize.width), h = Int(pictureSize.height)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(shade(background))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    return roundTrip(ctx.makeImage()!)
}

private func drawBox(_ ctx: CGContext, _ x: Int, _ y: Int, _ w: Int, _ h: Int, border: CGFloat, inside: CGFloat? = nil) {
    if let inside {
        ctx.setFillColor(shade(inside))
        ctx.fill(rect(x, y, w, h))
    }
    ctx.setFillColor(shade(border))
    ctx.fill(rect(x, y, w, 1))
    ctx.fill(rect(x, y + h - 1, w, 1))
    ctx.fill(rect(x, y, 1, h))
    ctx.fill(rect(x + w - 1, y, 1, h))
}

private func drawLabel(_ ctx: CGContext, _ box: CGRect, shade v: CGFloat = 0.15) {
    ctx.setFillColor(shade(v))
    let bars = 5
    let step = box.width / CGFloat(bars)
    for i in 0..<bars {
        let x = box.minX + CGFloat(i) * step + 2
        ctx.fill(CGRect(x: x, y: box.minY + box.height * 0.25, width: max(2, step * 0.45), height: box.height * 0.5))
    }
}

private func seen(_ words: [(String, CGRect)], controls: [Control]? = nil) -> Sight {
    let list = words.enumerated().map { Word(id: $0.offset + 1, text: $0.element.0, box: $0.element.1) }
    var sight = Sight(jpeg: Data(), size: pictureSize, words: list, thumb: [UInt8](repeating: 128, count: 64 * 36))
    if let controls { sight.controls = ControlList(window: "Form", all: controls) }
    return sight
}

private func close(_ a: CGRect, _ pixel: CGRect, slack: CGFloat = 4) -> Bool {
    let b = CGRect(x: pixel.minX / pictureSize.width, y: pixel.minY / pictureSize.height,
                   width: pixel.width / pictureSize.width, height: pixel.height / pictureSize.height)
    let sx = slack / pictureSize.width, sy = slack / pictureSize.height
    return abs(a.minX - b.minX) <= sx && abs(a.minY - b.minY) <= sy
        && abs(a.maxX - b.maxX) <= sx && abs(a.maxY - b.maxY) <= sy
}

@Test func aDrawnBoxRightOfItsLabelBecomesAFieldAndTheLabelIsNotText() {
    let label = rect(280, 200, 110, 22)
    let image = page { ctx in
        drawLabel(ctx, label)
        drawBox(ctx, 410, 197, 180, 28, border: 0.8)
    }
    let all = AgentEyes.marks(for: seen([("Languages", label)]), controls: nil, image: image)
    #expect(all.count == 1)
    #expect(all.first?.kind == "field")
    #expect(all.first?.name == "Languages")
    #expect(all.first?.byValue == false)
    #expect(close(all.first?.box ?? .null, rect(410, 197, 180, 28)))

    // Without a picture nothing changes.
    let plain = AgentEyes.marks(for: seen([("Languages", label)]), controls: nil)
    #expect(plain.map(\.kind) == ["text"])
    #expect(plain.map(\.name) == ["Languages"])
}

@Test func aBoxOnADarkPageIsFoundToo() {
    let label = rect(300, 400, 100, 22)
    let image = page(background: 0.08) { ctx in
        drawLabel(ctx, label, shade: 0.85)
        drawBox(ctx, 420, 397, 160, 28, border: 0.45, inside: 0.08)
    }
    let all = AgentEyes.marks(for: seen([("Theme", label)]), controls: nil, image: image)
    #expect(all.count == 1)
    #expect(all.first?.kind == "field")
    #expect(all.first?.name == "Theme")
    #expect(close(all.first?.box ?? .null, rect(420, 397, 160, 28)))
}

@Test func aBoxDirectlyBelowItsLabelBecomesAField() {
    let label = rect(500, 300, 80, 20)
    let image = page { ctx in
        drawLabel(ctx, label)
        drawBox(ctx, 500, 332, 320, 34, border: 0.8)
    }
    let all = AgentEyes.marks(for: seen([("Email", label)]), controls: nil, image: image)
    #expect(all.count == 1)
    #expect(all.first?.kind == "field")
    #expect(all.first?.name == "Email")
    #expect(close(all.first?.box ?? .null, rect(500, 332, 320, 34)))
}

@Test func twoLinePasswordLabelGivesNoField() {
    let confirm = rect(300, 200, 90, 20)
    let password = rect(300, 228, 100, 20)
    let image = page { ctx in
        drawLabel(ctx, confirm)
        drawLabel(ctx, password)
        drawBox(ctx, 420, 224, 180, 28, border: 0.8)
    }
    let all = AgentEyes.marks(for: seen([("Confirm", confirm), ("Password", password)]), controls: nil, image: image)
    #expect(!all.contains { $0.kind == "field" })
    #expect(all.map(\.name) == ["Confirm", "Password"])
    #expect(all.allSatisfy { $0.kind == "text" })
}

@Test func anUnderlineIsNotABox() {
    let label = rect(300, 200, 70, 20)
    let image = page { ctx in
        drawLabel(ctx, label)
        ctx.setFillColor(shade(0.8))
        ctx.fill(rect(300, 226, 130, 1))
    }
    let all = AgentEyes.marks(for: seen([("Name", label)]), controls: nil, image: image)
    #expect(!all.contains { $0.kind == "field" })
    #expect(all.map(\.kind) == ["text"])
    #expect(all.map(\.name) == ["Name"])
}

@Test func aButtonWithWordsIsNotAnEmptyBox() {
    let label = rect(300, 300, 80, 20)
    let image = page { ctx in
        drawLabel(ctx, label)
        drawBox(ctx, 400, 294, 180, 30, border: 0.55)
        ctx.setFillColor(shade(0.1))
        for i in 0..<5 {
            ctx.fill(rect(420 + i * 30, 300, 14, 17))
        }
    }
    let all = AgentEyes.marks(for: seen([("Action", label)]), controls: nil, image: image)
    #expect(!all.contains { $0.kind == "field" })
    #expect(all.map(\.kind) == ["text"])
}

@Test func aBoxCoveredByAHelperFieldGetsNoSecondMark() {
    let label = rect(280, 200, 110, 22)
    let image = page { ctx in
        drawLabel(ctx, label)
        drawBox(ctx, 410, 197, 180, 28, border: 0.8)
    }
    let unit = rect(410, 197, 180, 28)
    let controlBox = CGRect(x: unit.minX / pictureSize.width, y: unit.minY / pictureSize.height,
                            width: unit.width / pictureSize.width, height: unit.height / pictureSize.height)
    let controls = [Control(id: 1, kind: "edit", name: "Languages", box: controlBox)]
    let all = AgentEyes.marks(for: seen([("Languages", label)], controls: controls), controls: ControlList(window: "Form", all: controls), image: image)
    #expect(all.count == 1)
    #expect(all.first?.kind == "field")
    #expect(all.first?.name == "Languages")
}

@Test func fortyLabelsStayFastAndAtMostTwelveBecomeFields() {
    var labels: [CGRect] = []
    var words: [(String, CGRect)] = []
    let image = page { ctx in
        for i in 0..<40 {
            let y = 20 + i * 26
            let label = rect(200, y + 2, 100, 16)
            drawLabel(ctx, label)
            drawBox(ctx, 320, y, 180, 20, border: 0.8)
            labels.append(label)
            words.append(("Label\(i + 1)", label))
        }
    }
    let start = ContinuousClock.now
    let found = AgentDrawnBoxes.find(in: image, labels: labels)
    let parts = (ContinuousClock.now - start).components
    let ms = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    print(String(format: "AgentDrawnBoxes 40 labels: %.2f ms, found %d", ms, found.count))
    #expect(found.count == 40)
    let all = AgentEyes.marks(for: seen(words), controls: nil, image: image)
    #expect(all.filter { $0.kind == "field" }.count == 12)
}

@Test func aPasswordFieldWindowsKnowsNeverGetsANumberWhateverItsLabelSays() {
    let label = rect(280, 200, 110, 22)
    let image = page { ctx in
        drawLabel(ctx, label)
        drawBox(ctx, 410, 197, 180, 28, border: 0.8)
    }
    let unit = CGRect(x: 410 / pictureSize.width, y: 197 / pictureSize.height, width: 180 / pictureSize.width, height: 28 / pictureSize.height)
    let controls = [Control(id: 1, kind: "password", name: "", box: unit)]
    let all = AgentEyes.marks(for: seen([("Geheim", label)], controls: controls), controls: ControlList(window: "Form", all: controls), image: image)
    #expect(!all.contains { $0.kind == "field" })
}

@Test func aBoxBetweenTwoLabelsBelongsToTheOneBesideIt() {
    let above = rect(420, 172, 70, 18), label = rect(280, 200, 110, 22)
    let image = page { ctx in
        drawLabel(ctx, above)
        drawLabel(ctx, label)
        drawBox(ctx, 410, 197, 180, 28, border: 0.55)
    }
    let all = AgentEyes.marks(for: seen([("Hockey", above), ("Languages", label)]), controls: nil, image: image)
    #expect(all.filter { $0.kind == "field" }.map(\.name) == ["Languages"])
}

@Test func anEmptyTableCellIsNotAField() {
    let label = rect(210, 203, 90, 16)
    let image = page { ctx in
        drawLabel(ctx, label)
        for row in 0..<4 { for column in 0..<4 { drawBox(ctx, 200 + column * 160, 137 + row * 30, 161, 31, border: 0.7) } }
    }
    let all = AgentEyes.marks(for: seen([("Total", label)]), controls: nil, image: image)
    #expect(!all.contains { $0.kind == "field" })
}
