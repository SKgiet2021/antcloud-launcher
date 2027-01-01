import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let sfSize = CGSize(width: 1280, height: 720)

private func sfWord(_ id: Int, _ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Word {
    Word(id: id, text: text, box: CGRect(x: x, y: y, width: w, height: h))
}

private func sfMark(_ number: Int, _ kind: String, _ name: String, _ box: CGRect = CGRect(x: 0.2, y: 0.4, width: 0.1, height: 0.06)) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box)
}

private func sfView(window: String?, marks: [AgentMark] = [], words: [Word] = [], controls: [Control] = [], jpeg: String) -> AgentView {
    var seen = Sight(jpeg: Data(jpeg.utf8), size: sfSize, words: words, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class SFPc: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { lock.withLock { _acts.append("click x\(count)") } }
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class SFSource: @unchecked Sendable {
    private let lock = NSLock()
    private let views: [AgentView]
    private var used = 0
    init(_ views: [AgentView]) { self.views = views }
    var looks: Int { lock.withLock { used } }
    func next() -> AgentView {
        lock.withLock {
            defer { used += 1 }
            return views[min(used, views.count - 1)]
        }
    }
}

private final class SFLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [(step: Step, why: String)] = []
    var asked: [(step: Step, why: String)] { lock.withLock { _asked } }
    func ask(_ step: Step, _ why: String) { lock.withLock { _asked.append((step, why)) } }
}

private final class SFClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSinceReferenceDate: 1000)
    func now() -> Date { lock.withLock { time } }
    func advance(_ seconds: Double) { lock.withLock { time = time.addingTimeInterval(seconds) } }
}

private func sfTimings(slow: Double = 1.0) -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.002; t.settleAgain = 0.002; t.settleAll = 0.008; t.settleSlow = slow; t.settlePoll = 0.003
    t.open = 0.08; t.openPoll = 0.01; t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func sfHand(pc: SFPc = SFPc(), source: SFSource, log: SFLog = SFLog(), yes: Bool = true,
                    now: @escaping @Sendable () -> Date = { Date() }, timings: AgentHand.Timings = sfTimings(),
                    ownerWords: @escaping @Sendable () async -> String = { "" }) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { step, why in log.ask(step, why); return yes },
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: now,
        timings: timings,
        ownerWords: ownerWords)
}

private func sfStep(_ act: AgentDo) -> AgentStep { AgentStep(see: "", point: 1, act: act) }

// MARK: Settling slow sites

@Test func slowClickWaitsPastTheNormalWaitForAChange() async throws {
    let pc = SFPc()
    let before = sfView(window: "Shop - Google Chrome", marks: [sfMark(1, "button", "Show more")], jpeg: "a")
    let after = sfView(window: "Shop - Google Chrome", marks: [sfMark(1, "button", "Show more")],
                       words: [sfWord(1, "More items", 300, 300, 100, 18)], jpeg: "b")
    let source = SFSource([before, before, before, before, before, after, after])
    let hand = sfHand(pc: pc, source: source, timings: sfTimings(slow: 30))
    _ = try await hand.look()
    let result = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.changed)
    #expect(pc.acts == ["click x1"])
    #expect(source.looks >= 7)
    #expect(!result.say.contains("Nothing has changed yet"))
}

@Test func loadingWordsKeepWaitingUntilACalmLook() async throws {
    let pc = SFPc()
    let before = sfView(window: "Shop - Google Chrome", marks: [sfMark(1, "button", "Search")], jpeg: "a")
    let loading = sfView(window: "Shop - Google Chrome", marks: [sfMark(1, "button", "Search")],
                         words: [sfWord(1, "Loading...", 300, 300, 120, 18)], jpeg: "b")
    let loaded = sfView(window: "Shop - Google Chrome", marks: [sfMark(1, "button", "Search")],
                        words: [sfWord(1, "Thank you", 300, 300, 120, 18)], jpeg: "c")
    let source = SFSource([before, before, loading, loading, loaded, loaded])
    let hand = sfHand(pc: pc, source: source, timings: sfTimings(slow: 30))
    _ = try await hand.look()
    let result = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.changed)
    #expect(result.view?.sight.words.map(\.text) == ["Thank you"])
    #expect(!result.say.contains("Nothing has changed yet"))
    #expect(source.looks >= 6)
}

@Test func otherStepsKeepTheNormalWait() async throws {
    let pc = SFPc()
    let view = sfView(window: "Page - Google Chrome", marks: [sfMark(1, "checkbox", "Show details")], jpeg: "a")
    let source = SFSource([view])
    let hand = sfHand(pc: pc, source: source, timings: sfTimings(slow: 0.4))
    _ = try await hand.look()
    let result = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.say == "Clicked 1, Show details. Nothing changed on the screen.")
    #expect(source.looks < 15)
}

@Test func sameSubmitButtonAgainWithinTenSecondsIsRefused() async throws {
    let pc = SFPc(), log = SFLog(), clock = SFClock()
    let view = sfView(window: "Form - Google Chrome", marks: [sfMark(5, "button", "Submit")], jpeg: "a")
    let source = SFSource([view])
    let hand = sfHand(pc: pc, source: source, log: log, now: { clock.now() }, timings: sfTimings(slow: 0.03))
    _ = try await hand.look()
    let first = try await hand.perform(sfStep(.click(mark: 5, double: false, right: false)))
    #expect(first.end == .did)
    #expect(!first.changed)
    #expect(first.say == "Clicked 5, Submit. " + AgentHand.slowUnchanged)
    #expect(pc.acts.count == 1)

    let second = try await hand.perform(sfStep(.click(mark: 5, double: false, right: false)))
    #expect(second.end == .refused)
    #expect(second.say == AgentHand.slowUnchanged)
    #expect(pc.acts.count == 1)

    clock.advance(11)
    let third = try await hand.perform(sfStep(.click(mark: 5, double: false, right: false)))
    #expect(third.end == .did)
    #expect(pc.acts.count == 2)
    #expect(log.asked.count == 2)
}

// MARK: Guard: upload dialog

private let sfUploadControls = [
    Control(id: 1, kind: "edit", name: "File name:", box: CGRect(x: 0.2, y: 0.4, width: 0.5, height: 0.07)),
    Control(id: 2, kind: "button", name: "Open", box: CGRect(x: 0.78, y: 0.82, width: 0.12, height: 0.06)),
    Control(id: 3, kind: "button", name: "Cancel", box: CGRect(x: 0.6, y: 0.82, width: 0.12, height: 0.06)),
]

private func sfUploadScene(ownerWords: String = "", file: String = "report.pdf") -> Guard.Scene {
    Guard.Scene(words: [sfWord(1, file, 280, 300, CGFloat(max(90, 12 * file.count)), 18)],
                size: sfSize,
                controls: ControlList(window: "Open", all: sfUploadControls),
                previousWindow: "Inbox - Google Chrome",
                ownerWords: ownerWords)
}

@Test func uploadUsesTheClickedFileEvenAfterTypingAnotherName() {
    let dialog = Guard.Scene(words: [sfWord(1, "notes.pdf", 280, 300, 90, 18)], size: sfSize, typed: "notes.pdf",
                             controls: ControlList(window: "Open", all: sfUploadControls),
                             previousWindow: "Inbox - Google Chrome", ownerWords: "Upload notes.pdf")
    func click(_ name: String, count: Int = 2) -> Step {
        Step(say: "Click", move: .click(CGPoint(x: 0.3, y: 0.2), .left, count: count, on: name), risk: nil, note: nil)
    }
    let ask = Guard.Verdict.ask("This gives the file \"tax.pdf\" to the web site.")
    #expect(Guard.check(click("tax.pdf"), on: dialog) == ask)
    #expect(Guard.check(click("tax.pdf", count: 1), on: dialog) == ask)
    #expect(Guard.check(click("notes.pdf"), on: dialog) == .go)
    #expect(Guard.check(click(""), on: dialog) == .ask("This gives the file to the web site."))
    #expect(Guard.check(click(""), on: dialog, ownerWords: "Upload the file") != .go)
}

@Test func uploadNeedsASelectionEvenIfTheRequestedFileIsVisible() {
    let dialog = Guard.Scene(words: [sfWord(1, "notes.pdf", 280, 120, 90, 18)], size: sfSize, typed: "notes.pdf",
                             controls: ControlList(window: "Open", all: sfUploadControls),
                             previousWindow: "Inbox - Google Chrome", ownerWords: "Upload notes.pdf", field: "Search")
    let enter = Step(say: "Press Enter", move: .press(KeyPress("enter")!), risk: nil, note: nil)
    #expect(Guard.check(enter, on: dialog) == .ask("This gives the file to the web site."))
    let type = Step(say: "Type", move: .type("tax.pdf", enter: true), risk: nil, note: nil)
    #expect(Guard.check(type, on: dialog) != .go)
    // The dialog opens with its file name box ready: the named file typed there goes, another one asks.
    let fresh = Guard.Scene(size: sfSize, controls: ControlList(window: "Open", all: sfUploadControls),
                            previousWindow: "Inbox - Google Chrome", ownerWords: "Upload notes.pdf")
    let named = Step(say: "Type", move: .type("notes.pdf", enter: true), risk: nil, note: nil)
    #expect(Guard.check(named, on: fresh) == .go)
    #expect(Guard.check(type, on: fresh) == .ask("This gives the file \"tax.pdf\" to the web site."))
}

@Test func aNewlineInAnUploadDialogPressesEnter() {
    func type(_ words: String, enter: Bool = false) -> Step {
        Step(say: "Type", move: .type(words, enter: enter), risk: nil, note: nil)
    }
    let dialog = sfUploadScene(ownerWords: "Upload notes.pdf", file: "tax.pdf")
    #expect(Guard.check(type("tax.pdf\n"), on: dialog) == .ask("This gives the file \"tax.pdf\" to the web site."))
    #expect(Guard.check(type("notes.pdf\n"), on: dialog) == .go)
    #expect(Guard.check(type("tax.pdf"), on: dialog) == .go)
    for step in [type("tax.pdf\nnotes.pdf"), type("notes.pdf\n\n"), type("notes.pdf\n", enter: true)] {
        guard case .never = Guard.check(step, on: dialog) else {
            Issue.record("Typing must stop before the first Enter")
            continue
        }
    }
    for (window, before) in [("Chat - Google Chrome", "Inbox - Google Chrome"), ("Open", "Untitled - Notepad")] {
        let scene = Guard.Scene(size: sfSize, controls: ControlList(window: window, all: []), previousWindow: before)
        #expect(Guard.check(type("one\ntwo"), on: scene) == .go)
    }
}

@Test func typingStaysInItsFieldAndWindow() async throws {
    let first = sfMark(1, "field", "Name")
    let second = sfMark(2, "field", "City", CGRect(x: 0.2, y: 0.6, width: 0.1, height: 0.06))
    let browser = sfView(window: "Inbox - Google Chrome", marks: [first, second], jpeg: "a")
    let hand = sfHand(source: SFSource([browser]))
    _ = try await hand.look()
    _ = try await hand.perform(sfStep(.type("notes.pdf", mark: 1, enter: false)))
    #expect(await hand.fieldText == "notes.pdf")
    _ = try await hand.perform(sfStep(.type("tax.pdf", mark: 2, enter: false)))
    #expect(await hand.fieldText == "tax.pdf")
    _ = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(await hand.fieldText == "")
    _ = try await hand.perform(sfStep(.type("notes.pdf", mark: nil, enter: false)))
    #expect(await hand.fieldText == "notes.pdf")
    await hand.trackFront(sfView(window: "Open", jpeg: "b"))
    #expect(await hand.fieldText == "")
    // A command typed before a new title still counts as typed when Enter comes.
    #expect(await hand.typed.hasSuffix("notes.pdf"))
}

@Test func approvalForAnUnknownFileIsOnlyForThatStep() async throws {
    let log = SFLog()
    let dialog = sfView(window: "Open", controls: sfUploadControls, jpeg: "a")
    let hand = sfHand(source: SFSource([dialog]), log: log)
    await hand.trackFront(sfView(window: "Inbox - Google Chrome", jpeg: "b"))
    _ = try await hand.look()
    for _ in 0..<2 {
        _ = try await hand.perform(sfStep(.press(KeyPress("enter")!, times: 1)))
    }
    #expect(log.asked.count == 2)
}

@Test func choosingAFileInABrowserDialogAsksWithTheFileName() {
    let step = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    guard case .ask(let why) = Guard.check(step, on: sfUploadScene()) else {
        Issue.record("expected a question")
        return
    }
    #expect(why.contains("This gives the file"))
    #expect(why.contains("to the web site."))
    #expect(why.contains("report.pdf"))
}

@Test func choosingAFileIsFineWhenTheOwnerNamedItOrSaidToUploadIt() {
    let step = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    #expect(Guard.check(step, on: sfUploadScene(ownerWords: "upload the report")) == .go)
    #expect(Guard.check(step, on: sfUploadScene(ownerWords: "attach report.pdf to the mail")) == .go)
    #expect(Guard.check(step, on: sfUploadScene(ownerWords: "fill in the form")) != .go)
}

@Test func clickingUploadAloneOnlyOpensTheDialog() {
    let controls = [Control(id: 1, kind: "button", name: "Upload", box: CGRect(x: 0.1, y: 0.1, width: 0.12, height: 0.06))]
    let scene = Guard.Scene(words: [sfWord(1, "Upload", 130, 80, 60, 18)], size: sfSize,
                            controls: ControlList(window: "Inbox - Google Chrome", all: controls))
    let step = Step(say: "Click Upload", move: .click(CGPoint(x: 0.16, y: 0.13), .left, count: 1, on: "Upload"), risk: nil, note: nil)
    #expect(Guard.check(step, on: scene) == .go)
}

@Test func uploadingInTheBrowserDialogIsAskedOnceForTheSameFile() async throws {
    let pc = SFPc(), log = SFLog()
    let browser = sfView(window: "Inbox - Google Chrome",
                         marks: [sfMark(1, "button", "Upload", CGRect(x: 0.1, y: 0.1, width: 0.12, height: 0.06))],
                         jpeg: "a")
    let dialog = sfView(window: "Open",
                        marks: [sfMark(2, "list", "report.pdf", CGRect(x: 0.25, y: 0.43, width: 0.1, height: 0.04)),
                                sfMark(3, "button", "Open", CGRect(x: 0.78, y: 0.82, width: 0.12, height: 0.06))],
                        words: [sfWord(1, "report.pdf", 280, 300, 90, 18)],
                        controls: sfUploadControls, jpeg: "b")
    let source = SFSource([browser, browser, dialog, dialog])
    let hand = sfHand(pc: pc, source: source, log: log, timings: sfTimings(slow: 0.02))
    _ = try await hand.look()
    let dropped = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(dropped.end == .did)
    #expect(log.asked.isEmpty)
    let picked = try await hand.perform(sfStep(.click(mark: 2, double: false, right: false)))
    #expect(picked.end == .did)
    #expect(log.asked.count == 1)
    #expect(log.asked[0].why.contains("report.pdf"))
    #expect(log.asked[0].why.contains("to the web site."))
    let opened = try await hand.perform(sfStep(.click(mark: 3, double: false, right: false)))
    #expect(opened.end == .did)
    #expect(log.asked.count == 1)
}

@Test func ownerWordsUploadExceptionReachesAgentHand() async throws {
    let pc = SFPc(), log = SFLog()
    let browser = sfView(window: "Inbox - Google Chrome",
                         marks: [sfMark(1, "button", "Upload", CGRect(x: 0.1, y: 0.1, width: 0.12, height: 0.06))], jpeg: "a")
    let dialog = sfView(window: "Open",
                        marks: [sfMark(2, "list", "report.pdf", CGRect(x: 0.25, y: 0.43, width: 0.1, height: 0.04))],
                        words: [sfWord(1, "report.pdf", 280, 300, 90, 18)],
                        controls: sfUploadControls, jpeg: "b")
    let source = SFSource([browser, browser, dialog, dialog])
    let hand = sfHand(pc: pc, source: source, log: log, timings: sfTimings(slow: 0.02), ownerWords: { "upload report.pdf please" })
    _ = try await hand.look()
    _ = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    _ = try await hand.perform(sfStep(.click(mark: 2, double: false, right: false)))
    #expect(log.asked.isEmpty)
    #expect(pc.acts.count == 2)
}

// MARK: Guard: owner's words for submit

private func sfSubmitStep(_ on: String, say: String? = nil) -> Step {
    Step(say: say ?? "Click \(on)", move: .click(CGPoint(x: 0.3, y: 0.4), .left, count: 1, on: on), risk: nil, note: nil)
}

private func sfSubmitScene(ownerWords: String) -> Guard.Scene {
    Guard.Scene(words: [sfWord(1, "Submit", 300, 200, 90, 24), sfWord(2, "Cancel", 450, 200, 90, 24)],
                size: sfSize, ownerWords: ownerWords)
}

@Test func ownerWordsAskingToSubmitAreTheGoAheadForAPlainSubmit() {
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "")) == .ask("This sends something in your name."))
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "fill it in and submit the form")) == .go)
    #expect(Guard.check(sfSubmitStep("Send"), on: sfSubmitScene(ownerWords: "send the form please")) == .go)
    // A message to somebody is no form, and any word of doubt brings the question back.
    let ask = Guard.Verdict.ask("This sends something in your name.")
    for words in ["send it please", "before you submit it show me", "fill it in, I'll submit it myself", "submit mat karna",
                  "fill in the form and submit it\nwait", "submit it when I say so", "fill it in without submit"] {
        #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: words)) == ask, "\(words)")
    }
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "fill in the form and submit it\nmy phone number is 12345")) == .go)
    // Negations and questions are no go-ahead.
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "don't send it")) == .ask("This sends something in your name."))
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "never submit that")) == .ask("This sends something in your name."))
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "should i submit it?")) == .ask("This sends something in your name."))
    // The go-ahead does not cover money, signing up, deleting or accepting terms.
    #expect(Guard.check(sfSubmitStep("Pay and submit"), on: sfSubmitScene(ownerWords: "submit the form")) != .go)
    #expect(Guard.check(sfSubmitStep("Submit", say: "Submit and accept the terms"), on: sfSubmitScene(ownerWords: "submit the form")) != .go)
    #expect(Guard.check(sfSubmitStep("Sign up and submit"), on: sfSubmitScene(ownerWords: "submit the form")) != .go)
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "pay and submit it")) != .go)
}

@Test func ownerSubmitGoAheadIsForOnePress() async throws {
    let pc = SFPc(), log = SFLog()
    let before = sfView(window: "Form - Google Chrome", marks: [sfMark(1, "button", "Submit")], jpeg: "a")
    let after = sfView(window: "Form - Google Chrome", marks: [sfMark(1, "button", "Submit")],
                       words: [sfWord(1, "Thank you", 300, 300, 100, 18)], jpeg: "b")
    let source = SFSource([before, before, after])
    let hand = sfHand(pc: pc, source: source, log: log, timings: sfTimings(slow: 0.02), ownerWords: { "submit this form" })
    _ = try await hand.look()
    let first = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(first.end == .did)
    #expect(log.asked.isEmpty)
    let second = try await hand.perform(sfStep(.click(mark: 1, double: false, right: false)))
    #expect(second.end == .did)
    #expect(log.asked.map(\.why) == ["This sends something in your name."])
}

// MARK: Form rules

@Test func formRulesCoverFormsAndStayShort() throws {
    let text = AgentTalk.instructions(for: Tongue(languages: ["en"], region: "US"), web: false, handOver: false)
    let start = try #require(text.range(of: "7. A form"))
    let end = try #require(text.range(of: "- Fresh pictures and lists"))
    let rules = String(text[start.lowerBound..<end.lowerBound])
    #expect(rules.count <= 900)
    for phrase in ["look at the whole form first", "scroll once to its end", "one list point for each group of boxes",
                   "never invent details", "all in one question", "fill, pick and tick", "read every box in the close-up",
                   "click submit once", "red text or a thank-you", "correct what is marked",
                   "only say it is sent when the page says so", "\"reject\" or \"only necessary\"", "do=owner",
                   "check the title before going on"] {
        #expect(rules.contains(phrase), "missing: \(phrase)")
    }
}

// MARK: AgentDesk: finish needs a proven change of the page

@Test @MainActor func finishNeedsAProvenPageChangeForSubmitPoints() async throws {
    let box = DeskBox(), desk = makeDesk(box)
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: "Fill in and send the form", todo: ["Fill the form", "Submit the form"]))
    try await until { box.sent.count == 1 }

    box.actReply = { _ in AgentReply(text: "Clicked 3, Submit. Nothing changed on the screen.", jpeg: Data([4]), stuck: true) }
    deskSend(desk, box, "a1", AgentCall.act(AgentStep(see: "the form", point: 2, act: .click(mark: 3, double: false, right: false))))
    try await until { box.sent.count == 2 }

    let finish = AgentCall.finish(done: true, proof: "Sent.", say: "Sent.", checks: ["Name is filled", "The form was sent"])
    deskSend(desk, box, "f1", finish)
    try await until { box.sent.count == 3 }
    #expect(box.sent[2].result.hasPrefix("Not finished"))
    #expect(box.sent[2].result.contains("Submit the form"))
    #expect(box.finishes.isEmpty && desk.job != nil)

    // Saying it again without a change in the page is still refused.
    deskSend(desk, box, "f2", finish)
    try await until { box.sent.count == 4 }
    #expect(box.sent[3].result.hasPrefix("Not finished"))
    #expect(box.finishes.isEmpty && desk.job != nil)

    // A step on that point that really changed the page is the proof.
    box.actReply = { _ in AgentReply(text: "Clicked 3, Submit. Thank you.", jpeg: Data([5])) }
    deskSend(desk, box, "a2", AgentCall.act(AgentStep(see: "the page", point: 2, act: .click(mark: 3, double: false, right: false))))
    try await until { box.sent.count == 5 }
    deskSend(desk, box, "f3", finish)
    try await until { box.sent.count == 6 }
    #expect(box.sent[5].result.contains("point 1 (Fill the form)") && box.finishes.isEmpty)
    deskSend(desk, box, "f4", finish)
    try await until { box.sent.count == 7 }
    #expect(box.finishes.count == 1 && desk.job == nil)
}

@Test func anUploadTheOwnerForbadeIsAsked() {
    let step = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    #expect(Guard.check(step, on: sfUploadScene(ownerWords: "don't upload the report")) != .go)
}

@Test @MainActor func aPointAboutReadingAPostNeedsNoSending() async throws {
    let box = DeskBox(), desk = makeDesk(box)
    desk.ownerSpoke()
    deskSend(desk, box, "p", .plan(wish: "Read it", todo: ["Read the latest post"]))
    try await until { box.sent.count == 1 }
    box.actReply = { _ in AgentReply(text: "Pointed at 3. Nothing changed on the screen.", jpeg: Data([4])) }
    deskSend(desk, box, "a", AgentCall.act(AgentStep(see: "the post", point: 1, act: .hover(mark: 3))))
    try await until { box.sent.count == 2 }
    deskSend(desk, box, "f", AgentCall.finish(done: true, proof: "It says hello.", say: "It says hello.", checks: ["The post says hello"]))
    try await until { box.sent.count == 3 }
    #expect(!box.sent[2].result.contains("submitting or sending"))
}


// MARK: Words that hold back submit and upload

@Test func wordsThatHoldBackStopTheGoAheadForSubmitAndUpload() {
    let ask = Guard.Verdict.ask("This sends something in your name.")
    let upload = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    let holds = ["skip the intro and submit the form", "leave out the extra note and submit the form",
                 "omit the extra note and submit the form", "leave the submit to me and submit the form",
                 "hold off and submit the form", "überspringen und das Formular absenden",
                 "die Einleitung auslassen und das Formular absenden", "intro chhod do aur form submit karo",
                 "form submit karo lekin intro छोड़ दो"]
    for words in holds {
        #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: words)) == ask, "\(words)")
        #expect(Guard.check(upload, on: sfUploadScene(ownerWords: "upload the report \(words)")) != .go, "\(words)")
    }
    // Ordinary words still go.
    #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: "fill it in and submit the form")) == .go)
    #expect(Guard.check(upload, on: sfUploadScene(ownerWords: "upload the report")) == .go)
}

@Test @MainActor func fillingAPickTickOrPlainTypingIsNoProofOfSubmitting() async throws {
    let acts: [AgentDo] = [.fill("hello", mark: 3), .pick("Germany", mark: 3), .tick(mark: 3, on: true), .type("hello", mark: 3, enter: false)]
    for act in acts {
        let box = DeskBox(), desk = makeDesk(box)
        desk.ownerSpoke()
        deskSend(desk, box, "p", .plan(wish: "Fill in and send the form", todo: ["Fill the form", "Submit the form"]))
        try await until { box.sent.count == 1 }
        box.actReply = { _ in AgentReply(text: "Acted. The page changed.", jpeg: Data([4])) }
        deskSend(desk, box, "a", AgentCall.act(AgentStep(see: "the form", point: 2, act: act)))
        try await until { box.sent.count == 2 }
        deskSend(desk, box, "f", AgentCall.finish(done: true, proof: "Sent.", say: "Sent.", checks: ["Name is filled", "The form was sent"]))
        try await until { box.sent.count == 3 }
        #expect(box.sent[2].result.hasPrefix("Not finished"))
        #expect(box.sent[2].result.contains("submitting or sending"))
        #expect(box.finishes.isEmpty && desk.job != nil)
    }
}

@Test func questionsAboutTheSubmitButtonAreNoGoAhead() {
    let ask = Guard.Verdict.ask("This sends something in your name.")
    for words in ["Where is the submit button?", "What does submit do?", "What does the Submit button do?"] {
        #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: words)) == ask, "\(words)")
    }
    for words in ["Can you submit it?", "Could you please submit the form?",
                  "fill in the form where it says name and submit it"] {
        #expect(Guard.check(sfSubmitStep("Submit"), on: sfSubmitScene(ownerWords: words)) == .go, "\(words)")
    }
}

@Test func choosingADifferentFileThanTheOwnerNamedAsks() {
    let step = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    for words in ["upload notes.pdf", "upload \"notes.pdf\"", "upload \"notes\""] {
        guard case .ask(let why) = Guard.check(step, on: sfUploadScene(ownerWords: words)) else {
            Issue.record("went ahead: \(words)")
            continue
        }
        #expect(why.contains("report.pdf"), "\(words): \(why)")
    }
    for words in ["upload report.pdf", "upload \"report.pdf\"", "upload \"report\"", "upload the file"] {
        #expect(Guard.check(step, on: sfUploadScene(ownerWords: words)) == .go, "\(words)")
    }
}

@Test func aFileNameMayBeginWithAnEverydayWord() {
    let step = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    #expect(Guard.check(step, on: sfUploadScene(ownerWords: "upload My Resume.pdf", file: "My Resume.pdf")) == .go)
    #expect(Guard.check(step, on: sfUploadScene(ownerWords: "upload My Resume.pdf", file: "Old Resume.pdf")) != .go)
}

@Test func quotedAndSpacedFileNamesAreNotSplitIntoSmallerOnes() {
    let step = Step(say: "Click Open", move: .click(CGPoint(x: 0.84, y: 0.85), .left, count: 1, on: "Open"), risk: nil, note: nil)
    for words in ["upload \"Final report.pdf\"", "upload Final report.pdf"] {
        #expect(Guard.check(step, on: sfUploadScene(ownerWords: words)) != .go, "\(words)")
        #expect(Guard.check(step, on: sfUploadScene(ownerWords: words, file: "Final report.pdf")) == .go, "\(words)")
        #expect(Guard.check(step, on: sfUploadScene(ownerWords: words, file: "report.pdf")) != .go, "\(words)")
    }
}
