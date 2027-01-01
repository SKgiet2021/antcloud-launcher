import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VegaKit

private let stepScreen = CGSize(width: 1280, height: 720)

private func makeJPEG(background: CGFloat = 0.94, _ draw: (CGContext) -> Void = { _ in }) -> Data {
    let width = 1280, height = 720
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: background, green: background, blue: background, alpha: 1))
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

private func word(_ id: Int, _ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Word {
    Word(id: id, text: text, box: CGRect(x: x, y: y, width: w, height: h))
}

private func sight(_ jpeg: Data, words: [Word] = [], controls: ControlList? = nil) -> Sight {
    var seen = Sight(jpeg: jpeg, size: stepScreen, words: words, thumb: [])
    seen.controls = controls
    return seen
}

private func eyeView(_ seen: Sight, marks: [AgentMark] = [], window: String? = nil) -> AgentView {
    AgentView(jpeg: Data([1]), marks: marks, window: window, sight: seen)
}

private func mark(_ number: Int, _ kind: String = "button", _ name: String = "",
                  _ box: CGRect = CGRect(x: 0.2, y: 0.4, width: 0.1, height: 0.1)) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box)
}

// MARK: - Failure 2 and the pixel compare

@Test func jitteredOCRWordsWithTheSamePixelsAreNoNewWordsAndNoChange() {
    let jpeg = makeJPEG { ctx in
        fill(ctx, 100, 100, 300, 160, 0.2)
    }
    let oldWords = [
        word(1, "Music", 120, 110, 80, 18),
        word(2, "Quick", 120, 140, 80, 18),
        word(3, "access", 120, 170, 100, 18),
        word(4, "Hello", 120, 220, 80, 18),
    ]
    let newWords = [
        word(1, "Mlcic", 121, 110, 80, 18),
        word(2, "Ouick", 120, 141, 80, 18),
        word(3, "accecc", 120, 170, 100, 18),
        word(4, "Hello", 120, 220, 80, 18),
    ]
    let old = eyeView(sight(jpeg, words: oldWords))
    let new = eyeView(sight(jpeg, words: newWords))
    #expect(AgentEyes.difference(old, new) == "")
    #expect(!AgentEyes.changed(old, new))
}

@Test func oldWordReadingNearlyTheSameIsNotNewEvenWhenOtherPixelsChanged() {
    let oldJPEG = makeJPEG(background: 0.3)
    let newJPEG = makeJPEG(background: 0.3) { ctx in
        fill(ctx, 80, 120, 460, 200, 0.95)
    }
    let old = eyeView(sight(oldJPEG, words: [word(1, "Settings", 120, 140, 120, 22)]))
    let new = eyeView(sight(newJPEG, words: [word(1, "Sett1ngs", 122, 141, 120, 22)]))
    #expect(AgentEyes.difference(old, new) == "")
    #expect(AgentEyes.changed(old, new))
}

@Test func aRealNewDialogNamesItsNewWords() {
    let oldJPEG = makeJPEG(background: 0.3)
    let newJPEG = makeJPEG(background: 0.3) { ctx in
        fill(ctx, 400, 200, 480, 280, 0.97)
        fill(ctx, 420, 210, 160, 24, 0.1)
        fill(ctx, 460, 380, 110, 26, 0.1)
    }
    let old = eyeView(sight(oldJPEG, words: [
        word(1, "File", 100, 30, 60, 18),
        word(2, "Edit", 180, 30, 60, 18),
    ]))
    let new = eyeView(sight(newJPEG, words: [
        word(1, "File", 100, 30, 60, 18),
        word(2, "Edit", 180, 30, 60, 18),
        word(3, "Confirm", 440, 212, 120, 20),
    ]))
    #expect(AgentEyes.difference(old, new) == "New words on the screen: \"Confirm\".")
    #expect(AgentEyes.changed(old, new))
}

@Test func pointerCaretAndClockDoNotCountAsChange() {
    let oldJPEG = makeJPEG(background: 0.88) { ctx in
        fill(ctx, 100, 100, 120, 20, 0.1)
    }
    let newJPEG = makeJPEG(background: 0.88) { ctx in
        fill(ctx, 100, 100, 120, 20, 0.1)
        fill(ctx, 300, 400, 9, 15, 0.05)       // pointer
        fill(ctx, 600, 300, 2, 12, 0.05)       // blinking caret
        fill(ctx, 1120, 684, 90, 14, 0.05)     // taskbar clock
    }
    let words = [word(1, "Hello", 100, 100, 80, 18)]
    let old = eyeView(sight(oldJPEG, words: words))
    let new = eyeView(sight(newJPEG, words: words))
    #expect(!AgentEyes.changed(old, new))
    #expect(AgentEyes.difference(old, new) == "")
}

@Test func aWholeNewPageIsAChange() async {
    let oldJPEG = makeJPEG(background: 0.2)
    let newJPEG = makeJPEG(background: 0.9) { ctx in
        for y in stride(from: 0, to: 720, by: 80) {
            for x in stride(from: 0, to: 1280, by: 80) {
                if (x / 80 + y / 80) % 2 == 0 { fill(ctx, CGFloat(x), CGFloat(y), 80, 80, 0.05) }
            }
        }
    }
    let old = eyeView(sight(oldJPEG))
    let new = eyeView(sight(newJPEG))
    #expect(AgentEyes.changed(old, new))
    let hand = makeStepHand(pc: HandPC(), HandSource([new]), changed: { AgentEyes.changed($0, $1) })
    let result = await hand.did("Clicked.", before: old, view: new)
    #expect(result.changed)
    #expect(!result.say.contains("Nothing changed"))
}

@Test func clickWithJitteredWordsAndSamePixelsSaysNothingChanged() async throws {
    let jpeg = makeJPEG { ctx in
        fill(ctx, 100, 100, 300, 160, 0.2)
    }
    let saved = mark(7, "button", "Save", CGRect(x: 0.2, y: 0.4, width: 0.1, height: 0.1))
    let oldWords = [
        word(1, "Music", 120, 110, 80, 18),
        word(2, "Quick", 120, 140, 80, 18),
        word(3, "access", 120, 170, 100, 18),
    ]
    let newWords = [
        word(1, "Mlcic", 121, 110, 80, 18),
        word(2, "Ouick", 120, 141, 80, 18),
        word(3, "accecc", 120, 170, 100, 18),
    ]
    func handView(_ words: [Word]) -> AgentView {
        AgentView(jpeg: Data([1]), marks: [saved], window: nil, sight: sight(jpeg, words: words))
    }
    let pc = HandPC()
    let source = HandSource([handView(oldWords), handView(oldWords), handView(newWords)])
    let hand = makeStepHand(pc: pc, source, changed: AgentEyes.changed)
    let result = try await hand.perform(AgentStep(see: "the newest picture", point: 1, act: .click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(!result.changed)
    #expect(result.say == "Clicked 7, Save. Nothing has changed yet. The site may be slow: use wait and look before you click it again.")
    #expect(pc.acts == ["click 0.25,0.45 left x1"])
}

// MARK: - Typing proof

private final class HandPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ line: String) { lock.withLock { _acts.append(line) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.2f,%.2f left x%d", point.x, point.y, count))
    }
    func hover(_ point: CGPoint) async throws { note("hover") }
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws { note("drag") }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws { note("scroll") }
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class HandSource: @unchecked Sendable {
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

private func makeStepHand(pc: HandPC, _ source: HandSource, changed: @escaping @Sendable (AgentView, AgentView) -> Bool) -> AgentHand {
    var timings = AgentHand.Timings()
    timings.settleFirst = 0.005
    timings.settleAgain = 0.005
    timings.settleAll = 0.02
    timings.settlePoll = 0.004
    timings.hover = 0.001
    timings.repeatKey = 0.001
    return AgentHand(
        pc: pc, helper: nil,
        on: { _ in }, approve: { _, _ in true },
        lookAt: { _, _ in source.next() },
        changed: changed,
        now: { Date() },
        timings: timings
    )
}

private func handView(marks: [AgentMark] = [], words: [Word] = [], window: String? = nil,
                      controls: [Control] = [], jpeg: String = "a") -> AgentView {
    var seen = Sight(jpeg: Data(jpeg.utf8), size: stepScreen, words: words, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private let fieldBox = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.08)

private func visibleChanged(_ old: AgentView, _ new: AgentView) -> Bool {
    old.sight.words.map(\.text) != new.sight.words.map(\.text)
        || old.window != new.window
        || old.marks.map(\.name) != new.marks.map(\.name)
        || old.sight.controls?.all.map(\.name) != new.sight.controls?.all.map(\.name)
}

@Test func typedTextSeenOnTheScreen() async throws {
    let field = mark(1, "field", "Name", fieldBox)
    let initial = handView(marks: [field], window: "Untitled - Notepad")
    let focused = handView(marks: [field], window: "Untitled - Notepad")
    let shown = handView(marks: [field], words: [word(1, "Test", 300, 220, 60, 20)], window: "Untitled - Notepad", jpeg: "b")
    let pc = HandPC()
    let hand = makeStepHand(pc: pc, HandSource([initial, focused, shown, shown]), changed: visibleChanged)
    let result = try await hand.perform(AgentStep(see: "an empty Name field", point: 1, act: .type("Test", mark: 1, enter: false)))
    #expect(result.end == .did)
    #expect(result.changed)
    #expect(result.say.contains("I can read it on the screen."))
    #expect(pc.acts.contains("type Test"))
}

@Test func typedTextProvenByTheHelpersFieldValue() async throws {
    let field = mark(1, "field", "Name", fieldBox)
    let initial = handView(marks: [field], window: "Untitled - Notepad")
    let focused = handView(marks: [field], window: "Untitled - Notepad")
    let control = Control(id: 1, kind: "edit", name: "Test", box: fieldBox)
    let shown = handView(marks: [field], window: "Untitled - Notepad", controls: [control], jpeg: "b")
    let hand = makeStepHand(pc: HandPC(), HandSource([initial, focused, shown, shown]), changed: visibleChanged)
    let result = try await hand.perform(AgentStep(see: "an empty Name field", point: 1, act: .type("Test", mark: 1, enter: false)))
    #expect(result.say.contains("I can read it on the screen."))
}

@Test func typedTextNotSeenIsStuck() async throws {
    let field = mark(1, "field", "Name", fieldBox)
    let initial = handView(marks: [field], window: "Untitled - Notepad")
    let focused = handView(marks: [field], window: "Untitled - Notepad")
    let pc = HandPC()
    let hand = makeStepHand(pc: pc, HandSource([initial, focused]), changed: visibleChanged)
    let result = try await hand.perform(AgentStep(see: "an empty Name field", point: 1, act: .type("Test", mark: 1, enter: false)))
    #expect(result.end == .did)
    #expect(!result.changed)
    #expect(result.say.contains("NOT SEEN: I can't find the text on the screen. Read the close-up: if it is not there, click into the field and type again."))
    #expect(pc.acts.contains("type Test"))
}

@Test func typedTextThenEnterWhenTheFieldMovesOnIsHiddenByNature() async throws {
    let field = mark(1, "field", "Name", fieldBox)
    let initial = handView(marks: [field], window: "Untitled - Notepad")
    let focused = handView(marks: [field], window: "Untitled - Notepad")
    let beforeEnter = handView(marks: [field], words: [word(1, "Test", 300, 220, 60, 20)], window: "Untitled - Notepad", jpeg: "b")
    let afterEnter = handView(words: [word(1, "Saved", 900, 500, 80, 20)], window: "*Test - Notepad", jpeg: "c")
    let pc = HandPC()
    let hand = makeStepHand(pc: pc, HandSource([initial, focused, beforeEnter, afterEnter, afterEnter]), changed: visibleChanged)
    let result = try await hand.perform(AgentStep(see: "an empty Name field", point: 1, act: .type("Test", mark: 1, enter: true)))
    #expect(result.end == .did)
    #expect(result.say.contains("The window moved on after Enter."))
    #expect(pc.acts.contains("type Test") && pc.acts.contains("press enter"))
}

// MARK: - The act declaration and rules

@Test func actAsksForTheNewestPictureAndWorkedLeniently() throws {
    func step(_ arguments: [String: String]) throws -> AgentStep {
        guard case .act(let step) = try AgentTalk.read("act", arguments) else {
            throw PilotError.brain("not an act")
        }
        return step
    }
    #expect(try step(["see": "the screen", "do": "wait"]).worked == .unknown)
    for text in ["yes", "true", "Ja", "YES", "1"] {
        #expect(try step(["see": "the screen", "do": "wait", "worked": text]).worked == .yes, "\(text)")
    }
    for text in ["no", "false", "nein", "No", "0"] {
        #expect(try step(["see": "the screen", "do": "wait", "worked": text]).worked == .no, "\(text)")
    }
    #expect(try step(["see": "the screen", "do": "wait", "worked": "first"]).worked == .unknown)
    #expect(try step(["see": "the screen", "do": "wait", "worked": "maybe"]).worked == .unknown)

    let tools = AgentTalk.tools(web: false, handOver: false)
    let actTool = try #require(tools.first { $0.name == "act" })
    let descriptions = Dictionary(uniqueKeysWithValues: actTool.parameters.map { ($0.name, $0.description) })
    #expect(descriptions["see"] == "What the NEWEST picture really shows at the place you need: quote the words you read there. Never what you expect or plan.")
    #expect(descriptions["worked"] == "yes, no or first: did the LAST step do what you wanted, judged only by the newest picture?")
    #expect(actTool.optional.contains("worked") == false)
    let shape = try #require(actTool.shapes["worked"])
    let json = try #require((try JSONSerialization.jsonObject(with: Data(shape.utf8))) as? [String: Any])
    #expect(json["enum"] as? [String] == ["yes", "no", "first"])

    let rules = AgentTalk.instructions(for: Tongue(languages: ["en"], region: "US"), web: false, handOver: false)
    #expect(rules.contains("after every step look at the newest picture before anything else"))
    #expect(rules.contains("`worked`"))
    #expect(rules.contains("trust the picture over your plan and over what you said"))
    let first = try #require(rules.range(of: "1. LOOK first"))
    let plan = try #require(rules.range(of: "2. PLAN"))
    #expect(first.lowerBound < plan.lowerBound)
}

// MARK: - AgentDesk guards

@MainActor private func startDesk(_ box: DeskBox, todo: [String] = ["Write"]) async throws -> AgentDesk {
    let desk = makeDesk(box)
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: "Write", todo: todo))
    try await until { box.sent.count == 1 }
    return desk
}

private func acted(_ point: Int, _ act: AgentDo, _ worked: AgentWorked = .unknown) -> AgentCall {
    .act(AgentStep(see: "the newest picture", point: point, act: act, worked: worked))
}

@Test @MainActor func identicalThirdClickThatChangedNothingIsRefused() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Click Save"])
    box.actReply = { _ in AgentReply(text: "Clicked.", jpeg: Data([4]), stuck: true) }
    let click = AgentDo.click(mark: 5, double: false, right: false)
    deskSend(desk, box, "a1", acted(1, click, .unknown))
    try await until { box.sent.count == 2 }
    deskSend(desk, box, "a2", acted(1, click, .yes))
    try await until { box.sent.count == 3 }
    deskSend(desk, box, "a3", acted(1, click, .yes))
    try await until { box.sent.count == 4 }
    #expect(box.acts.count == 2)
    #expect(box.sent[3].result.contains("same step again") && box.sent[3].result.contains("another way"))
    #expect(box.sent[3].picture != nil)
}

@Test @MainActor func tenArrowPressesWhileThePictureChangesStayAllowed() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Move the selection"])
    box.actReply = { _ in AgentReply(text: "Pressed Right. New words on the screen: \"Item\".", jpeg: Data([7])) }
    let right = AgentDo.press(KeyPress("right")!, times: 1)
    for i in 0..<10 {
        deskSend(desk, box, "a\(i)", acted(1, right, .yes))
        try await until { box.sent.count == 2 + i }
    }
    #expect(box.acts.count == 10)
    #expect(box.sent.allSatisfy { !$0.result.contains("same step again") && !$0.result.contains("did not work twice") })
}

@Test @MainActor func workedNoRefusesTheSameStepAndKeepsThePointWorking() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Type the name", "Click OK"])
    let type = AgentDo.type("Test", mark: nil, enter: false)
    deskSend(desk, box, "a1", acted(1, type, .unknown))
    try await until { box.sent.count == 2 }
    deskSend(desk, box, "a2", acted(1, type, .no))
    try await until { box.sent.count == 3 }
    #expect(box.acts.count == 1)
    #expect(box.sent[2].result.hasPrefix("You said it did not work, and this is the same step again. Do it another way: "))
    #expect(desk.job?.todo.map(\.state) == [.working, .open])
    // A later point may go on, but the failed point stays working and the list says so.
    deskSend(desk, box, "a3", acted(2, .click(mark: 2, double: false, right: false), .unknown))
    try await until { box.sent.count == 4 }
    #expect(box.acts.count == 2)
    #expect(desk.job?.todo.map(\.state) == [.working, .working])
    #expect(box.sent[3].result.contains("1 working now: Type the name"))
    #expect(box.sent[3].result.contains("2 working now: Click OK"))
}

@Test @MainActor func nothingChangedLeavesThePointWorkingAndNotDone() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Type the note", "Click Save"])
    box.actReply = { _ in AgentReply(text: "Typed \"Test\" in 1, Name. NOT SEEN: the text is not on the screen. Look at the close-up. Nothing changed on the screen.", jpeg: Data([4]), stuck: true) }
    deskSend(desk, box, "a1", acted(1, .type("Test", mark: 1, enter: false), .unknown))
    try await until { box.sent.count == 2 }
    box.actReply = { _ in AgentReply(text: "Clicked.", jpeg: Data([5])) }
    deskSend(desk, box, "a2", acted(2, .click(mark: 3, double: false, right: false), .unknown))
    try await until { box.sent.count == 3 }
    #expect(desk.job?.todo.map(\.state) == [.working, .working])
    #expect(box.sent[2].result.contains("1 working now: Type the note"))
}

@Test @MainActor func finishDoneIsRefusedOnceAfterANotSeenStepWithTheNewestPicture() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Type Test"])
    box.actReply = { _ in
        AgentReply(text: "Typed \"Test\" in 1, Name. NOT SEEN: the text is not on the screen. The step has probably failed. Look at the close-up, click into the field, then type again. Nothing changed on the screen.", jpeg: Data([9]), stuck: true)
    }
    deskSend(desk, box, "a", acted(1, .type("Test", mark: 1, enter: false), .unknown))
    try await until { box.sent.count == 2 }
    let finish = AgentCall.finish(done: true, proof: "It is on the screen.", say: "Done.", checks: ["Test is typed"])
    deskSend(desk, box, "f1", finish)
    try await until { box.sent.count == 3 }
    #expect(box.sent[2].result.hasPrefix("Not finished: the last step did not show the typed text on the screen."))
    #expect(box.sent[2].result.contains("Point 1 (Type Test)") && box.sent[2].result.hasSuffix("Do not tell the owner it is done."))
    #expect(box.sent[2].picture == Data([9]))
    #expect(box.finishes.isEmpty && desk.job != nil)
    deskSend(desk, box, "f2", finish)
    try await until { box.sent.count == 4 }
    #expect(box.sent[3].result.hasPrefix("Not finished: the last step did not show the typed text on the screen."))
    #expect(box.finishes.isEmpty && desk.job != nil)
    deskSend(desk, box, "f3", finish)
    try await until { box.sent.count == 5 }
    #expect(box.sent[4].result.hasPrefix("Closed, but the app could not confirm: point 1 (Type Test)."))
    #expect(box.finishes.count == 1 && box.finishes[0].done == false && desk.job == nil)
}

@Test @MainActor func aLostLineBreakKeepsThePointOpen() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Type the months"])
    box.actReply = { _ in
        AgentReply(text: "Typed 86 characters. NOT RIGHT: the line break between \"January\" and \"February\" is missing. Put only that right.", jpeg: Data([9]))
    }
    deskSend(desk, box, "a", acted(1, .type("January\nFebruary", mark: nil, enter: false), .unknown))
    try await until { box.sent.count == 2 }
    deskSend(desk, box, "f1", AgentCall.finish(done: true, proof: "All months are there.", say: "Done.", checks: ["The months are typed"]))
    try await until { box.sent.count == 3 }
    #expect(box.sent[2].result.hasPrefix("Not finished: the last step typed the text with a line break missing."), "\(box.sent[2].result.prefix(120))")
    #expect(box.finishes.isEmpty && desk.job != nil)
}

@Test @MainActor func finishDoneIsRefusedOnceAfterWorkedNo() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Type Test"])
    let type = AgentDo.type("Test", mark: nil, enter: false)
    box.actReply = { _ in AgentReply(text: "Typed.", jpeg: Data([6])) }
    deskSend(desk, box, "a1", acted(1, type, .unknown))
    try await until { box.sent.count == 2 }
    deskSend(desk, box, "a2", acted(1, type, .no))
    try await until { box.sent.count == 3 }
    #expect(box.sent[2].result.contains("You said it did not work"))
    let finish = AgentCall.finish(done: true, proof: "It is on the screen.", say: "Done.", checks: ["Test is typed"])
    deskSend(desk, box, "f1", finish)
    try await until { box.sent.count == 4 }
    #expect(box.sent[3].result.hasPrefix("Not finished: the last step changed nothing on the screen."))
    #expect(box.sent[3].result.contains("Point 1 (Type Test)") && box.sent[3].result.hasSuffix("Do not tell the owner it is done."))
    #expect(box.sent[3].picture == Data([6]))
    #expect(box.finishes.isEmpty && desk.job != nil)
    deskSend(desk, box, "f2", finish)
    try await until { box.sent.count == 5 }
    #expect(box.sent[4].result.hasPrefix("Not finished: the last step changed nothing on the screen."))
    #expect(box.finishes.isEmpty && desk.job != nil)
    deskSend(desk, box, "f3", finish)
    try await until { box.sent.count == 6 }
    #expect(box.sent[5].result.hasPrefix("Closed, but the app could not confirm: point 1 (Type Test)."))
    #expect(box.finishes.count == 1 && box.finishes[0].done == false && desk.job == nil)
}


@Test func aLongTextIsProvenByMostOfItsLastWords() {
    let text = AgentHand.words("The garden was quiet that evening and nobody noticed the small lantern by the old gate")
    let lastPart = ["quiet that evenlng and nobody", "noticed the smail lantem by the old gate"]
    #expect(AgentHand.contains(text, in: lastPart))
    #expect(!AgentHand.contains(text, in: ["File Edit View", "the and by"]))
    #expect(!AgentHand.contains(["test"], in: ["txt"]))
}

@Test func aLoneSignIsNotCalledMissing() async throws {
    let field = mark(1, "field", "Name", fieldBox)
    let view = handView(marks: [field], window: "Untitled - Notepad")
    let hand = makeStepHand(pc: HandPC(), HandSource([view, view]), changed: visibleChanged)
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .type("+", mark: 1, enter: false)))
    #expect(!result.say.contains("NOT SEEN"))
    #expect(result.say.contains("I can't check this text by reading."))
}

@Test @MainActor func scrollingOnIsAllowedWhenItIsNotThereYet() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Find the button"])
    box.actReply = { _ in AgentReply(text: "Scrolled down.", jpeg: Data([7])) }
    for i in 0..<7 {
        deskSend(desk, box, "a\(i)", acted(1, .scroll(down: true, pages: 1, mark: nil), .no))
        try await until { box.sent.count == 2 + i }
    }
    #expect(box.acts.count == 7)
}

@Test @MainActor func herOwnLookSettlesATextTheAppCouldNotRead() async throws {
    let box = DeskBox(), desk = try await startDesk(box, todo: ["Type the name", "Click OK"])
    box.actReply = { _ in AgentReply(text: "Typed. NOT SEEN: I can't find the text on the screen.", jpeg: Data([4])) }
    deskSend(desk, box, "a1", acted(1, .type("Test", mark: 1, enter: false), .unknown))
    try await until { box.sent.count == 2 }
    box.actReply = { _ in AgentReply(text: "Clicked.", jpeg: Data([5])) }
    deskSend(desk, box, "a2", acted(2, .click(mark: 3, double: false, right: false), .yes))
    try await until { box.sent.count == 3 }
    #expect(desk.job?.todo.map(\.state) == [.done, .working])
}
