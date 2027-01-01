import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import VegaKit

private let screen = CGSize(width: 1920, height: 1080)

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func shade(_ v: CGFloat) -> CGColor {
    CGColor(red: v, green: v, blue: v, alpha: 1)
}

private func picture(draw: (CGContext) -> Void = { _ in }) -> CGImage {
    let w = Int(screen.width), h = Int(screen.height)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(shade(0.94))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    return ctx.makeImage()!
}

private func drawBox(_ ctx: CGContext, _ box: CGRect, border: CGFloat = 0.8, inside: CGFloat? = nil) {
    if let inside {
        ctx.setFillColor(shade(inside))
        ctx.fill(box)
    }
    ctx.setFillColor(shade(border))
    ctx.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: 1))
    ctx.fill(CGRect(x: box.minX, y: box.maxY - 1, width: box.width, height: 1))
    ctx.fill(CGRect(x: box.minX, y: box.minY, width: 1, height: box.height))
    ctx.fill(CGRect(x: box.maxX - 1, y: box.minY, width: 1, height: box.height))
}

private func control(_ id: Int, _ kind: String, _ name: String, _ box: CGRect) -> Control {
    Control(id: id, kind: kind, name: name, box: box)
}

private func word(_ id: Int, _ text: String, pixel: CGRect) -> Word {
    Word(id: id, text: text, box: pixel)
}

private func seen(_ words: [Word], _ controls: [Control]? = nil) -> Sight {
    var sight = Sight(jpeg: Data(), size: screen, words: words, thumb: [UInt8](repeating: 128, count: 64 * 36))
    if let controls { sight.controls = ControlList(window: "Form", all: controls) }
    return sight
}

private func labelWord(_ id: Int, _ text: String, y: CGFloat, x: CGFloat = 380) -> Word {
    let pixel = CGRect(x: x, y: y * screen.height - 12, width: 120, height: 24)
    return word(id, text, pixel: pixel)
}

/// The form from the owner's screen: Hobbies, Languages, Skills, with the column of controls on the right.
private func formControls() -> [Control] {
    [
        control(1, "combobox", "Select Hobbies", r(0.50, 0.1725, 0.25, 0.055)),
        control(2, "combobox", "Select Skills", r(0.50, 0.3725, 0.25, 0.055)),
    ]
}

private func formWords() -> [Word] {
    [
        labelWord(1, "Hobbies", y: 0.20),
        labelWord(2, "Languages", y: 0.30),
        labelWord(3, "Skills", y: 0.40),
    ]
}

private func close(_ a: CGRect, _ b: CGRect, slack: CGFloat = 4) -> Bool {
    let sx = slack / screen.width, sy = slack / screen.height
    return abs(a.minX - b.minX) <= sx && abs(a.minY - b.minY) <= sy
        && abs(a.maxX - b.maxX) <= sx && abs(a.maxY - b.maxY) <= sy
}

@Test func aSingleCaptionInsideADrawnButtonGetsTheWholeButton() {
    let box = r(400, 300, 200, 44)
    let caption = word(1, "Next", pixel: r(460, 313, 80, 18))
    let image = picture { ctx in
        drawBox(ctx, box, border: 0.4)
        ctx.setFillColor(shade(0.2))
        ctx.fill(caption.box)
    }
    let all = AgentEyes.marks(for: seen([caption]), controls: nil, image: image, ownerWords: "Click Next")
    #expect(all.count == 1)
    #expect(all.first?.name == "Next" && all.first?.kind == "button")
    #expect(close(all.first?.box ?? .null, r(400 / screen.width, 300 / screen.height, 200 / screen.width, 44 / screen.height)))
}

@Test func aRowLabelWithAFrameInTheControlColumnBecomesAField() {
    let box = r(960, 294, 480, 59)
    let image = picture { ctx in
        drawBox(ctx, box)
    }
    let all = AgentEyes.marks(for: seen(formWords(), formControls()), controls: ControlList(window: "Form", all: formControls()), image: image)
    let field = all.first { $0.kind == "field" && $0.name == "Languages" }
    #expect(field != nil)
    #expect(close(field?.box ?? .null, r(0.50, 0.2725, 0.25, 0.055)))
    #expect(!all.contains { $0.kind == "text" && $0.name == "Languages" })
}

@Test func aRowLabelWithoutAVisibleFrameStaysATextAndInventsNothing() {
    let image = picture()
    let all = AgentEyes.marks(for: seen(formWords(), formControls()), controls: ControlList(window: "Form", all: formControls()), image: image)
    #expect(!all.contains { $0.kind == "field" && $0.name == "Languages" })
    #expect(all.contains { $0.kind == "text" && $0.name == "Languages" })
}

@Test func aRowLabelAboveItsEmptyPlaceBecomesAFieldWhenFramed() {
    let controls = [
        control(1, "combobox", "Select Hobbies", r(0.50, 0.1725, 0.25, 0.055)),
        control(2, "combobox", "Select Skills", r(0.50, 0.3725, 0.25, 0.055)),
    ]
    let label = word(1, "Languages", pixel: r(960, 276, 300, 28))
    let box = r(960, 308, 480, 60)
    let image = picture { ctx in drawBox(ctx, box) }
    let all = AgentEyes.marks(for: seen([label], controls), controls: ControlList(window: "Form", all: controls), image: image)
    let field = all.first { $0.kind == "field" && $0.name == "Languages" }
    #expect(field != nil)
    #expect(abs((field?.box.midX ?? 0) - 0.625) < 0.01)
    #expect((field?.box.midY ?? 0) > 0.27 && (field?.box.midY ?? 0) < 0.36)
}

@Test func theRowLabelStaysWhen130OtherThingsCrowdThePage() {
    var controls = formControls()
    var id = 10
    for row in 0..<10 {
        for col in 0..<13 {
            controls.append(control(id, "button", "Button \(id)", r(0.02 + CGFloat(col) * 0.072, 0.58 + CGFloat(row) * 0.03, 0.06, 0.025)))
            id += 1
        }
    }
    #expect(controls.count == 132)
    let box = r(960, 294, 480, 59)
    let image = picture { ctx in drawBox(ctx, box) }
    let all = AgentEyes.marks(for: seen(formWords(), controls), controls: ControlList(window: "Form", all: controls), image: image)
    #expect(all.count == AgentEyes.mostMarks)
    #expect(all.contains { $0.kind == "field" && $0.name == "Languages" })
    let text = AgentEyes.list(AgentView(jpeg: Data(), marks: all, window: "Form", sight: seen(formWords(), controls)))
    #expect(text.contains("Languages"))
}

@Test func aSettingsPageKeepsItsControlsWithoutInventedLabels() {
    let controls = [
        control(1, "checkbox", "Dark mode", r(0.50, 0.185, 0.04, 0.03)),
        control(2, "switch", "Night light", r(0.50, 0.285, 0.04, 0.03)),
        control(3, "checkbox", "Auto update", r(0.50, 0.385, 0.04, 0.03)),
    ]
    let words = [
        word(1, "Dark mode", pixel: r(820, 0.20 * screen.height - 12, 130, 24)),
        word(2, "Night light", pixel: r(820, 0.30 * screen.height - 12, 130, 24)),
        word(3, "Auto update", pixel: r(820, 0.40 * screen.height - 12, 130, 24)),
    ]
    let all = AgentEyes.marks(for: seen(words, controls), controls: ControlList(window: "Settings", all: controls))
    #expect(all.map(\.kind) == ["checkbox", "switch", "checkbox"])
    #expect(all.map(\.name) == ["Dark mode", "Night light", "Auto update"])
}

@Test func tableCellsAreNotRowLabels() {
    var controls: [Control] = []
    var words: [Word] = []
    var id = 1
    for row in 0..<3 {
        for col in 0..<3 {
            let box = r(0.05 + CGFloat(col) * 0.30, 0.10 + CGFloat(row) * 0.25, 0.25, 0.10)
            let name = row == 1 && col == 1 ? "Hobbies" : "Cell \(row) \(col)"
            controls.append(control(id, "cell", name, box))
            let pixel = CGRect(x: box.minX * screen.width + 20, y: box.minY * screen.height + 20, width: 120, height: 24)
            words.append(word(id, row == 1 && col == 1 ? "Hobbies" : "Cell \(row) \(col)", pixel: pixel))
            id += 1
        }
    }
    let all = AgentEyes.marks(for: seen(words, controls), controls: ControlList(window: "Table", all: controls))
    #expect(all.count == 9)
    #expect(all.allSatisfy { $0.kind == "cell" })
    #expect(!all.contains { $0.kind == "field" })
}

@Test func aNormalParagraphInventsNothing() {
    let lines = [
        "This is a normal paragraph of text on a page.",
        "It has several lines of words and some commas,",
        "and nothing inside it is a field or a button.",
        "It ends here with a full stop.",
    ]
    let words = lines.enumerated().map { i, line in
        word(i + 1, line, pixel: CGRect(x: 100, y: 100 + i * 30, width: 700, height: 22))
    }
    let all = AgentEyes.marks(for: seen(words), controls: nil)
    #expect(all.count == lines.count)
    #expect(all.allSatisfy { $0.kind == "text" })
    #expect(all.map(\.name) == lines.map { AgentEyes.cleanName($0) })
}

@Test func ownerWordsBringTheirThingFirstInACrowdedList() {
    var controls: [Control] = []
    for i in 0..<130 {
        let row = CGFloat(i / 10), col = CGFloat(i % 10)
        let x: CGFloat = col < 5 ? 0.02 + col * 0.05 : 0.68 + (col - 5) * 0.05
        let name = i == 65 ? "English" : "Button \(i)"
        controls.append(control(i + 1, "button", name, r(x, 0.03 + row * 0.035, 0.045, 0.028)))
    }
    var words = (1...30).map { i in
        word(i, "Word \(i)", pixel: CGRect(x: 620 + CGFloat(i % 3) * 130, y: 100 + CGFloat(i / 3) * 30, width: 100, height: 18))
    }
    words.append(word(31, "Languages", pixel: CGRect(x: 620, y: 420, width: 120, height: 20)))
    let sight = seen(words, controls)
    let plain = AgentEyes.marks(for: sight, controls: sight.controls)
    #expect(plain.count == AgentEyes.mostMarks)
    #expect(!plain.contains { $0.name == "English" })

    let withWords = AgentEyes.marks(for: sight, controls: sight.controls, ownerWords: "Click on English, then choose Languages")
    #expect(withWords.count == AgentEyes.mostMarks)
    #expect(withWords.first?.name == "English")
    #expect(withWords.contains { $0.name == "Languages" })
    let languageIndex = withWords.firstIndex { $0.name == "Languages" }
    let plainTextIndex = withWords.firstIndex { $0.kind == "text" && $0.name != "Languages" }
    #expect(languageIndex != nil && plainTextIndex != nil && languageIndex! < plainTextIndex!)
}
