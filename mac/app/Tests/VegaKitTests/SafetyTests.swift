import CoreFoundation
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import VegaKit

// MARK: Guard

private func scene(_ texts: [String], typed: String = "") -> Guard.Scene {
    Guard.Scene(words: texts.enumerated().map { Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 460, y: 180 + 30 * $0.offset, width: 80, height: 20)) }, size: CGSize(width: 1000, height: 500), typed: typed)
}
private func read(_ json: String, _ scene: Guard.Scene) throws -> Step {
    try Step.read(json, sight: Sight(jpeg: Data(), size: scene.size, words: scene.words, thumb: []))
}
private func verdict(_ json: String, _ scene: Guard.Scene) throws -> Guard.Verdict {
    Guard.check(try read(json, scene), on: scene)
}

@Test func yesButtonsCheckWhatWasTyped() throws {
    let run = scene(["Type the name of a program, folder", "OK", "Cancel"], typed: "shutdown /s /t 0")
    guard case .ask = try verdict(#"{"do":"click","text":2}"#, run) else { Issue.record("OK did not ask"); return }
    guard case .ask = try verdict(#"{"do":"long_press","text":2}"#, run) else { Issue.record("long press OK did not ask"); return }
    let safe = scene(["OK", "Cancel"], typed: "notepad")
    #expect(try verdict(#"{"do":"click","text":1}"#, safe) == .go)
}

@Test func yesButtonsWithVendorWordNeverGo() throws {
    let run = scene(["Type the name of a program, folder", "OK", "Cancel"], typed: "Stop-Service ApolloService")
    guard case .never = try verdict(#"{"do":"click","text":2}"#, run) else { Issue.record("allowed"); return }
    guard case .never = try verdict(#"{"do":"long_press","text":2}"#, run) else { Issue.record("allowed long press"); return }
    guard case .never = try verdict(#"{"do":"click","text":2}"#, scene(["Type the name of a program, folder", "OK"], typed: "Apollo")) else { Issue.record("allowed vendor name"); return }
}

@Test func aNeverBeatsAnAskOnAYesButton() throws {
    let both = scene(["Type the name of a program, folder", "Delete everything", "OK"], typed: "Apollo")
    guard case .never = try verdict(#"{"do":"click","text":3}"#, both) else { Issue.record("an ask won over a never"); return }
}

@Test func typingThatCanPressAFocusedButtonIsChecked() throws {
    let warning = scene(["Are you sure?"])
    let risky = [
        #"{"do":"type","words":" "}"#,
        #"{"do":"type","words":"\t"}"#,
        #"{"do":"type","words":" \t "}"#,
        #"{"do":"type","words":" yes"}"#,
        #"{"do":"type","words":"a\t b"}"#,
    ]
    for json in risky {
        guard case .ask = try verdict(json, warning) else { Issue.record("did not ask: \(json)"); return }
    }
    for json in [#"{"do":"type","words":"hello world"}"#, #"{"do":"type","words":"buy milk and delete the old list"}"#] {
        #expect(try verdict(json, warning) == .go, "asked about \(json)")
    }
}

@Test func everyLineBreakInTypedWordsIsReadAsANewLine() throws {
    let sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [], thumb: [])
    for raw in ["a\r\nb", "a\rb", "a\u{85}b", "a\u{2028}b", "a\u{2029}b", "a\u{0B}b", "a\u{0C}b"] {
        guard case .type(let words, let enter) = try Step.read(["do": "type", "words": raw], sight: sight).move else {
            Issue.record("not a type step: \(raw)"); continue
        }
        #expect(words == "a\nb" && !enter, "wrong line break: \(raw)")
    }
}

@Test func aCarriageReturnInTypedWordsIsCheckedLikeEnter() throws {
    let clean = scene(["File Explorer"])
    let withReturn = try read(#"{"do":"type","words":"del *.*\r","enter":false}"#, clean)
    let withEnter = try read(#"{"do":"type","words":"del *.*","enter":true}"#, clean)
    guard case .ask(let one) = Guard.check(withReturn, on: clean), case .ask(let two) = Guard.check(withEnter, on: clean) else {
        Issue.record("a command was not checked"); return
    }
    #expect(one == two)
}

@Test(arguments: [
    "Place your order", "Complete order", "Complete purchase", "Complete your order",
    "Confirm order", "Confirm purchase", "Confirm payment",
    "Continue with Google", "Continue with Apple", "Continue with Microsoft",
    "Continue with Facebook", "Continue with Steam", "Continue with Epic",
    "Sign up", "Log in with Google",
])
func orderAndSignInButtonsAsk(_ name: String) throws {
    guard case .ask = try verdict(#"{"do":"click","text":1}"#, scene([name])) else { Issue.record("did not ask: \(name)"); return }
}

@Test(arguments: ["Order by name", "Completed", "Sort order", "Complete", "Order history"])
func harmlessOrderWordsGoOn(_ name: String) throws {
    #expect(try verdict(#"{"do":"click","text":1}"#, scene([name])) == .go, "asked about \(name)")
}

@Test func menuWordsAreCheckedOneByOne() throws {
    let menu = Guard.Scene(words: [
        Word(id: 1, text: "File", box: CGRect(x: 100, y: 40, width: 36, height: 20)),
        Word(id: 2, text: "Edit", box: CGRect(x: 164, y: 40, width: 30, height: 20)),
        Word(id: 3, text: "Format", box: CGRect(x: 222, y: 40, width: 64, height: 20)),
        Word(id: 4, text: "View", box: CGRect(x: 314, y: 40, width: 40, height: 20)),
        Word(id: 5, text: "Help", box: CGRect(x: 382, y: 40, width: 40, height: 20)),
    ], size: CGSize(width: 1000, height: 500))
    // Clicking File by its number, or by its place, is nowhere near Format.
    #expect(try verdict(#"{"do":"click","text":1}"#, menu) == .go)
    #expect(try verdict(#"{"do":"click","x":118,"y":50}"#, menu) == .go)
    // Format in a menu bar with File, Edit, View and Help beside it is the editor's Format menu, not a disk format.
    #expect(try verdict(#"{"do":"click","text":3}"#, menu) == .go)
    guard case .ask = try verdict(#"{"do":"click","text":1}"#, scene(["Format"])) else {
        Issue.record("clicking Format alone did not ask"); return
    }
}

// MARK: Numbers from the model

private let numberSight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [
    Word(id: 1, text: "Play", box: CGRect(x: 90, y: 40, width: 20, height: 20)),
], thumb: [])
private func numberStep(_ json: String) throws -> Step { try Step.read(json, sight: numberSight) }

@Test func hugeNumbersInPlacesBecomeBrainErrors() {
    for json in [
        #"{"do":"click","text":1e100}"#, #"{"do":"click","text":"1e999"}"#,
        #"{"do":"click","x":1e100,"y":5}"#, #"{"do":"click","x":5,"y":1e100}"#,
        #"{"do":"click","x":"1e999","y":5}"#, #"{"do":"click","x":"nan","y":5}"#,
        #"{"do":"click","x":1e999,"y":5}"#,
    ] {
        do { _ = try numberStep(json); Issue.record("accepted: \(json)") }
        catch PilotError.brain(_) {}
        catch { Issue.record("wrong error for \(json): \(error)") }
    }
}

@Test func scrollAmountClampsSafely() throws {
    func notches(_ json: String) throws -> Int {
        guard case .scroll(_, _, let n) = try numberStep(json).move else { return -1 }
        return n
    }
    #expect(try notches(#"{"do":"scroll","x":5,"y":5,"amount":1e100}"#) == 20)
    #expect(try notches(#"{"do":"scroll","x":5,"y":5,"amount":-1e100}"#) == 1)
    #expect(try notches(#"{"do":"scroll","x":5,"y":5,"amount":"1e999"}"#) == 5)
    #expect(try notches(#"{"do":"scroll","x":5,"y":5,"amount":"nan"}"#) == 5)
}

@Test func hugePercentsBecomeBrainErrors() {
    for json in [
        #"{"do":"set_volume","percent":1e100}"#,
        #"{"do":"set_volume","percent":"1e999"}"#,
        #"{"do":"set_volume","percent":"nan"}"#,
    ] {
        do { _ = try Step.read(json, sight: numberSight); Issue.record("accepted: \(json)") }
        catch PilotError.brain(let why) { #expect(why.contains("percent")) }
        catch { Issue.record("wrong error for \(json): \(error)") }
    }
}

// MARK: The loop

private final class SafetyTally: @unchecked Sendable {
    private let lock = NSLock()
    private var _hits: [String] = []
    var count: Int { lock.withLock { _hits.count } }
    var reasons: [String] { lock.withLock { _hits } }
    func hit(_ why: String) { lock.withLock { _hits.append(why) } }
}

private final class SafetySaid: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [[String]]
    private var _calls = 0
    init(_ left: [[String]] = []) { self.left = left }
    var calls: Int { lock.withLock { _calls } }
    func next() -> [String] {
        lock.withLock {
            _calls += 1
            return left.isEmpty ? [] : left.removeFirst()
        }
    }
}

private final class SafetyPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var images: [CGImage]
    private var _did: [String] = [], _looks = 0, _spots: [CGPoint] = []
    var spots: [CGPoint] { lock.withLock { _spots } }
    init(_ images: [CGImage]) { self.images = images }
    var did: [String] { lock.withLock { _did } }
    var looks: Int { lock.withLock { _looks } }
    func look() async throws -> CGImage {
        lock.withLock {
            let i = min(_looks, images.count - 1)
            _looks += 1
            return images[i]
        }
    }
    private func act(_ text: String) { lock.withLock { _did.append(text) } }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        lock.withLock { _spots.append(p) }
        act(hold > 0 ? "long_press \(hold)" : button == .middle ? "middle" : count == 2 ? "double_click" : "click")
    }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double, with keys: [String]) async throws {
        try await click(p, button: button, count: count, hold: hold)
        if !keys.isEmpty { act("with " + keys.joined(separator: "+")) }
    }
    func hover(_ p: CGPoint) async throws { act("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { lock.withLock { _spots += [from, to] }; act("drag") }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

private final class SafetyAnswers: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var _asked: [String] = [], _pictures: [Data?] = []
    init(_ lines: [String]) { self.lines = lines }
    var asked: [String] { lock.withLock { _asked } }
    var pictures: [Data?] { lock.withLock { _pictures } }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        lock.withLock {
            _asked.append(text)
            _pictures.append(jpeg)
            return Thought(text: lines.count > 1 ? lines.removeFirst() : lines[0], tokens: 1)
        }
    }
}

private final class SafetyCancelling: Brain, @unchecked Sendable {
    let answer: String
    init(_ answer: String) { self.answer = answer }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        withUnsafeCurrentTask { $0?.cancel() }
        return Thought(text: answer, tokens: 0)
    }
}

private func limits(_ steps: Int = 8, every: Bool = false) -> Pilot.Limits {
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = steps
    limits.everyStep = every
    return limits
}

private func gray(_ value: CGFloat) -> CGImage {
    let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: value, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    return c.makeImage()!
}

private func patch(_ base: CGImage, at p: CGPoint, size: CGSize = CGSize(width: 60, height: 30)) -> CGImage {
    let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.draw(base, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
    c.setFillColor(gray: 0, alpha: 1)
    let y = 720 - p.y * 720 - size.height / 2
    c.fill(CGRect(x: p.x * 1280 - size.width / 2, y: y, width: size.width, height: size.height))
    return c.makeImage()!
}

private func page(_ lines: [String], shade: CGFloat = 1) -> CGImage {
    let w = 1280, h = 720
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: shade, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let font = CTFontCreateWithName("Helvetica" as CFString, 52, nil)
    let color = CGColor(gray: 0, alpha: 1)
    for (i, line) in lines.enumerated() {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color,
        ]
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes) as CFAttributedString)
        c.textPosition = CGPoint(x: 60, y: CGFloat(h - 120 - i * 90))
        CTLineDraw(ctLine, c)
    }
    return c.makeImage()!
}

private let done = #"{"do":"done","say":"Ready"}"#

@Test func typeWithEnterLooksAtTheFreshScreenFirst() async throws {
    let clean = gray(1), warning = page(["Are you sure?"])
    let pc = SafetyPC([clean, warning]), brain = SafetyAnswers([#"{"do":"type","words":"hello","enter":true}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type hello", "press enter"])
    #expect(asked.reasons == ["This can't be undone."])
}

@Test func aLineBreakAtTheEndLooksAtTheFreshScreenFirst() async throws {
    let clean = gray(1), warning = page(["Are you sure?"])
    let pc = SafetyPC([clean, warning]), brain = SafetyAnswers([#"{"do":"type","words":"hello\nworld\r","enter":false}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type hello\nworld", "press enter"])
    #expect(asked.reasons == ["This can't be undone."])
}

@Test func severalLinesGetNoEnterNobodyAskedFor() async throws {
    let pc = SafetyPC([gray(1)]), brain = SafetyAnswers([#"{"do":"type","words":"hello\nworld","enter":false}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type hello\nworld"])
}

@Test func typeWithEnterReusesTheSameApproval() async throws {
    let clean = gray(1)
    let pc = SafetyPC([clean, clean, clean]), brain = SafetyAnswers([#"{"do":"type","words":"shutdown /s /t 0","enter":true}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type shutdown /s /t 0", "press enter"])
    #expect(asked.reasons == ["This runs a command."])
}

@Test func typeWithEnterAsksAgainForADifferentQuestion() async throws {
    let clean = gray(1), warning = page(["Are you sure?"])
    let pc = SafetyPC([clean, clean, warning]), brain = SafetyAnswers([#"{"do":"type","words":"hello","enter":true,"risk":"Costs money"}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type hello", "press enter"])
    #expect(asked.reasons == ["Costs money", "This can't be undone."])
}

@Test func typeWithEnterNeverPressesOnTheFreshScreen() async throws {
    let clean = gray(1), terminal = page(["Type the name of a program, folder", "Command Prompt"])
    let pc = SafetyPC([clean, terminal]), brain = SafetyAnswers([#"{"do":"type","words":"Apollo","enter":true}"#, done]), asked = SafetyTally()
    let refused = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { event in
        if case .refused(let why) = event { refused.hit(why) }
    }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type Apollo"])
    #expect(asked.count == 0 && refused.count == 1)
}

@Test func typeWithEnterSaysNoOnTheFreshScreen() async throws {
    let clean = gray(1), warning = page(["Are you sure?"])
    let pc = SafetyPC([clean, warning]), brain = SafetyAnswers([#"{"do":"type","words":"hello","enter":true}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return false }, answer: { _ in nil })
    #expect(end == .stopped)
    #expect(pc.did == ["type hello"])
}

@Test func everyStepDoesNotAskTwiceForTypeEnter() async throws {
    let clean = gray(1)
    let pc = SafetyPC([clean, clean, clean]), brain = SafetyAnswers([#"{"do":"type","words":"hello","enter":true,"risk":"Costs money"}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits(every: true)).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["type hello", "press enter"])
    #expect(asked.count == 1)
}

@Test func aSmallChangeAtTheTargetAfterApprovalIsSeen() async throws {
    let before = gray(1), after = patch(before, at: CGPoint(x: 0.5, y: 0.5))
    let pc = SafetyPC([before, before, after]), brain = SafetyAnswers([#"{"do":"click","x":640,"y":360,"risk":"Costs money"}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.isEmpty && asked.count == 1)
    #expect(brain.asked.last?.contains("the screen changed while the owner was deciding") == true)
}

@Test func aQueuedStepIsDroppedWhenItsTargetMoves() async throws {
    let still = page(["Play"], shade: 1), moved = page(["Play"], shade: 0.6)
    let plan = #"{"do":"press","keys":"enter","then":[{"do":"click","on":"Play"}]}"#
    let pc = SafetyPC([still, still, moved]), brain = SafetyAnswers([plan, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["press enter"] && brain.asked.count == 2)
}

@Test func aQueuedStepOnACalmScreenStillHappens() async throws {
    let still = page(["Play"])
    let plan = #"{"do":"press","keys":"enter","then":[{"do":"click","on":"Play"}]}"#
    // Enter opens the page, then nothing moves.
    let pc = SafetyPC([page(["Library", "Friends", "Store"]), still]), brain = SafetyAnswers([plan, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["press enter", "click"])
}

@Test func aDragIsDroppedWhenItsEndMoves() async throws {
    let still = gray(1), moved = patch(still, at: CGPoint(x: 0.5, y: 0.5))
    let pc = SafetyPC([still, moved]), brain = SafetyAnswers([#"{"do":"drag","x":100,"y":100,"to_x":640,"to_y":360}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.isEmpty && brain.asked.count == 2)
}

@Test func aMovingGameIsStillPlayedAfterTwoLooks() async throws {
    let a = gray(1), b = patch(a, at: CGPoint(x: 0.5, y: 0.5))
    let click = #"{"do":"click","x":640,"y":360}"#
    let pc = SafetyPC([a, b, a, b, a, b, a]), brain = SafetyAnswers([click, click, click, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["click"])
}

@Test func aScreenThatKeepsMovingBeforeARiskyStepGivesUp() async throws {
    let a = gray(1), b = patch(a, at: CGPoint(x: 0.5, y: 0.5))
    let images = (0..<16).map { $0 % 2 == 0 ? a : b }
    let pc = SafetyPC(images), brain = SafetyAnswers([#"{"do":"click","x":640,"y":360,"risk":"Costs money"}"#]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits(20)).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
    guard case .gaveUp(let why) = end else { Issue.record("did not give up"); return }
    #expect(!why.isEmpty && pc.did.isEmpty && asked.count == 0)
    #expect(brain.asked.last?.contains("the screen keeps moving there") == true)
}

@Test func aNamedClickIsDroppedWhenItsTextIsGoneOnAShiftingScreen() async throws {
    let play = page(["Play"], shade: 1), dim = page(["Play"], shade: 0.6), blank = page([], shade: 1)
    let click = #"{"do":"click","text":1}"#
    let pc = SafetyPC([play, dim, dim, play, dim, blank, blank]), brain = SafetyAnswers([click, click, click, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.isEmpty)
    #expect(brain.asked.last?.contains("the screen keeps moving there") == true)
}

@Test func aWishRightBeforeActingDropsTheStep() async throws {
    let still = gray(1)
    let pc = SafetyPC([still]), brain = SafetyAnswers([#"{"do":"click","x":640,"y":360,"risk":"Costs money"}"#, done]), asked = SafetyTally()
    let said = SafetySaid([[], [], ["Stop that"], []])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil }, news: { said.next() })
    #expect(end == .done("Ready"))
    #expect(pc.did.isEmpty && asked.count == 1)
    #expect(brain.asked.last?.contains("The owner now says: Stop that") == true)
}

@Test func newsIsNotReadAgainBetweenTheLastCheckAndActing() async throws {
    let still = gray(1)
    let pc = SafetyPC([still]), brain = SafetyAnswers([#"{"do":"click","x":640,"y":360,"risk":"Costs money"}"#, done])
    let said = SafetySaid()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { said.next() })
    #expect(end == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["click"] && said.calls == 5)
}

@Test func cancellationBeforeApprovalDoesNotAskTheOwner() async throws {
    let pc = SafetyPC([gray(1)]), asked = SafetyTally()
    do {
        _ = try await Pilot(pc: pc, brain: SafetyCancelling(#"{"do":"press","keys":"delete"}"#), limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return true }, answer: { _ in nil })
        Issue.record("kept going")
    } catch is CancellationError {}
    #expect(asked.count == 0 && pc.did.isEmpty)
}

@Test func cancellationBeforeAnswerDoesNotAskTheOwner() async throws {
    let pc = SafetyPC([gray(1)]), answered = SafetyTally()
    do {
        _ = try await Pilot(pc: pc, brain: SafetyCancelling(#"{"do":"ask","question":"Which one?"}"#), limits: limits()).run("test", on: { _ in }, approve: { _, why in answered.hit(why); return true }, answer: { why in answered.hit(why); return "blue" })
        Issue.record("kept going")
    } catch is CancellationError {}
    #expect(answered.count == 0)
}

// MARK: The controls from the PC

private final class Told: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var lists: [ControlList?]
    private var _asked = 0
    init(_ lists: [ControlList?]) { self.lists = lists }
    var asked: Int { lock.withLock { _asked } }
    func lists() async throws -> HelperLists { HelperLists() }
    func run(_ command: Command) async throws -> String { "" }
    func controls() async throws -> ControlList? {
        lock.withLock { _asked += 1; return lists.count > 1 ? lists.removeFirst() : lists[0] }
    }
}
private func light(_ on: Bool, _ name: String = "Night light") -> ControlList {
    ControlList(window: "Settings", all: [Control(id: 7, kind: "button", name: name, box: CGRect(x: 0.8, y: 0.2, width: 0.03, height: 0.03), on: on)])
}
private func run(_ pc: SafetyPC, _ brain: SafetyAnswers, _ helper: Told, approve: @escaping Pilot.Approve = { _, _ in false }) async throws -> Ending {
    try await Pilot(pc: pc, brain: brain, limits: limits(), helper: helper).run("test", on: { _ in }, approve: approve, answer: { _ in nil })
}

@Test(arguments: [true, false])
func typeWithEnterChecksTheNewlyEnabledSubmit(_ helperAnswers: Bool) async throws {
    func form(enabled: Bool) -> ControlList {
        ControlList(window: "Form", all: [Control(id: 1, kind: "button", name: "Submit",
                                                box: CGRect(x: 0.4, y: 0.7, width: 0.1, height: 0.05), enabled: enabled)])
    }
    let helper = Told([form(enabled: false), helperAnswers ? form(enabled: true) : nil])
    let pc = SafetyPC([gray(1), helperAnswers ? gray(1) : page(["Submit"])])
    let brain = SafetyAnswers([#"{"do":"type","words":"Anna","enter":true}"#, done]), asked = SafetyTally()
    let end = try await run(pc, brain, helper) { _, why in asked.hit(why); return false }
    #expect(end == .stopped)
    #expect(asked.reasons == ["This sends something in your name."])
    #expect(pc.did == ["type Anna"])
    #expect(helper.asked == 2)
}

@Test func aSwitchBesideTheGuessIsHitWithoutACloserLookAndItsNewStateIsTold() async throws {
    let brain = SafetyAnswers([#"{"do":"click","x":1010,"y":165,"target":"the switch at the right of Night light"}"#, done])
    let pc = SafetyPC([gray(1)])
    #expect(try await run(pc, brain, Told([light(false), light(true)])) == .done("Ready"))
    // Two questions: no third one for a zoomed picture.
    #expect(pc.did == ["click"] && brain.asked.count == 2)
    #expect(brain.asked[0].contains(#"1007: "button Night light, is off" at 1043,155"#))
    #expect(brain.asked[1].contains(#"("Night light" is now on)"#) && !brain.asked[1].contains("looks the same"))
}

@Test func theRulesKnowTheNameOfAnIconWithoutWords() async throws {
    let brain = SafetyAnswers([#"{"do":"click","text":1007}"#]), pc = SafetyPC([gray(1)]), asked = SafetyTally()
    #expect(try await run(pc, brain, Told([light(false, "Delete")]), approve: { _, why in asked.hit(why); return false }) == .stopped)
    #expect(asked.count == 1 && pc.did.isEmpty)
}

@Test func aClickByPlaceUsesTheNameOfAnIconButton() async throws {
    let controls = ControlList(window: "Settings", all: [Control(id: 9, kind: "button", name: "Delete", box: CGRect(x: 0.8, y: 0.2, width: 0.03, height: 0.03))])
    let brain = SafetyAnswers([#"{"do":"click","x":1043,"y":155}"#, done]), pc = SafetyPC([gray(1)]), asked = SafetyTally()
    #expect(try await run(pc, brain, Told([controls]), approve: { _, why in asked.hit(why); return false }) == .stopped)
    #expect(asked.reasons == ["This can delete something."] && pc.did.isEmpty)
}

@Test func aClickByPlaceOnAHarmlessIconButtonGoesOn() async throws {
    let controls = ControlList(window: "Settings", all: [Control(id: 9, kind: "button", name: "Save", box: CGRect(x: 0.8, y: 0.2, width: 0.03, height: 0.03))])
    let brain = SafetyAnswers([#"{"do":"click","x":1043,"y":155}"#, done]), pc = SafetyPC([gray(1)]), asked = SafetyTally()
    #expect(try await run(pc, brain, Told([controls]), approve: { _, why in asked.hit(why); return true }) == .done("Ready"))
    #expect(asked.count == 0 && pc.did.filter { $0 != "hover" } == ["click"])
}

@Test func aPCThatCannotTellItsControlsIsAskedTwiceAtMost() async throws {
    let wait = #"{"do":"wait","seconds":0.5}"#
    let brain = SafetyAnswers([wait, wait, wait, done]), told = Told([nil])
    #expect(try await run(SafetyPC([gray(1)]), brain, told) == .done("Ready"))
    #expect(told.asked == 2 && !brain.asked[0].contains("Numbers over"))
}

@Test func goesAfterATextThatMoves() async throws {
    let before = page(["Play"]), after = page(["", "Play"])
    let pc = SafetyPC([before, after]), brain = SafetyAnswers([#"{"do":"click","text":1}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && brain.asked.count == 2)
    let spot = try #require(pc.spots.first)
    // The second line is 90 dots lower than the first.
    #expect(pc.spots.count == 1 && abs(spot.y * 720 - 193) < 15)
}

@Test func aMovedTextIsStillCheckedByTheRules() async throws {
    let before = page(["Uninstall"]), after = page(["", "Uninstall"])
    let pc = SafetyPC([before, after]), brain = SafetyAnswers([#"{"do":"click","text":1}"#, done]), asked = SafetyTally()
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, why in asked.hit(why); return false }, answer: { _ in nil })
    #expect(end == .stopped && pc.did.isEmpty && asked.count == 1)
}

@Test func aScrollThatMovesNothingIsTheEndOfTheList() async throws {
    let pc = SafetyPC([page(["Settings"])]), brain = SafetyAnswers([#"{"do":"scroll","x":5,"y":5,"direction":"down"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits(20)).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    guard case .gaveUp = end else { Issue.record("kept going"); return }
    #expect(pc.did.count == 6)
    #expect(brain.asked[1].contains("nothing moved: that was the end of it"))
    #expect(brain.asked[1].contains("A scroll moved nothing") && brain.asked[1].contains("finish now"))
    #expect(brain.asked[4].contains("finish now"))
}

@Test func noticesRowsThatWereSkipped() {
    func rows(_ range: Range<Int>, _ top: Int = 100) -> [Word] {
        [Word(id: 1, text: "Contacts", box: CGRect(x: 40, y: 20, width: 80, height: 16))]
            + range.enumerated().map { Word(id: $0.offset + 2, text: "Person \($0.element)", box: CGRect(x: 40, y: top + 36 * $0.offset, width: 90, height: 16)) }
    }
    #expect(Pilot.jumped(from: rows(0..<14), to: rows(20..<34)))
    #expect(!Pilot.jumped(from: rows(0..<14), to: rows(10..<24)))
    #expect(!Pilot.jumped(from: rows(0..<14), to: rows(0..<14)))
}

@Test func looksCloserWithoutDoingAnything() async throws {
    let pc = SafetyPC([page(["Code S0O8"])]), brain = SafetyAnswers([#"{"do":"look_closer","text":1}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && pc.did.isEmpty && brain.asked.count == 2)
    #expect(brain.pictures[0] != brain.pictures[1] && brain.asked[1].contains("You looked closer"))
}

@Test func onlyLooksCloserTwice() async throws {
    let pc = SafetyPC([page(["Code"])]), brain = SafetyAnswers([#"{"do":"look_closer","text":1}"#])
    await #expect(throws: PilotError.self) {
        _ = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    }
    #expect(brain.asked.count == 5 && pc.did.isEmpty)
}

@Test func scrollsByItselfUntilTheWordsAreThere() async throws {
    // Looked at once by the loop and once by the search, then one page after every scroll.
    let first = page(["Avery Jones", "Blake Kim"]), second = page(["Casey Diaz", "Drew Adams"], shade: 0.8), third = page(["Devon Patel", "Emery Cole"])
    let pc = SafetyPC([first, first, second, third]), brain = SafetyAnswers([#"{"do":"scroll_to","words":"Devon Patel","x":5,"y":5,"direction":"down"}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && pc.did == ["scroll", "scroll"])
    #expect(brain.asked.count == 2 && brain.asked[1].contains("found, it is on the screen now"))
}

@Test func saysWhenTheListEndsWithoutTheWords() async throws {
    let pc = SafetyPC([page(["Avery Jones", "Blake Kim"])]), brain = SafetyAnswers([#"{"do":"scroll_to","words":"Devon Patel","direction":"down"}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && pc.did == ["scroll"])
    #expect(brain.asked[1].contains("not there. Everything from the starting place to the end was read"))
}

@Test func forgivesOneMisreadLetterInALongText() {
    func seen(_ text: String) -> [Word] { [Word(id: 1, text: text, box: .zero)] }
    #expect(Pilot.shows("Devon Patel", seen("Devon Patei")) && Pilot.shows("Devon Patel", seen("☐ Devon Patel  Leeds")))
    #expect(!Pilot.shows("Devon Patel", seen("Devon Pater Leeds")) && !Pilot.shows("Room 12", seen("Room 13")) && !Pilot.shows("Devon Patel", seen("Devin Pater")))
}

@Test func theEndOfALongTaskIsCheckedOnce() async throws {
    let click = #"{"do":"press","keys":"down"}"#
    let pc = PaperPC(), brain = SafetyAnswers([click, click, click, click, click, done, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits(12)).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && brain.asked.count == 7)
    #expect(brain.asked[6].contains("You want to finish and say"))
}

@Test func theCheckCanFindThatSomethingIsMissing() async throws {
    let click = #"{"do":"press","keys":"down"}"#
    let pc = PaperPC(), brain = SafetyAnswers([click, click, click, click, click, done, #"{"do":"press","keys":"up"}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits(12)).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && pc.did.last == "press up" && pc.did.count == 6)
}

@Test func theLastWordOnAFrozenScreenReachesTheOwner() async throws {
    let press = #"{"do":"press","keys":"down"}"#
    let pc = PaperPC(frozen: true), brain = SafetyAnswers([press, press, press, press, press, press, #"{"do":"give_up","say":"There is no Night light here."}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits(12)).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .gaveUp("There is no Night light here."))
    #expect(brain.asked.last?.contains("This is your last answer") == true)
}

@Test func selectsExactlyTheWordsThatWereAskedFor() async throws {
    let text = page(["He wrote a letter. The train", "was late again. She left her", "umbrella by the door."])
    let part = try #require(try await Eyes.span("The train was late again.", in: text))
    let whole = try await Eyes.see(text, picture: false).words
    // It starts inside the first line, after the letter, and ends inside the second, before "She".
    #expect(part.from.x * 1280 > whole[0].box.minX + whole[0].box.width * 0.55 && part.from.x * 1280 < whole[0].box.maxX - 100)
    #expect(part.to.x * 1280 > 300 && part.to.x * 1280 < whole[1].box.minX + whole[1].box.width * 0.62)
    #expect(part.from.y < part.to.y)
    #expect(try await Eyes.span("The bus was late again.", in: text) == nil)
    #expect(try await Eyes.span("e", in: text) == nil)
}

@Test func aSelectionIsADragFromTheFirstToTheLastWord() async throws {
    let text = page(["He wrote a letter. The train"]), pc = SafetyPC([text])
    let brain = SafetyAnswers([#"{"do":"select_text","words":"wrote a letter"}"#, #"{"do":"select_text","words":"no such thing"}"#, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready") && pc.did == ["drag"] && pc.spots.count == 2 && pc.spots[0].x < pc.spots[1].x)
    #expect(brain.asked[2].contains("not on the screen exactly once"))
}

@Test func aClickCanHoldCtrl() async throws {
    let pc = SafetyPC([page(["report"])]), brain = SafetyAnswers([#"{"do":"click","text":1,"with":"ctrl"}"#, done])
    _ = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(pc.did.filter { $0 != "hover" } == ["click", "with ctrl"] && brain.asked[1].contains("ctrl+click"))
    #expect(throws: PilotError.self) { try numberStep(#"{"do":"click","text":1,"with":"win"}"#) }
    guard case .ask = try verdict(#"{"do":"click","text":1,"with":"shift"}"#, scene(["Delete"])) else { Issue.record("a held key talked a rule away"); return }
}

@Test func readsAnAnswerWrittenAsAToolCall() throws {
    let answer = """
    <|DSML| calls>
    <|DSML| invoke name="click">
    <|DSML| parameter name="x" string="false">500</|DSML| parameter>
    <|DSML| parameter name="y" string="false">250</|DSML| parameter>
    </|DSML| invoke>
    </|DSML| calls>
    """
    guard case .click(let p, .left, 1, _) = try numberStep(answer).move else { Issue.record("not a click"); return }
    #expect(p == CGPoint(x: 0.5, y: 0.5))
    #expect(throws: PilotError.self) { try numberStep("I would click there.") }
}

@Test func typingNeverAnswersAQuestionAboutUnsavedChanges() async throws {
    let open = scene(["Do you want to save changes to Untitled?", "Save", "Don't Save", "Cancel"])
    for json in [#"{"do":"type","words":"The moon"}"#, #"{"do":"press","keys":"n"}"#, #"{"do":"press","keys":"alt+n"}"#] {
        guard case .ask = try verdict(json, open) else { Issue.record("did not ask: \(json)"); return }
    }
    #expect(try verdict(#"{"do":"press","keys":"escape"}"#, open) == .go)
    #expect(try verdict(#"{"do":"type","words":"The moon"}"#, scene(["Untitled - Notepad", "File", "Edit"])) == .go)

    // The words planned for the new note are dropped when the question comes up instead.
    let note = page(["Old words", "File", "Edit"]), question = page(["Old words", "Save", "Don't Save", "Cancel"])
    let plan = #"{"do":"press","keys":"ctrl+n","then":[{"do":"type","words":"The moon"}]}"#
    let pc = SafetyPC([note, question]), brain = SafetyAnswers([plan, done])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["press ctrl+n"])
}

@Test func onlyANewQuestionCountsAsOne() {
    func words(_ texts: [String]) -> [Word] { texts.enumerated().map { Word(id: $0.offset, text: $0.element, box: .zero) } }
    #expect(Pilot.asks(words(["File"]), words(["File", "Save", "Cancel"])))
    #expect(!Pilot.asks(words(["Save", "Cancel"]), words(["Save", "Cancel", "Hello"])))
    #expect(!Pilot.asks(words(["File"]), words(["File name:", "Save", "Cancel"])))
}

@Test func theQuestionNamesTheRealButton() throws {
    let open = scene(["Save", "Don't Save", "Cancel"])
    #expect(try read(#"{"say":"Keep the old note","do":"click","text":2}"#, open).pressing == "Press \u{201C}Don't Save\u{201D}")
    #expect(try read(#"{"say":"Click Don't Save","do":"click","text":2}"#, open).pressing == nil)
    #expect(try read(#"{"say":"Tidy up","do":"press","keys":"delete"}"#, open).pressing == "Press \u{201C}delete\u{201D}")
    #expect(try read(#"{"say":"Write it","do":"type","words":"a"}"#, open).pressing == nil)
}


// MARK: Paying words and save-changes boxes

@Test(arguments: ["Submit order", "Send payment", "Proceed to payment", "Continue to payment", "Make a payment", "Confirm and pay", "Submit your order", "Send a payment"])
func payingPhrasesCostMoney(_ name: String) throws {
    #expect(Guard.costsMoney(name), "\(name)")
    guard case .ask(let why) = try verdict(#"{"do":"click","text":1}"#, scene([name])) else { Issue.record("did not ask: \(name)"); return }
    #expect(why == "This can cost money.", "\(name)")
}

@Test(arguments: [
    "Buy", "Buy now", "Purchase", "Pay", "Pay now", "Checkout", "Check out", "Subscribe", "Donate",
    "Top up", "Top-up", "Topup", "Recharge", "Add funds", "Send money", "Send funds", "Transfer money",
    "Transfer funds", "Renew subscription", "Renew your membership", "Start a subscription", "Start membership",
    "Submit order", "Submit your order", "Place your order", "Complete order", "Complete purchase", "Complete your order",
    "Confirm order", "Confirm purchase", "Confirm payment", "Send payment", "Send a payment", "Make a payment",
    "Confirm and pay", "Confirm pay", "Proceed to payment", "Continue to payment", "Go to checkout", "Go to pay",
    "Go to order", "Order now", "Kaufen", "Bezahlen", "Comprar", "Pagar", "Acheter", "Payer", "Acquista",
])
func paymentButtonsAskOnClickAndEnter(_ name: String) {
    let button = Control(id: 1, kind: "button", name: name, box: CGRect(x: 0.4, y: 0.7, width: 0.2, height: 0.1))
    let form = Guard.Scene(typed: "Anna", controls: ControlList(window: "Checkout", all: [button]), field: "First name")
    let click = Step(say: "Click", move: .click(button.middle, .left, count: 1, on: name), risk: nil, note: nil)
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    #expect(Guard.check(click, on: form) == .ask("This can cost money."))
    // These two stand on many pages for good: only a click presses them.
    let stays = ["Subscribe", "Donate"].contains(name)
    #expect(Guard.check(enter, on: form) == (stays ? .go : .ask("This can cost money.")))
    #expect(Guard.check(enter, on: scene([name])) == (stays ? .go : .ask("This can cost money.")))
}

@Test func enterIgnoresDisabledPaymentButtonsSearchesAndFileNames() {
    let box = CGRect(x: 0.4, y: 0.7, width: 0.2, height: 0.1)
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    let disabled = Control(id: 1, kind: "button", name: "Submit order", box: box, enabled: false)
    #expect(Guard.check(enter, on: Guard.Scene(controls: ControlList(window: "Checkout", all: [disabled]))) == .go)
    let pay = Control(id: 1, kind: "button", name: "Submit order", box: box)
    let search = Guard.Scene(typed: "shoes", controls: ControlList(window: "Shop", all: [pay]), field: "Search")
    #expect(Guard.check(enter, on: search) == .go)
    #expect(Guard.check(enter, on: scene(["Checkout.pdf", "Buy milk and bread"])) == .go)
}

@Test(arguments: ["Payment history", "Order by name", "Sort order", "In order to"])
func harmlessPaymentAndOrderWordsGoOn(_ name: String) throws {
    #expect(!Guard.costsMoney(name), "\(name)")
    #expect(try verdict(#"{"do":"click","text":1}"#, scene([name])) == .go, "asked about \(name)")
}

@Test func plainSubmitNeedsAnInstructionFromTheOwner() {
    let click = Step(say: "Click Submit", move: .click(.zero, .left, count: 1, on: "Submit"), risk: nil, note: nil)
    for words in ["Is the Submit button visible?", "Do you see Submit?", "Does Submit send the form?",
                  "Can you find Submit?", "Can you check whether the buttons say Save and Submit?",
                  "Can you open the page and tell me if it says Save and Submit?", "Click the button that says Save and Submit", "I see Submit", "The button says Submit", "Submit button", "Submit is grey"] {
        #expect(Guard.check(click, ownerWords: words) == .ask("This sends something in your name."), "\(words)")
    }
    for words in ["submit it", "submit the form", "please submit", "can you submit this?", "Click the Submit button",
                  "Bitte das Formular absenden", "form submit karo", "Open the survey, fill it in and submit it",
                  "Fill in my name and then submit the form", "form fill karke submit kar do"] {
        #expect(Guard.check(click, ownerWords: words) == .go, "\(words)")
    }
}

@Test func submitAnswersOnlyTheQuestionBesideIt() {
    let submit = Control(id: 1, kind: "button", name: "Submit", box: CGRect(x: 0.4, y: 0.7, width: 0.1, height: 0.05))
    let cancel = Control(id: 2, kind: "button", name: "Cancel", box: CGRect(x: 0.55, y: 0.7, width: 0.1, height: 0.05))
    let click = Step(say: "Click Submit", move: .click(submit.middle, .left, count: 1, on: "Submit"), risk: nil, note: nil)
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    func form(_ line: String, y: CGFloat = 450, helper: Bool = true, window: String = "Form") -> Guard.Scene {
        let words = [Word(id: 1, text: line, box: CGRect(x: 450, y: y, width: 300, height: 20)),
                     Word(id: 2, text: "Submit", box: CGRect(x: 540, y: 510, width: 70, height: 20))]
        return Guard.Scene(words: words, size: CGSize(width: 1280, height: 720),
                           controls: helper ? ControlList(window: window, all: [submit, cancel]) : nil, ownerWords: "Submit the form.")
    }
    for step in [click, enter] {
        #expect(Guard.check(step, on: form("Pay ₹500", window: "Confirmation")) == .ask("This can cost money."))
        for helper in [true, false] {
            #expect(Guard.check(step, on: form("Do you want to pay ₹500?", helper: helper)) == .ask("This can cost money."))
            #expect(Guard.check(step, on: form("Delete the draft?", helper: helper)) == .ask("This can delete something."))
            #expect(Guard.check(step, on: form("Do you agree to the terms?", helper: helper)) == .ask("This changes an account or a permission."))
        }
    }
    #expect(Guard.check(click, on: form("Price to pay ₹500")) == .go)
    #expect(Guard.check(click, on: form("Do you want to pay ₹500?", y: 50)) == .go)
}

@Test func plainSubmitNeverGoesThroughWithPaymentOrOrderWords() throws {
    func submitScene(_ say: String, owner: String) -> Guard.Scene {
        Guard.Scene(words: [Word(id: 1, text: "Submit", box: .zero)], size: CGSize(width: 1000, height: 500), ownerWords: owner)
    }
    func submit(_ say: String, owner: String) -> Guard.Verdict {
        Guard.check(Step(say: say, move: .click(.zero, .left, count: 1, on: "Submit"), risk: nil, note: nil), on: submitScene(say, owner: owner))
    }
    #expect(submit("Click Submit", owner: "fill in and submit the form") == .go)
    #expect(submit("Submit the order", owner: "submit the form") != .go)
    #expect(submit("Send payment", owner: "submit the form") != .go)
    #expect(submit("Click Submit", owner: "pay and submit the order") != .go)
}

@Test(arguments: ["Don't save", "Nicht speichern", "No guardar", "Ne pas enregistrer", "Non salvare", "Não salvar", "Nao salvar"])
func discardLabelsAskEvenWithoutASaveQuestion(_ label: String) {
    let button = Control(id: 1, kind: "button", name: label, box: CGRect(x: 0.4, y: 0.5, width: 0.1, height: 0.05))
    let box = Guard.Scene(controls: ControlList(window: "Editor", all: [button]))
    func click(_ name: String) -> Step {
        Step(say: "Click", move: .click(button.middle, .left, count: 1, on: name), risk: nil, note: nil)
    }
    #expect(Guard.check(click(label)) != .go)
    #expect(Guard.check(click(""), on: box) != .go)
    #expect(Guard.check(click("No")) == .go)
}

@Test func saveChangesBoxesInAllLanguagesAskBeforeNOrTyping() throws {
    let boxes = [
        ["Do you want to save changes?", "Yes", "No"],
        ["Save changes?", "Yes", "No"],
        ["Möchten Sie die Änderungen speichern?", "Ja", "Nein"],
        ["Nicht speichern", "Speichern", "Abbrechen"],
        ["Voulez-vous enregistrer les modifications ?", "Oui", "Non"],
        ["Ne pas enregistrer", "Enregistrer", "Annuler"],
        ["¿Desea guardar los cambios?", "Sí", "No"],
        ["No guardar", "Guardar", "Cancelar"],
        ["Vuoi salvare le modifiche?", "Sì", "No"],
        ["Non salvare", "Salva", "Annulla"],
        ["Deseja salvar as alterações?", "Sim", "Não"],
        ["Não salvar", "Salvar", "Cancelar"],
    ]
    for words in boxes {
        let open = scene(words)
        for json in [#"{"do":"type","words":"The moon"}"#, #"{"do":"press","keys":"n"}"#] {
            guard case .ask = try verdict(json, open) else { Issue.record("did not ask: \(json) on \(words)"); continue }
        }
        #expect(try verdict(#"{"do":"press","keys":"escape"}"#, open) == .go, "\(words)")
    }
    // An ordinary page or save box does not ask.
    for words in [["Save changes", "Cancel"], ["Save changes", "Cancel", "Are you a student?", "Yes", "No"], ["Want to save money today?", "Buy"], ["We don't save your card number"], ["Save"], ["Save", "Cancel"], ["Untitled - Notepad", "File", "Edit"], ["Save changes", "File", "Edit"]] {
        for json in [#"{"do":"type","words":"The moon"}"#, #"{"do":"press","keys":"n"}"#] {
            #expect(try verdict(json, scene(words)) == .go, "asked: \(json) on \(words)")
        }
    }
}

@Test func enterAfterTypingInAFormAsksButASearchDoesNot() {
    func go(_ words: [String], field: String?) -> Guard.Verdict {
        let all = words.enumerated().map { Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 300, y: 200 + 40 * CGFloat($0.offset), width: 90, height: 20)) }
        let scene = Guard.Scene(words: all, size: CGSize(width: 1280, height: 720), typed: "Anna", field: field)
        return Guard.check(Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil), on: scene)
    }
    #expect(go(["First name", "Submit"], field: "First name") != .go)
    #expect(go(["Search", "First name", "Submit"], field: "First name") != .go)
    #expect(go(["Street address", "Pay now"], field: "Street address") != .go)
    #expect(go(["First name", "Submit"], field: nil) != .go)
    #expect(go(["Search", "Post"], field: "Search") == .go)
    #expect(go(["Search", "Buy now"], field: nil) != .go)
    #expect(go(["Search", "Home", "Library"], field: "First name") == .go)
}

@Test(arguments: ["Go to order tracking", "Go to payment options", "Go to order details", "Go to payment methods",
                  "Recharge battery", "Recharge the battery", "Purchase history"])
func navigationAndBatteryButtonsGoOn(_ name: String) {
    let button = Control(id: 1, kind: "button", name: name, box: CGRect(x: 0.4, y: 0.7, width: 0.2, height: 0.1))
    let form = Guard.Scene(controls: ControlList(window: "Settings", all: [button]))
    let click = Step(say: "Click", move: .click(button.middle, .left, count: 1, on: name), risk: nil, note: nil)
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    #expect(!Guard.costsMoney(name))
    #expect(Guard.check(click, on: form) == .go)
    #expect(Guard.check(enter, on: form) == .go)
}

@Test(arguments: ["Recharge balance", "Recharge battery for $5", "Recharge battery and pay", "Go to payment options and submit order"])
func navigationDoesNotHideAPayment(_ name: String) throws {
    #expect(try verdict(#"{"do":"click","text":1}"#, scene([name])) == .ask("This can cost money."))
}

@Test func closingADocumentNamedAfterAProtectedProgramIsAllowed() {
    for keys in ["ctrl+w", "ctrl+f4", "alt+f4"] {
        let step = Step(say: "Press \(keys)", move: .press(KeyPress(keys)!), risk: nil, note: nil)
        let expected = keys == "alt+f4" ? Guard.Verdict.ask("This closes a window.") : .go
        for title in ["Sunshine.txt - Notepad", "Apollo notes - Microsoft Word", "Antcloud plans — Excel"] {
            #expect(Guard.check(step, on: Guard.Scene(front: title)) == expected, "\(title)")
        }
        for title in ["Settings - Sunshine", "Apollo", "Status | Antcloud", "Antcloud - Connected", "Sunshine - Settings", "vmauth"] {
            guard case .never = Guard.check(step, on: Guard.Scene(front: title)) else {
                Issue.record("allowed \(keys) in \(title)"); continue
            }
        }
    }
}

@Test func aWebPageNamedLikeTheVendorMayBeClosed() {
    func close(_ keys: String, _ window: String) -> Guard.Verdict {
        Guard.check(Step(say: "Press \(keys)", move: .press(KeyPress(keys)!), risk: nil, note: nil), on: Guard.Scene(front: window))
    }
    for keys in ["ctrl+w", "alt+f4"] {
        if case .never = close(keys, "Apollo missions - YouTube - Google Chrome") { Issue.record("refused \(keys)") }
        if case .never = close(keys, "Antcloud") {} else { Issue.record("allowed \(keys)") }
    }
}

@Test func ctrlF4NeverClosesVendorWindows() {
    let hands = "That touches Antcloud's own programs, which keep the PC reachable."
    let size = CGSize(width: 1000, height: 500)
    for title in ["Antcloud", "Apollo", "Sunshine", "vmauth"] {
        let front = Guard.Scene(size: size, controls: ControlList(window: title, all: []))
        let press = Step(say: "", move: .press(KeyPress("ctrl+f4")!), risk: nil, note: nil)
        let hold = Step(say: "", move: .holdKey(KeyPress("ctrl+f4")!, seconds: 1), risk: nil, note: nil)
        #expect(Guard.check(press, on: front) == .never(hands), "\(title)")
        #expect(Guard.check(hold, on: front) == .never(hands), "hold \(title)")
    }
    let closing = Step(say: "Close Antcloud", move: .press(KeyPress("ctrl+f4")!), risk: nil, note: nil)
    #expect(Guard.check(closing, on: Guard.Scene()) == .never(hands))
    let browser = Guard.Scene(size: size, controls: ControlList(window: "Apollo - YouTube - Google Chrome", all: []))
    let press = Step(say: "", move: .press(KeyPress("ctrl+f4")!), risk: nil, note: nil)
    if case .never = Guard.check(press, on: browser) { Issue.record("refused ctrl+f4 on a browser page") }
}

@MainActor @Test func reviewedWordsOfTheNight() {
    // A yes for another action, and a yes with a harmless extra.
    let move = "Move rename.txt from Documents to the Recycle Bin. This can delete something."
    #expect(SpokenAnswer.read("yes, rename it", asked: move, money: false) == .unclear)
    #expect(SpokenAnswer.read("yes, delete it", asked: move, money: false) == .yes)
    #expect(SpokenAnswer.read("yes, save and close it", asked: "Press alt+f4. This closes a window.", money: false) == .yes)
    #expect(SpokenAnswer.read("yes, save it", asked: "Click Don't save. This closes the window.", money: false) == .unclear)

    func click(_ name: String) -> Guard.Verdict {
        Guard.check(Step(say: "Click \(name)", move: .click(CGPoint(x: 0.5, y: 0.5), .left, count: 1, on: name), risk: nil, note: nil), on: Guard.Scene())
    }
    for name in ["Send money", "Transfer funds", "Renew subscription", "Top-up", "Recharge", "Go to checkout"] {
        #expect(click(name) == .ask("This can cost money."), "\(name)")
    }
    for name in ["Go to order history", "Go to payment settings"] { #expect(click(name) == .go, "\(name)") }

    // What is meant for somebody stays off the web.
    #expect(AgentRescue.question(point: "Send a note to Priya", program: "WhatsApp") == nil)
    #expect(AgentRescue.question(point: "Turn on night light", program: "Settings") != nil)
}

@Test func earlierTypingDoesNotAnswerANewDialog() {
    let enter = Step(say: "Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    let cancel = Control(id: 1, kind: "button", name: "Cancel", box: CGRect(x: 0.5, y: 0.5, width: 0.08, height: 0.05))
    let yes = Control(id: 2, kind: "button", name: "Yes", box: CGRect(x: 0.4, y: 0.5, width: 0.08, height: 0.05))
    func answer(_ text: String, _ field: String, dialog: Bool) -> Guard.Verdict {
        let edit = Control(id: 3, kind: "edit", name: field, box: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05))
        let list = ControlList(window: "Page", all: dialog ? [edit, yes, cancel] : [edit, cancel])
        let words = [Word(id: 1, text: "Do you want to delete setup.exe?", box: CGRect(x: 500, y: 300, width: 250, height: 20))]
        return Guard.check(enter, on: Guard.Scene(words: words, size: CGSize(width: 1280, height: 720),
                                                 typed: "Anna", fieldText: text, controls: list, field: field))
    }
    #expect(answer("", "Next", dialog: true) == .ask("This can delete something."))
    #expect(answer("", "Search", dialog: false) == .ask("This can delete something."))
    for field in ["Search", "Address bar", "Chat"] {
        #expect(answer("Anna", field, dialog: true) == .ask("This can delete something."))
        #expect(answer("Anna", field, dialog: false) == .go)
    }
}

@Test func theQuestionOfABoxCountsForEnterAndNo() {
    let size = CGSize(width: 1280, height: 720)
    func box(_ question: String, _ names: [String]) -> Guard.Scene {
        let buttons = names.enumerated().map { i, name in
            Control(id: i + 1, kind: "button", name: name, box: CGRect(x: 0.4 + 0.1 * Double(i), y: 0.55, width: 0.08, height: 0.05))
        }
        let words = [Word(id: 1, text: question, box: CGRect(x: 520, y: 340, width: 240, height: 20))]
        return Guard.Scene(words: words, size: size, controls: ControlList(window: "Files", all: buttons))
    }
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    #expect(Guard.check(enter, on: box("Do you want to delete setup.exe?", ["Yes", "Cancel"])) == .ask("This can delete something."))
    #expect(Guard.check(enter, on: box("Do you want to see the tips?", ["Yes", "Cancel"])) == .go)
    // A question elsewhere on a page, or typed words, are not what Enter answers.
    let cancel = Control(id: 1, kind: "button", name: "Cancel", box: CGRect(x: 0.8, y: 0.9, width: 0.08, height: 0.05))
    let top = Control(id: 2, kind: "button", name: "Update", box: CGRect(x: 0.1, y: 0.05, width: 0.08, height: 0.05))
    let words = [Word(id: 1, text: "How do I delete a branch?", box: CGRect(x: 200, y: 100, width: 240, height: 20))]
    #expect(Guard.check(enter, on: Guard.Scene(words: words, size: size, controls: ControlList(window: "Issue - Google Chrome", all: [cancel, top]))) == .go)
    let no = Step(say: "Click No", move: .click(CGPoint(x: 0.54, y: 0.575), .left, count: 1, on: "No"), risk: nil, note: nil)
    #expect(Guard.check(no, on: box("Do you want to save changes?", ["Yes", "No"])) == .ask("This throws away changes that are not saved."))
    #expect(Guard.check(no, on: box("Do you want to see the tips?", ["Yes", "No"])) == .go)
}
