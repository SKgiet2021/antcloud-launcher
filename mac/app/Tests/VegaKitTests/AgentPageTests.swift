import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VegaKit

private let pageSize = CGSize(width: 1000, height: 500)

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private func control(_ id: Int, _ kind: String, _ name: String, _ box: CGRect, on: Bool? = nil, enabled: Bool = true) -> Control {
    Control(id: id, kind: kind, name: name, box: box, on: on, enabled: enabled)
}

private func word(_ id: Int, _ text: String, _ box: CGRect) -> Word {
    Word(id: id, text: text, box: CGRect(x: box.minX * pageSize.width, y: box.minY * pageSize.height,
                                        width: box.width * pageSize.width, height: box.height * pageSize.height))
}

private func sight(_ words: [Word] = [], controls: ControlList? = nil) -> Sight {
    var seen = Sight(jpeg: Data(), size: pageSize, words: words, thumb: [UInt8](repeating: 128, count: 64 * 36))
    seen.controls = controls
    return seen
}

private func marks(_ seen: Sight) -> [AgentMark] {
    AgentEyes.marks(for: seen, controls: seen.controls)
}

// MARK: - Everything on the page gets a number

@Test func aFullPageKeepsAllItsButtonsAndThenTexts() {
    var controls: [Control] = []
    var id = 1
    for row in 0..<8 {
        for col in 0..<10 {
            controls.append(control(id, "button", "B\(id)", r(0.02 + CGFloat(col) * 0.095, 0.06 + CGFloat(row) * 0.105, 0.06, 0.035)))
            id += 1
        }
    }
    var words: [Word] = []
    for row in 0..<4 {
        for col in 0..<10 {
            words.append(word(row * 10 + col + 1, "Note \(row * 10 + col)", r(0.03 + CGFloat(col) * 0.095, 0.10 + CGFloat(row) * 0.105, 0.05, 0.02)))
        }
    }
    let all = marks(sight(words, controls: ControlList(window: "Page", all: controls)))
    #expect(all.count == AgentEyes.mostMarks)
    let buttons = all.filter { $0.kind == "button" }
    let texts = all.filter { $0.kind == "text" }
    #expect(buttons.count == 80)
    #expect(texts.count == 30)
    #expect(all.prefix(80).allSatisfy { $0.kind == "button" })
    #expect(all.dropFirst(80).allSatisfy { $0.kind == "text" })
}

@Test func controlsOffTheFrontAreaComeAfterThoseInIt() {
    var controls: [Control] = []
    var id = 1
    for i in 0..<35 {
        controls.append(control(id, "button", "Left \(i)", r(0.05, 0.03 + CGFloat(i) * 0.013, 0.05, 0.009)))
        id += 1
        controls.append(control(id, "button", "Right \(i)", r(0.85, 0.03 + CGFloat(i) * 0.013, 0.05, 0.009)))
        id += 1
    }
    for i in 0..<60 {
        controls.append(control(id, "button", "Bar \(i)", r(0.02 + CGFloat(i % 15) * 0.06, 0.93, 0.05, 0.03)))
        id += 1
    }
    var words: [Word] = []
    for i in 0..<20 {
        words.append(word(i + 1, "Front \(i)", r(0.35, 0.08 + CGFloat(i) * 0.021, 0.12, 0.018)))
    }
    let all = marks(sight(words, controls: ControlList(window: "Page", all: controls)))
    #expect(all.count == 105)
    #expect(all.filter { $0.name.hasPrefix("Left ") }.count == 35)
    #expect(all.filter { $0.name.hasPrefix("Right ") }.count == 35)
    #expect(all.filter { $0.kind == "text" }.count >= AgentEyes.textPlaces)
}

@Test func unnamedCheckboxesRadiosSwitchesAndSlidersTakeLabelsAndStayNamed() {
    let list = ControlList(window: "Form", all: [
        control(1, "checkbox", "", r(0.10, 0.10, 0.02, 0.03)),
        control(2, "checkbox", "", r(0.10, 0.20, 0.02, 0.03)),
        control(3, "radiobutton", "", r(0.10, 0.30, 0.02, 0.03)),
        control(4, "switch", "", r(0.10, 0.40, 0.03, 0.02)),
        control(5, "slider", "", r(0.40, 0.60, 0.20, 0.03)),
        control(6, "checkbox", "", r(0.40, 0.10, 0.02, 0.03)),
    ])
    let seen = sight([
        word(1, "Newsletter", r(0.125, 0.105, 0.08, 0.025)),
        word(2, "Left label", r(0.03, 0.205, 0.06, 0.025)),
        word(3, "Right label", r(0.125, 0.205, 0.08, 0.025)),
        word(4, "Small", r(0.05, 0.305, 0.045, 0.025)),
        word(5, "Dark mode", r(0.10, 0.36, 0.06, 0.02)),
        word(6, "Volume", r(0.33, 0.605, 0.06, 0.025)),
    ], controls: list)
    let all = marks(seen)
    #expect(all.count == 7)
    #expect(all.filter { $0.kind == "checkbox" }.map(\.name).sorted() == ["Newsletter", "Right label", "checkbox without a name"])
    #expect(all.first { $0.kind == "radio" }?.name == "Small")
    #expect(all.first { $0.kind == "switch" }?.name == "Dark mode")
    #expect(all.first { $0.kind == "slider" }?.name == "Volume")
    #expect(all.filter { $0.kind == "text" }.map(\.name) == ["Left label"])
}

@Test func iconButtonsStayAtMost15AfterNamedOnesAndOnlyInFront() {
    var controls: [Control] = [
        control(1, "button", "Save", r(0.05, 0.03, 0.08, 0.04)),
        control(2, "button", "Open", r(0.18, 0.03, 0.08, 0.04)),
        control(3, "button", "Close", r(0.31, 0.03, 0.08, 0.04)),
        control(4, "button", "", r(0.6, 0.03, 0.005, 0.005)),
        control(5, "button", "", r(0.5, 0.94, 0.04, 0.03)),
    ]
    for i in 0..<20 {
        controls.append(control(10 + i, "button", "", r(0.05 + CGFloat(i % 5) * 0.12, 0.2 + CGFloat(i / 5) * 0.07, 0.03, 0.03)))
    }
    let all = marks(sight(controls: ControlList(window: "Page", all: controls)))
    #expect(all.count == 18)
    #expect(all.prefix(3).map(\.name) == ["Save", "Open", "Close"])
    #expect(all.dropFirst(3).allSatisfy { $0.kind == "button" && $0.name == "button without a name" })
    #expect(all.allSatisfy { $0.box.midY <= 0.9 })
}

@Test func calendarDaysAndArrowsGetMarks() {
    var words: [Word] = [
        word(1, "December 2026", r(0.42, 0.08, 0.16, 0.04)),
        word(2, "‹", r(0.39, 0.085, 0.015, 0.03)),
        word(3, "›", r(0.60, 0.085, 0.015, 0.03)),
        word(4, "«", r(0.05, 0.80, 0.015, 0.03)),
        word(5, "Hello", r(0.07, 0.80, 0.06, 0.03)),
        word(6, "9", r(0.80, 0.70, 0.02, 0.03)),
    ]
    for i in 0..<6 {
        words.append(word(10 + i, "\(i + 1)", r(0.20 + CGFloat(i) * 0.08, 0.25, 0.02, 0.03)))
    }
    words.append(word(20, "8", r(0.20, 0.35, 0.02, 0.03)))
    words.append(word(21, "15", r(0.20, 0.42, 0.025, 0.03)))
    words.append(word(22, "22", r(0.20, 0.49, 0.025, 0.03)))
    let all = marks(sight(words))
    let names = all.filter { $0.kind == "text" }.map(\.name)
    for day in ["1", "2", "3", "4", "5", "6", "8"] {
        #expect(names.contains(day), "day \(day)")
    }
    #expect(names.contains("‹") && names.contains("›"))
    #expect(!names.contains("9"))
    #expect(!names.contains("«"))
}

@Test func cellsComeAfterOtherControlsCappedAt30NearestMiddleAndCanBeEmpty() {
    var controls: [Control] = [control(1, "button", "Top", r(0.40, 0.02, 0.10, 0.04))]
    var id = 2
    for row in 0..<5 {
        for col in 0..<8 {
            let x = 0.05 + CGFloat(col) * 0.11, y = 0.15 + CGFloat(row) * 0.14
            let name = row == 2 && col == 3 ? "" : "Cell \(row) \(col)"
            controls.append(control(id, "cell", name, r(x, y, 0.09, 0.10)))
            id += 1
        }
    }
    let all = marks(sight(controls: ControlList(window: "Table", all: controls)))
    #expect(all.count == 31)
    #expect(all.first?.name == "Top" && all.first?.kind == "button")
    let cells = all.dropFirst()
    #expect(cells.allSatisfy { $0.kind == "cell" })
    let empty = cells.first { $0.name.isEmpty }
    #expect(empty != nil)
    #expect(abs((empty?.box.minX ?? 0) - 0.38) < 1e-6 && abs((empty?.box.minY ?? 0) - 0.43) < 1e-6)
    #expect(cells.contains { $0.name == "Cell 2 2" })
    #expect(!cells.contains { $0.name == "Cell 0 0" || $0.name == "Cell 4 7" })
    var union = controls[0].box
    for c in controls.dropFirst() { union = union.union(c.box) }
    let region = union.insetBy(dx: -0.04, dy: -0.04).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    let center = CGPoint(x: region.midX, y: region.midY)
    let sorted = controls.dropFirst().sorted { a, b in
        let da = pow(a.box.midX - center.x, 2) + pow(a.box.midY - center.y, 2)
        let db = pow(b.box.midX - center.x, 2) + pow(b.box.midY - center.y, 2)
        if da != db { return da < db }
        return a.box.minY == b.box.minY ? a.box.minX < b.box.minX : a.box.minY < b.box.minY
    }
    #expect(Set(cells.map(\.name)) == Set(sorted.prefix(30).map(\.name)))
}

@Test @MainActor func pagesWith90LongNamedMarksAllAppearInTheList() {
    let longName = AgentEyes.cleanName(String(repeating: "Long word ", count: 4))
    let many = (1...90).map { i in
        AgentMark(number: i, kind: i % 3 == 0 ? "checkbox" : "button",
                  name: longName,
                  box: r(0.05, 0.05, 0.1, 0.04), on: i % 3 == 0 ? false : nil)
    }
    let seen = sight(controls: ControlList(window: "Long Window Title", all: []))
    let text = AgentEyes.list(AgentView(jpeg: Data(), marks: many, window: "Long Window Title", sight: seen))
    #expect(text.count <= AgentEyes.mostText)
    #expect(text.contains("90 "))
    #expect(!text.contains("more"))
    #expect(longName.count <= AgentEyes.nameLimit)
}

@Test func paintedNumbersStayOffTheTextTheyStandFor() {
    var all: [AgentMark] = []
    var words: [CGRect] = []
    for i in 0..<90 {
        let col = CGFloat(i % 10), row = CGFloat(i / 10)
        let b = r(0.02 + col * 0.097, 0.03 + row * 0.10, 0.08, 0.035)
        all.append(AgentMark(number: i + 1, kind: "text", name: "Word \(i)", box: b))
        words.append(b)
    }
    let size = CGSize(width: 1280, height: 720)
    let layout = AgentEyes.labelLayout(all, size: size, words: words)
    #expect(layout.rects.count == all.count)
    for (i, rect) in layout.rects.enumerated() {
        let own = CGRect(x: words[i].minX * size.width, y: words[i].minY * size.height,
                         width: words[i].width * size.width, height: words[i].height * size.height)
        let overlap = rect.intersection(own)
        #expect(overlap.isNull || overlap.isEmpty)
    }
}

@Test func marksStayQuickOnAFullPage() {
    var controls: [Control] = []
    for i in 1...60 {
        let col = CGFloat((i - 1) % 10)
        let row = CGFloat((i - 1) / 10)
        controls.append(control(i, i % 5 == 0 ? "checkbox" : "button", "Button number \(i)",
                                r(0.02 + col * 0.096, 0.03 + row * 0.07, 0.08, 0.035),
                                on: i % 5 == 0 ? i % 2 == 0 : nil))
    }
    var words: [Word] = []
    for i in 1...90 {
        let col = CGFloat((i - 1) % 6)
        let row = CGFloat((i - 1) / 6)
        words.append(word(i, "Words number \(i)", r(0.02 + col * 0.16, 0.52 + row * 0.05, 0.14, 0.02)))
    }
    let seen = sight(words, controls: ControlList(window: "Front", all: controls))
    var built = AgentEyes.marks(for: seen, controls: seen.controls)
    let start = ContinuousClock.now
    for _ in 0..<20 { built = AgentEyes.marks(for: seen, controls: seen.controls) }
    let elapsed = ContinuousClock.now - start
    #expect(built.count == AgentEyes.mostMarks)
    #expect(elapsed < .milliseconds(800))
    let parts = elapsed.components
    let ms = (Double(parts.seconds) + Double(parts.attoseconds) / 1e18) * 1000 / 20
    #expect(ms < 40)
}

// MARK: - Typing in a cell and sliders drawn by the page

private final class PagePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ text: String) { lock.withLock { _acts.append(text) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.2f,%.2f left x%d", point.x, point.y, count))
    }
    func hover(_ point: CGPoint) async throws { note(String(format: "hover %.2f,%.2f", point.x, point.y)) }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { note("drag") }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws { note("scroll") }
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class PageSource: @unchecked Sendable {
    private let lock = NSLock()
    private let views: [AgentView]
    private var used = 0
    init(_ views: [AgentView]) { self.views = views }
    func next() -> AgentView {
        lock.withLock {
            let view = views[min(used, views.count - 1)]
            used += 1
            return view
        }
    }
}

private func pageHand(_ pc: PagePC, _ source: PageSource) -> AgentHand {
    var t = AgentHand.Timings()
    t.settleFirst = 0.005; t.settleAgain = 0.005; t.settleAll = 0.02; t.settlePoll = 0.004
    t.hover = 0.001; t.repeatKey = 0.001
    return AgentHand(pc: pc, helper: nil, on: { _ in }, approve: { _, _ in true },
                     lookAt: { _, _ in source.next() },
                     changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
                     now: { Date() }, timings: t)
}

@Test func typingIntoACellWorksLikeIntoAField() async throws {
    let cellBox = r(0.2, 0.3, 0.2, 0.06)
    let cell = AgentMark(number: 1, kind: "cell", name: "", box: cellBox)
    let initial = AgentView(jpeg: Data("a".utf8), marks: [cell], window: "Table", sight: sight(controls: ControlList(window: "Table", all: [control(1, "cell", "", cellBox)])))
    let focused = initial
    let shown = AgentView(jpeg: Data("b".utf8), marks: [AgentMark(number: 1, kind: "cell", name: "hello", box: cellBox)], window: "Table",
                          sight: sight([Word(id: 1, text: "hello", box: CGRect(x: 210, y: 152, width: 50, height: 16))], controls: ControlList(window: "Table", all: [control(1, "cell", "hello", cellBox)])))
    let pc = PagePC()
    let hand = pageHand(pc, PageSource([initial, focused, shown, shown]))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("hello", mark: 1, enter: false)))
    #expect(result.end == .did)
    #expect(pc.acts.contains("type hello"))
}

private func makeJPEG(_ draw: (CGContext) -> Void = { _ in }) -> Data {
    let width = 1280, height = 720
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.94, green: 0.94, blue: 0.94, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(ctx)
    let image = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    _ = CGImageDestinationFinalize(dest)
    return data as Data
}

private func top(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: 720 - y - h, width: w, height: h)
}

private func fill(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ grey: CGFloat) {
    ctx.setFillColor(CGColor(red: grey, green: grey, blue: grey, alpha: 1))
    ctx.fill(top(x, y, w, h))
}

private let slideSize = CGSize(width: 1280, height: 720)

private func slideView(_ jpeg: Data, _ marks: [AgentMark], controls: [Control] = []) -> AgentView {
    var seen = Sight(jpeg: jpeg, size: slideSize, words: [], thumb: [])
    if !controls.isEmpty { seen.controls = ControlList(window: "Page", all: controls) }
    return AgentView(jpeg: Data("x".utf8), marks: marks, window: "Page", sight: seen)
}

private func slideMark(_ kind: String = "text", _ name: String = "Brightness", _ box: CGRect) -> AgentMark {
    AgentMark(number: 1, kind: kind, name: name, box: box)
}

@Test func slideTakesAPageDrawnHorizontalBarFromATextMark() async throws {
    let jpeg = makeJPEG { fill($0, 200, 380, 500, 10, 0.2) }
    let mark = slideMark("text", "Brightness", r(0.2, 380.0 / 720, 0.5, 10.0 / 720))
    let view = slideView(jpeg, [mark])
    let pc = PagePC()
    let hand = pageHand(pc, PageSource([view]))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .slide(mark: 1, percent: 25)))
    #expect(result.end == .did)
    #expect(pc.acts.contains("click 0.25,0.53 left x1"), "\(pc.acts)")
}

@Test func slideTakesAPageDrawnVerticalBar() async throws {
    let jpeg = makeJPEG { fill($0, 400, 150, 10, 300, 0.2) }
    let mark = slideMark("text", "Volume", r(400.0 / 1280, 0.2, 10.0 / 1280, 0.4))
    let view = slideView(jpeg, [mark])
    let pc = PagePC()
    let hand = pageHand(pc, PageSource([view]))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .slide(mark: 1, percent: 50)))
    #expect(result.end == .did)
    #expect(pc.acts.contains("click 0.32,0.42 left x1"), "\(pc.acts)")
}

@Test func slideStillRefusesATextMarkWithoutABarOrWithAShortBar() async throws {
    for jpeg in [
        makeJPEG(),
        makeJPEG { fill($0, 300, 300, 40, 15, 0.2) },
    ] {
        let mark = slideMark("text", "Brightness", r(0.2, 0.38, 0.4, 0.06))
        let view = slideView(jpeg, [mark])
        let pc = PagePC()
        let hand = pageHand(pc, PageSource([view]))
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: .slide(mark: 1, percent: 50)))
        #expect(result.end == .cant)
        #expect(result.say.contains("is not a slider"))
        #expect(pc.acts.isEmpty)
    }
}

@Test func slideTakesANamelessWideBarOverAPageDrawnBar() async throws {
    let jpeg = makeJPEG { fill($0, 200, 380, 500, 10, 0.2) }
    let mark = slideMark("button", "", r(0.2, 0.52, 0.5, 0.04))
    let view = slideView(jpeg, [mark])
    let pc = PagePC()
    let hand = pageHand(pc, PageSource([view]))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .slide(mark: 1, percent: 25)))
    #expect(result.end == .did)
    #expect(pc.acts.contains("click 0.25,0.53 left x1"), "\(pc.acts)")
}

@Test func slideFindsTheBarAroundAHelperSliderThumb() async throws {
    let jpeg = makeJPEG { fill($0, 200, 380, 500, 10, 0.2) }
    let thumb = r(0.48, 0.52, 0.02, 0.03)
    let mark = AgentMark(number: 1, kind: "slider", name: "Volume", box: thumb)
    let view = slideView(jpeg, [mark], controls: [Control(id: 1, kind: "slider", name: "Volume", box: thumb)])
    let pc = PagePC()
    let hand = pageHand(pc, PageSource([view]))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .slide(mark: 1, percent: 25)))
    #expect(result.end == .did)
    #expect(pc.acts.contains("click 0.25,0.53 left x1"), "\(pc.acts)")
}

@Test func slideRefusesAHelperSliderThumbWithoutABar() async throws {
    let jpeg = makeJPEG()
    let thumb = r(0.48, 0.52, 0.02, 0.03)
    let mark = AgentMark(number: 1, kind: "slider", name: "Volume", box: thumb)
    let view = slideView(jpeg, [mark], controls: [Control(id: 1, kind: "slider", name: "Volume", box: thumb)])
    let pc = PagePC()
    let hand = pageHand(pc, PageSource([view]))
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .slide(mark: 1, percent: 25)))
    #expect(result.end == .cant)
    #expect(result.say.contains("is not a slider"))
    #expect(pc.acts.isEmpty)
}

// MARK: - Things without a name stay careful

@Test func anIconBesideDeleteStillAsks() {
    let name = "button without a name"
    #expect(AgentEyes.onWords(name) == "")
    #expect(AgentEyes.onWords("button without a name (next to Delete)") == "")
    #expect(AgentEyes.onWords("Save") == "Save")
    let step = Step(say: "Click \"\(name)\"", move: .click(CGPoint(x: 0.3, y: 0.3), .left, count: 1, on: AgentEyes.onWords(name)), risk: nil, note: nil)
    let scene = Guard.Scene(words: [word(1, "Delete", r(0.32, 0.29, 0.04, 0.02))], size: pageSize)
    #expect(Guard.check(step, on: scene) == .ask("This can delete something."))
}

@Test func aLongButtonIsJudgedByItsWholeText() {
    let whole = "Yes, I have read everything on this page and want to delete my account"
    let cut = AgentEyes.cleanName(whole)
    #expect(!cut.contains("delete"))
    let step = Step(say: "Click \"\(cut)\"", move: .click(CGPoint(x: 0.4, y: 0.4), .left, count: 1, on: cut), risk: nil, note: nil)
    let scene = Guard.Scene(words: [word(1, whole, r(0.2, 0.39, 0.4, 0.02))], size: pageSize)
    #expect(Guard.check(step, on: scene) == .ask("This can delete something."))
}

@Test func aNamelessThingIsOnlyFoundAtItsOldPlace() {
    let old = AgentMark(number: 1, kind: "button", name: "button without a name", box: r(0.2, 0.2, 0.03, 0.04))
    let other = AgentMark(number: 1, kind: "button", name: "button without a name", box: r(0.6, 0.2, 0.03, 0.04))
    func view(_ m: AgentMark) -> AgentView { AgentView(jpeg: Data(), marks: [m], window: "Page", sight: sight()) }
    #expect(AgentHand.sameMark(old, in: view(other), from: view(old)) == nil)
    #expect(AgentHand.sameMark(old, in: view(old), from: view(old)) != nil)
}

/// Every kind of card and every long window: the button is named after its own card, and the last one is never lost.
@Test func equalButtonsAreNamedAfterTheirCardAndTheLastButtonStays() {
    let titles = ["Red Kettle", "Blue Kettle", "Mugs, Set of 4", "Mugs, Set of 2"]
    var controls: [Control] = [], words: [Word] = []
    for (i, title) in titles.enumerated() {
        let x = 0.1 + CGFloat(i % 2) * 0.4, y = 0.1 + CGFloat(i / 2) * 0.4
        words.append(word(i * 3 + 1, title, r(x, y, 0.12, 0.022)))
        words.append(word(i * 3 + 2, "4.8 rating", r(x, y + 0.04, 0.05, 0.012)))
        words.append(word(i * 3 + 3, "$1\(i).00", r(x, y + 0.2, 0.05, 0.02)))
        controls.append(control(i + 1, "button", "Add to cart", r(x + 0.2, y + 0.2, 0.08, 0.03)))
    }
    let cards = marks(sight(words, controls: ControlList(window: "Shop", all: controls))).filter { $0.kind == "button" }
    #expect(cards.map(\.name) == titles.map { "Add to cart (under \($0))" })

    var many = (0..<150).map { control($0 + 1, "listitem", "Row \($0)", r(0.05 + CGFloat($0 % 3) * 0.3, 0.02 + CGFloat($0 / 3) * 0.018, 0.25, 0.012)) }
    many.append(control(500, "button", "Save", r(0.8, 0.95, 0.06, 0.03)))
    let bar = [control(600, "button", "Start", r(0.01, 0.97, 0.02, 0.02))]
    let long = marks(sight([], controls: ControlList(window: "Save As", all: many, taskbar: bar)))
    #expect(long.count == AgentEyes.mostMarks)
    for name in ["Save", "Row 0", "Row 149"] { #expect(long.contains { $0.name == name }, "\(name)") }
}
