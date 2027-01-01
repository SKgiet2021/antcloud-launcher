import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let ownerScreen = CGSize(width: 1280, height: 720)

private func ownerWord(_ id: Int, _ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Word {
    Word(id: id, text: text, box: CGRect(x: x, y: y, width: w, height: h))
}

private func ownerView(marks: [AgentMark] = [], words: [Word] = [], window: String? = nil, controls: [Control] = [], jpeg: String = "a") -> AgentView {
    var seen = Sight(jpeg: Data(jpeg.utf8), size: ownerScreen, words: words, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private func ownerMark(_ number: Int, _ kind: String = "button", _ name: String = "",
                       _ box: CGRect = CGRect(x: 0.2, y: 0.4, width: 0.1, height: 0.1)) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box)
}

private func ownerStep(_ point: Int, _ act: AgentDo) -> AgentCall {
    .act(AgentStep(see: "the screen", point: point, act: act))
}

private func ownerCallName(_ call: AgentCall) -> String {
    switch call {
    case .plan: return "plan"
    case .act: return "act"
    case .finish: return "finish"
    }
}

@MainActor final class OwnerDeskBox {
    var begins: [AgentJob] = []
    var changes: [AgentJob] = []
    var acts: [AgentStep] = []
    var finishes: [(say: String, done: Bool, job: AgentJob)] = []
    var sent: [(id: String, name: String, result: String, when: String, picture: Data?)] = []
    var parsed: [String: AgentCall] = [:]
    var reply = AgentReply(text: "Acted.", jpeg: Data([3]))
    var onAct: (@MainActor (AgentStep, AgentJob) async -> AgentReply)?
    var ownerInput: @MainActor () -> Void = {}
    var looks: [AgentView?] = []
    private var lookLast: AgentView?
    private(set) var lookCount = 0
    weak var desk: AgentDesk?

    var app: AgentApp {
        AgentApp(
            begin: { [self] job in
                begins.append(job)
                return AgentReply(text: "Started.", jpeg: Data([1]))
            },
            change: { [self] job in
                changes.append(job)
                return AgentReply(text: "List changed.", jpeg: Data([2]))
            },
            act: { [self] step, job in
                acts.append(step)
                if let onAct { return await onAct(step, job) }
                return reply
            },
            finish: { [self] say, done, job in
                finishes.append((say, done, job))
            },
            ownerInput: ownerInput,
            look: { [self] in
                lookCount += 1
                if !looks.isEmpty {
                    let next = looks.removeFirst()
                    if let next { lookLast = next }
                    return next
                }
                return lookLast
            }
        )
    }
}

@MainActor private func makeOwnerDesk(_ box: OwnerDeskBox) -> AgentDesk {
    let desk = AgentDesk(app: box.app) { id, name, result, when, picture in
        box.sent.append((id, name, result, when, picture))
    }
    desk.read = { _, arguments in
        guard let key = arguments["key"], let call = box.parsed[key] else {
            throw PilotError.brain("Not done: bad test call.")
        }
        return call
    }
    desk.wordWait = .milliseconds(40)
    box.desk = desk
    return desk
}

@MainActor private func ownerSend(_ desk: AgentDesk, _ box: OwnerDeskBox, _ id: String, _ call: AgentCall) {
    box.parsed[id] = call
    desk.call(id: id, name: ownerCallName(call), arguments: ["key": id])
}

@MainActor private func startOwnerDesk(_ box: OwnerDeskBox, todo: [String] = ["Fill the form"]) async throws -> AgentDesk {
    let desk = makeOwnerDesk(box)
    desk.ownerSpoke()
    ownerSend(desk, box, "p", .plan(wish: "Fill the form", todo: todo))
    try await until { box.sent.count == 1 }
    return desk
}

private final class OwnerPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ line: String) { lock.withLock { _acts.append(line) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { note("click") }
    func hover(_ point: CGPoint) async throws { note("hover") }
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws { note("drag") }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws { note("scroll") }
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class OwnerSource: @unchecked Sendable {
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

private func makeOwnerHand(_ pc: OwnerPC, _ source: OwnerSource) -> AgentHand {
    var t = AgentHand.Timings()
    t.settleFirst = 0.005
    t.settleAgain = 0.005
    t.settleAll = 0.02
    t.settlePoll = 0.004
    t.hover = 0.001
    t.repeatKey = 0.001
    return AgentHand(
        pc: pc, helper: nil,
        on: { _ in }, approve: { _, _ in true },
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date() },
        timings: t
    )
}

// MARK: - The owner act and the owner's turn

@Test func ownerActIsReadAndDeclared() throws {
    guard case .act(let step) = try AgentTalk.read("act", ["see": "sign in", "do": "owner", "words": " type your password "]) else {
        Issue.record("not an act")
        return
    }
    #expect(step.act == .owner("type your password"))
    #expect((try? AgentTalk.read("act", ["see": "sign in", "do": "owner"])) == nil)
    do {
        _ = try AgentTalk.read("act", ["see": "sign in", "do": "owner"])
        Issue.record("owner without words was read")
    } catch let PilotError.brain(why) {
        #expect(why.contains("owner needs words"))
    }
    let tools = AgentTalk.tools(web: false, handOver: false)
    let actTool = try #require(tools.first { $0.name == "act" })
    let schema = try #require(actTool.shapes["do"])
    let json = try #require((try JSONSerialization.jsonObject(with: Data(schema.utf8))) as? [String: Any])
    #expect((json["enum"] as? [String])?.contains("owner") == true)
    let rules = AgentTalk.instructions(for: Tongue(languages: ["en"], region: "US"), web: false, handOver: false)
    #expect(rules.contains("do owner"))
}

@Test @MainActor func ownerActIsAnsweredAtOnceAndKeepsTheJobOpen() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.idle = .milliseconds(30)
    desk.ownerWait = .seconds(30)
    ownerSend(desk, box, "own", ownerStep(1, .owner("type your password")))
    try await until { box.sent.count == 2 }
    #expect(box.sent[1].result == "Tell the owner this and wait.")
    #expect(box.sent[1].picture == nil)
    #expect(box.acts.isEmpty)
    #expect(desk.ownerTurn && desk.job != nil)
    try await Task.sleep(for: .milliseconds(120))
    #expect(desk.job != nil && box.finishes.isEmpty)
}

@Test @MainActor func ownerInputRequiresANewClickEvenInTheSameDocument() async throws {
    let pc = OwnerPC(), box = OwnerDeskBox()
    let area = ownerMark(1, "document", "Page", CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.5))
    let hand = makeOwnerHand(pc, OwnerSource([ownerView(marks: [area], window: "Editor")]))
    box.ownerInput = { hand.ownerInput() }
    let desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    func type(_ text: String, mark: Int? = 1) async throws {
        _ = try await hand.perform(AgentStep(see: "", point: 1, act: .type(text, mark: mark, enter: false)))
    }
    _ = try await hand.look()
    try await type("one")
    ownerSend(desk, box, "own", ownerStep(1, .owner("finish the other field")))
    try await until { box.sent.count == 2 }
    try await type("two")
    #expect(pc.acts == ["click", "type one", "click", "type two"])
    #expect(await hand.typed == "two")
    desk.ownerHand()
    try await type("wrong", mark: nil)
    #expect(await hand.typedInto == nil)
    #expect(await hand.lastClicked == nil)
    #expect(await hand.fieldText == "")
    #expect(await hand.typed == "")
    try await type("three")
    #expect(pc.acts == ["click", "type one", "click", "type two", "click", "type three"])
}

@Test @MainActor func nextActEndsTheOwnerTurn() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.ownerWait = .seconds(30)
    ownerSend(desk, box, "own", ownerStep(1, .owner("solve the captcha")))
    try await until { box.sent.count == 2 }
    #expect(desk.ownerTurn)
    ownerSend(desk, box, "a", ownerStep(1, .click(mark: 1, double: false, right: false)))
    try await until { box.sent.count == 3 }
    #expect(!desk.ownerTurn)
    #expect(box.acts.count == 1)
}

@Test @MainActor func stopEndsTheOwnerTurn() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    desk.ownerWait = .seconds(30)
    ownerSend(desk, box, "own", ownerStep(1, .owner("enter the code")))
    try await until { box.sent.count == 2 }
    #expect(desk.ownerTurn)
    desk.ownerSpoke()
    #expect(desk.ownerTurn && desk.job != nil)
    desk.stopped()
    #expect(!desk.ownerTurn && desk.job == nil)
}

@Test @MainActor func ownerTurnEndsAfterFiveMinutesWithOneHonestSentence() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.idle = .milliseconds(20)
    desk.ownerWait = .milliseconds(90)
    ownerSend(desk, box, "own", ownerStep(1, .owner("enter the code")))
    try await until { box.sent.count == 2 }
    #expect(box.sent[1].result == "Tell the owner this and wait.")
    try await until { box.finishes.count == 1 }
    #expect(box.finishes[0].done == false)
    #expect(box.finishes[0].say == AgentOwner.timeUpSay)
    #expect(box.finishes[0].job.wish == "Fill the form")
    #expect(desk.job == nil && !desk.ownerTurn)
}

// MARK: - Quiet looks while it is the owner's turn

@Test @MainActor func quietLookTellsOnceWhenTheScreenChanged() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.ownerWait = .seconds(30)
    desk.ownerLookEvery = .milliseconds(25)
    desk.ownerStill = .milliseconds(10)
    var told: [String] = []
    desk.remind = { told.append($0) }
    let before = ownerView(words: [ownerWord(1, "Waiting", 100, 100, 60, 20)], window: "Form", jpeg: "a")
    let after = ownerView(words: [ownerWord(1, "Done", 100, 100, 40, 20)], window: "Form", jpeg: "b")
    box.looks = [before, after]
    ownerSend(desk, box, "own", ownerStep(1, .owner("type your password")))
    try await until { box.sent.count == 2 }
    #expect(box.sent[1].result == "Tell the owner this and wait.")
    try await until({ told.count == 1 }, timeout: .seconds(30))
    #expect(told[0] == "The screen changed while the owner worked. Look: if it is done, go on with the list; if not, use owner again.")
    #expect(told[0] == AgentOwner.changedLine)
    try await Task.sleep(for: .milliseconds(120))
    #expect(told.count == 1)
    #expect(box.sent.dropFirst().allSatisfy { $0.picture == nil })
    #expect(box.acts.isEmpty && box.changes.isEmpty)
}

@Test @MainActor func quietLookIgnoresAnUnchangedScreen() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.ownerWait = .seconds(30)
    desk.ownerLookEvery = .milliseconds(20)
    desk.ownerStill = .milliseconds(5)
    var told: [String] = []
    desk.remind = { told.append($0) }
    let view = ownerView(words: [ownerWord(1, "Waiting", 100, 100, 60, 20)], window: "Form", jpeg: "a")
    box.looks = [view]
    ownerSend(desk, box, "own", ownerStep(1, .owner("solve the captcha")))
    try await until { box.sent.count == 2 }
    try await until { box.lookCount >= 3 }
    #expect(told.isEmpty)
}

@Test @MainActor func quietLookWaitsForTheOwnersHandsToRest() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.ownerWait = .seconds(30)
    desk.ownerLookEvery = .milliseconds(40)
    desk.ownerStill = .seconds(2)
    var told: [String] = []
    desk.remind = { told.append($0) }
    let before = ownerView(words: [ownerWord(1, "Waiting", 100, 100, 60, 20)], window: "Form", jpeg: "a")
    let after = ownerView(words: [ownerWord(1, "Done", 100, 100, 40, 20)], window: "Form", jpeg: "b")
    box.looks = [before, after]
    ownerSend(desk, box, "own", ownerStep(1, .owner("solve the captcha")))
    try await until { box.sent.count == 2 && box.lookCount >= 1 }
    desk.ownerHand()
    try await Task.sleep(for: .milliseconds(60))
    #expect(told.isEmpty)
    try await until({ told.count == 1 }, timeout: .seconds(2))
}

@Test @MainActor func quietLookTellsAChangeWithAPasswordFieldWithoutAPicture() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.ownerWait = .seconds(30)
    desk.ownerLookEvery = .milliseconds(25)
    desk.ownerStill = .milliseconds(10)
    var told: [String] = []
    desk.remind = { told.append($0) }
    let before = ownerView(words: [ownerWord(1, "Sign in", 100, 100, 60, 20)], window: "Login", jpeg: "a")
    let field = ownerMark(2, "field", "Password", CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.08))
    let after = ownerView(marks: [field], words: [ownerWord(1, "Sign in", 100, 100, 60, 20), ownerWord(2, "Password", 100, 150, 80, 20)], window: "Login", jpeg: "b")
    box.looks = [before, after]
    ownerSend(desk, box, "own", ownerStep(1, .owner("type your password")))
    try await until { box.sent.count == 2 }
    try await until({ told.count == 1 }, timeout: .seconds(2))
    #expect(told[0] == AgentOwner.changedLine)
    #expect(box.sent.dropFirst().allSatisfy { $0.picture == nil })
    #expect(box.acts.isEmpty && box.changes.isEmpty)
}

@Test func aChangedFrontWindowCountsAsAChange() {
    let before = ownerView(words: [ownerWord(1, "Same", 100, 100, 40, 20)], window: "Form", jpeg: "a")
    let moved = ownerView(words: [ownerWord(1, "Same", 100, 100, 40, 20)], window: "Success", jpeg: "a")
    let same = ownerView(words: [ownerWord(1, "Same", 100, 100, 40, 20)], window: "Form", jpeg: "a")
    #expect(AgentOwner.changed(before, moved))
    #expect(!AgentOwner.changed(before, same))
}

// MARK: - Passwords, codes, cards and captchas

@Test func secretRefusalMessagesTellHerToUseTheOwnerAct() {
    let password = ownerView(marks: [ownerMark(1, "field", "Password")], window: "Login")
    let code = ownerView(marks: [ownerMark(1, "field", "Verification code")], window: "Login")
    let card = ownerView(marks: [ownerMark(1, "field", "Card number")], window: "Pay")
    let postal = ownerView(marks: [ownerMark(1, "field", "Postal code")], window: "Form")
    let promo = ownerView(marks: [ownerMark(1, "field", "Promo code")], window: "Shop")
    let passwordReason = AgentHand.passwordRefusal(in: password, mark: password.marks.first)
    #expect(passwordReason?.hasPrefix("Passwords are for the owner to type.") == true)
    #expect(passwordReason?.contains("do owner") == true)
    let codeReason = AgentHand.passwordRefusal(in: code, mark: code.marks.first)
    #expect(codeReason?.contains("Codes for signing in are for the owner to type.") == true)
    #expect(codeReason?.contains("do owner") == true)
    let cardReason = AgentHand.passwordRefusal(in: card, mark: card.marks.first)
    #expect(cardReason?.contains("Card details are for the owner to type.") == true)
    #expect(cardReason?.contains("do owner") == true)
    #expect(AgentHand.passwordRefusal(in: postal, mark: postal.marks.first) == nil)
    #expect(AgentHand.passwordRefusal(in: promo, mark: promo.marks.first) == nil)
}

@Test func captchaNamesAndTextAreKnown() {
    for text in ["I'm not a robot", "I’m not a robot", "Verify you are human", "verify that you're a human",
                 "CAPTCHA", "reCAPTCHA", "Slide to verify", "Ich bin kein Roboter", "No soy un robot"] {
        #expect(AgentOwner.isCaptchaText(text), "\(text)")
    }
    for text in ["Next", "Sign in", "Password", "Postal code", "robot game"] {
        #expect(!AgentOwner.isCaptchaText(text), "\(text)")
    }
}

@Test func captchaPartsRefuseClickDragAndSlideWithTheSameAdvice() async throws {
    let captcha = ownerMark(2, "checkbox", "I'm not a robot", CGRect(x: 0.2, y: 0.3, width: 0.03, height: 0.05))
    let next = ownerMark(3, "button", "Next", CGRect(x: 0.6, y: 0.8, width: 0.1, height: 0.05))
    let slider = ownerMark(4, "slider", "Slide to verify", CGRect(x: 0.2, y: 0.5, width: 0.4, height: 0.04))
    let unnamed = ownerMark(5, "checkbox", "", CGRect(x: 0.45, y: 0.31, width: 0.02, height: 0.03))
    let view = ownerView(marks: [captcha, next, slider, unnamed],
                         words: [ownerWord(1, "I'm not a robot", 250, 220, 160, 20),
                                 ownerWord(2, "Verify you are human", 620, 220, 160, 20)], window: "Form")
    for act in [AgentDo.click(mark: 2, double: false, right: false),
                .click(mark: 5, double: false, right: false),
                .drag(from: 3, to: 2), .drag(from: 2, to: 3),
                .slide(mark: 4, percent: 50)] {
        let pc = OwnerPC()
        let hand = makeOwnerHand(pc, OwnerSource([view]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "the form", point: 1, act: act))
        #expect(result.end == .refused, "\(act)")
        #expect(result.say.contains("captcha"), "\(act)")
        #expect(result.say.contains("do owner"), "\(act)")
        #expect(pc.acts.isEmpty, "\(act)")
    }
    // A button next to nothing captcha-like still works.
    let pc = OwnerPC()
    let hand = makeOwnerHand(pc, OwnerSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(AgentStep(see: "the form", point: 1, act: .click(mark: 3, double: false, right: false)))
    #expect(result.end == .did)
    #expect(pc.acts == ["click"])
}

@Test func captchaControlNamesRefuseThePart() async throws {
    let box = CGRect(x: 0.2, y: 0.3, width: 0.03, height: 0.05)
    let control = Control(id: 1, kind: "button", name: "Verify you are human", box: box)
    let unnamed = ownerMark(9, "button", "", box)
    let withControl = ownerView(marks: [unnamed], window: "Form", controls: [control])
    #expect(AgentOwner.isCaptchaPart(unnamed, in: withControl))

    let name = "Verify you are human"
    let marked = ownerMark(2, "button", name, box)
    let view = ownerView(marks: [marked], window: "Form", controls: [Control(id: 1, kind: "button", name: name, box: box)])
    let pc = OwnerPC()
    let hand = makeOwnerHand(pc, OwnerSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(AgentStep(see: "", point: 1, act: .click(mark: 2, double: false, right: false)))
    #expect(result.end == .refused)
    #expect(result.say.contains("do owner"))
    #expect(pc.acts.isEmpty)
}

@Test @MainActor func deskAddsTheOwnerAdviceToAPasswordRefusalFromAHelper() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    box.reply = AgentReply(text: "That is a password box. Only the owner types there. \(AgentEyes.notice)\n1 field Password", jpeg: Data([8]))
    ownerSend(desk, box, "a", ownerStep(1, .click(mark: 1, double: false, right: false)))
    try await until { box.sent.count == 2 }
    #expect(box.sent[1].result.contains("Only the owner types there."))
    #expect(box.sent[1].result.contains("Use act with do owner"))
    #expect(box.sent[1].result.contains("1 field Password"))
    #expect(box.sent[1].result.components(separatedBy: "Use act with do owner").count == 2)
}

// MARK: - The step limit

@Test @MainActor func waitsScrollsAndOwnerDoNotCountButClicksDo() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    desk.ownerWait = .seconds(30)
    box.reply = AgentReply(text: "Acted.", jpeg: Data([3]))
    for i in 0..<15 {
        ownerSend(desk, box, "w\(i)", ownerStep(1, .wait(0.1)))
        try await until { box.sent.last?.id == "w\(i)" }
        ownerSend(desk, box, "s\(i)", ownerStep(1, .scroll(down: true, pages: 1, mark: nil)))
        try await until { box.sent.last?.id == "s\(i)" }
        if i % 3 == 0 {
            ownerSend(desk, box, "o\(i)", ownerStep(1, .owner("solve the captcha")))
            try await until { box.sent.last?.id == "o\(i)" }
            #expect(box.sent.last?.result == "Tell the owner this and wait.")
        }
    }
    for i in 1...Agent.steps {
        ownerSend(desk, box, "c\(i)", ownerStep(1, .click(mark: i, double: false, right: false)))
        try await until { box.sent.last?.id == "c\(i)" }
        #expect(!(box.sent.last?.result.contains("lot of steps") ?? true), "click \(i)")
    }
    ownerSend(desk, box, "over", ownerStep(1, .click(mark: 99, double: false, right: false)))
    try await until { box.sent.last?.id == "over" }
    #expect(box.sent.last?.result.contains("lot of steps") == true)
    let clicks = box.acts.filter { if case .click = $0.act { return true } else { return false } }
    #expect(clicks.count == Agent.steps)
}

@Test @MainActor func everyDoneAndProvenPointGivesFifteenMoreActs() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box, todo: ["Fill name", "Submit"])
    defer { desk.stopped() }
    box.reply = AgentReply(text: "Acted.", jpeg: Data([3]))
    let click = AgentDo.click(mark: 1, double: false, right: false)
    ownerSend(desk, box, "a1", ownerStep(1, click))
    try await until { box.sent.last?.id == "a1" }
    ownerSend(desk, box, "a2", ownerStep(2, click))
    try await until { box.sent.last?.id == "a2" }
    #expect(desk.job?.todo.map(\.state) == [.done, .working])
    for i in 3...55 {
        ownerSend(desk, box, "a\(i)", ownerStep(2, click))
        try await until { box.sent.last?.id == "a\(i)" }
    }
    #expect(!(box.sent.last?.result.contains("lot of steps") ?? true))
    ownerSend(desk, box, "a56", ownerStep(2, click))
    try await until { box.sent.last?.id == "a56" }
    #expect(box.sent.last?.result.contains("lot of steps") == true)
}

@Test @MainActor func donePointsNeverRaiseTheLimitAboveOneHundredFifty() async throws {
    let todo = (1...10).map { "Point \($0)" }
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box, todo: todo)
    defer { desk.stopped() }
    box.reply = AgentReply(text: "Acted.", jpeg: Data([3]))
    let click = AgentDo.click(mark: 1, double: false, right: false)
    for point in 1...10 {
        ownerSend(desk, box, "p\(point)", ownerStep(point, click))
        try await until { box.sent.last?.id == "p\(point)" }
    }
    #expect(desk.job?.todo.filter { $0.state == .done }.count == 9)
    var allowed = 10
    while allowed < 200 {
        let id = "x\(allowed)"
        ownerSend(desk, box, id, ownerStep(10, click))
        try await until { box.sent.last?.id == id }
        if box.sent.last?.result.contains("lot of steps") == true { break }
        allowed += 1
    }
    #expect(allowed == AgentOwner.mostSteps)
    #expect(allowed == 150)
}

@Test @MainActor func aPointWhoseStepFailedGivesNoExtraActs() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box, todo: ["Open", "Type"])
    defer { desk.stopped() }
    let click = AgentDo.click(mark: 1, double: false, right: false)
    box.reply = AgentReply(text: "Nothing changed.", jpeg: Data([4]), stuck: true)
    ownerSend(desk, box, "s1", ownerStep(1, click))
    try await until { box.sent.last?.id == "s1" }
    box.reply = AgentReply(text: "Acted.", jpeg: Data([5]))
    ownerSend(desk, box, "a2", ownerStep(2, click))
    try await until { box.sent.last?.id == "a2" }
    #expect(desk.job?.todo.map(\.state) == [.working, .working])
    for i in 3...40 {
        ownerSend(desk, box, "a\(i)", ownerStep(2, click))
        try await until { box.sent.last?.id == "a\(i)" }
    }
    #expect(!(box.sent.last?.result.contains("lot of steps") ?? true))
    ownerSend(desk, box, "over", ownerStep(2, click))
    try await until { box.sent.last?.id == "over" }
    #expect(box.sent.last?.result.contains("lot of steps") == true)
}

@Test func aCaptchaIsNotTickedOrFilledEither() async throws {
    let captcha = ownerMark(2, "checkbox", "I'm not a robot", CGRect(x: 0.2, y: 0.3, width: 0.03, height: 0.05))
    let view = ownerView(marks: [captcha], window: "Form")
    for act in [AgentDo.tick(mark: 2, on: true), .fill("abc", mark: 2), .pick("abc", mark: 2)] {
        let pc = OwnerPC(), hand = makeOwnerHand(pc, OwnerSource([view]))
        _ = try await hand.look()
        let result = try await hand.perform(AgentStep(see: "", point: 1, act: act))
        #expect(result.end == .refused && result.say.contains("captcha"), "\(act)")
        #expect(pc.acts.isEmpty)
    }
}

@Test func theSmallPrintAboutACaptchaBlocksNothing() {
    let submit = ownerMark(3, "button", "Submit", CGRect(x: 0.2, y: 0.5, width: 0.1, height: 0.05))
    let whole = ownerView(marks: [submit], words: [ownerWord(1, "This site is protected by reCAPTCHA and the Google Privacy Policy", 200, 405, 420, 16)], window: "Form")
    #expect(AgentOwner.captchaRefusal(for: .click(mark: 3, double: false, right: false), marks: [3: submit], in: whole) == nil)
    let split = ownerView(marks: [submit], words: [ownerWord(1, "protected by", 200, 405, 80, 16), ownerWord(2, "reCAPTCHA", 285, 405, 70, 16)], window: "Form")
    #expect(AgentOwner.captchaRefusal(for: .click(mark: 3, double: false, right: false), marks: [3: submit], in: split) == nil)
}

@Test func postalCodesAreNoSecret() {
    for name in ["PIN code", "Pincode", "Zip code", "Postal code", "Promo code", "Country code"] { #expect(AgentOwner.secret("field", name) == nil, "\(name)") }
    #expect(AgentOwner.secret("field", "Verification code") == .code)
    #expect(AgentOwner.secret("field", "CVV") == .card)
}

@Test @MainActor func waitingLooksWithoutEndingTheOwnersTurn() async throws {
    let box = OwnerDeskBox(), desk = try await startOwnerDesk(box)
    defer { desk.stopped() }
    ownerSend(desk, box, "own", ownerStep(1, .owner("solve the captcha")))
    try await until { box.sent.count == 2 }
    ownerSend(desk, box, "w", ownerStep(1, .wait(1)))
    try await until { box.sent.count == 3 }
    #expect(desk.ownerTurn && desk.expectsOwnerHand)
    ownerSend(desk, box, "c", ownerStep(1, .press(KeyPress("tab")!)))
    try await until { box.sent.count == 4 }
    #expect(!desk.ownerTurn)
    // The hand that still leaves the mouse does not stop the job.
    #expect(desk.expectsOwnerHand)
}

@Test func aQuietLookKeepsTheNumbersSheKnows() async throws {
    let a = ownerView(marks: [ownerMark(3, "button", "Next", CGRect(x: 0.6, y: 0.8, width: 0.1, height: 0.05))], window: "Form", jpeg: "a")
    let b = ownerView(marks: [ownerMark(3, "button", "Delete", CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.05))], window: "Form", jpeg: "b")
    let hand = makeOwnerHand(OwnerPC(), OwnerSource([a, b, b, b]))
    _ = try await hand.look()
    _ = try await hand.quietLook()
    #expect(await hand.current?.marks.first?.name == "Next")
}


// MARK: Captcha keys and financial PINs

@Test func captchaRefusesSpaceEnterAndUnmarkedTyping() {
    let captcha = ownerMark(2, "checkbox", "I'm not a robot", CGRect(x: 0.2, y: 0.3, width: 0.03, height: 0.05))
    let outside = ownerMark(3, "field", "Name", CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.06))
    let view = ownerView(marks: [captcha, outside], window: "Form")
    let space = AgentDo.press(KeyPress("space")!), enter = AgentDo.press(KeyPress("enter")!)
    for act in [space, enter, .type("hello", mark: nil, enter: false), .type("hello", mark: nil, enter: true)] {
        let why = AgentOwner.captchaRefusal(for: act, marks: [:], in: view)
        #expect(why?.contains("captcha") == true && why?.contains("box number") == true, "\(act): \(why ?? "nil")")
        #expect(why?.contains("do owner") == true)
    }
    // Other keys and a marked field outside the captcha stay as they are.
    #expect(AgentOwner.captchaRefusal(for: .press(KeyPress("tab")!), marks: [:], in: view) == nil)
    #expect(AgentOwner.captchaRefusal(for: .type("hello", mark: 3, enter: false), marks: [3: outside], in: view) == nil)
    // A marked field on the captcha is still the owner's.
    #expect(AgentOwner.captchaRefusal(for: .type("hello", mark: 2, enter: false), marks: [2: captcha], in: view) != nil)
    // No captcha on the page: nothing changes.
    let plain = ownerView(marks: [outside], window: "Form")
    #expect(AgentOwner.captchaRefusal(for: space, marks: [:], in: plain) == nil)
    #expect(AgentOwner.captchaRefusal(for: .type("hello", mark: nil, enter: false), marks: [:], in: plain) == nil)
}

@Test func captchaHeadingsAreNoCaptchaForKeysButRealChallengesAre() {
    let space = AgentDo.press(KeyPress("space")!), enter = AgentDo.press(KeyPress("enter")!)
    let unmarked = AgentDo.type("hello", mark: nil, enter: false)
    for heading in ["What is a CAPTCHA?", "About reCAPTCHA", "How captchas work"] {
        let view = ownerView(words: [ownerWord(1, heading, 200, 300, 300, 20)], window: "Help")
        #expect(AgentOwner.captchaRefusal(for: space, marks: [:], in: view) == nil, "\(heading)")
        #expect(AgentOwner.captchaRefusal(for: enter, marks: [:], in: view) == nil, "\(heading)")
        #expect(AgentOwner.captchaRefusal(for: unmarked, marks: [:], in: view) == nil, "\(heading)")
    }
    for challenge in ["I'm not a robot", "Verify you are human", "Enter the characters you see", "Type the captcha",
                      "Slide to verify", "Ich bin kein Roboter", "No soy un robot"] {
        let view = ownerView(words: [ownerWord(1, challenge, 200, 300, 300, 20)], window: "Form")
        #expect(AgentOwner.captchaRefusal(for: space, marks: [:], in: view) != nil, "\(challenge)")
        #expect(AgentOwner.captchaRefusal(for: unmarked, marks: [:], in: view) != nil, "\(challenge)")
    }
    let field = Control(id: 1, kind: "edit", name: "CAPTCHA", box: CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.06))
    let withField = ownerView(window: "Form", controls: [field])
    #expect(AgentOwner.captchaRefusal(for: space, marks: [:], in: withField) != nil)
    let helpButton = Control(id: 2, kind: "button", name: "About reCAPTCHA", box: CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.06))
    let withHelp = ownerView(window: "Help", controls: [helpButton])
    #expect(AgentOwner.captchaRefusal(for: space, marks: [:], in: withHelp) == nil)
    // A click on the heading is still refused as before.
    let box = CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.06)
    let mark = ownerMark(1, "text", "What is a CAPTCHA?", box)
    let clickView = ownerView(marks: [mark], words: [ownerWord(1, "What is a CAPTCHA?", 200, 300, 300, 20)], window: "Help")
    #expect(AgentOwner.captchaRefusal(for: .click(mark: 1, double: false, right: false), marks: [1: mark], in: clickView) != nil)
}

@Test func financialPinsAreTheOwnersToType() {
    for name in ["Card PIN", "ATM PIN", "debit PIN", "bank PIN", "UPI PIN", "Debit card PIN"] {
        #expect(AgentOwner.secret("field", name) != nil, "\(name)")
        let view = ownerView(marks: [ownerMark(1, "field", name)], window: "Bank")
        #expect(AgentHand.passwordRefusal(in: view, mark: view.marks.first) != nil, "\(name)")
    }
    for name in ["PIN code", "Pincode", "Zip code", "Postal code"] {
        #expect(AgentOwner.secret("field", name) == nil, "\(name)")
    }
}

@Test func secretFieldsInOtherLanguagesAreTheOwners() {
    for name in ["Mot de passe", "Contraseña", "Senha", "Code de vérification", "Código de verificación", "Código de verificação",
                 "Codice di verifica", "Numéro de carte", "Número de tarjeta", "Número do cartão", "Numero della carta"] {
        #expect(AgentOwner.secret("edit", name) != nil, "\(name)")
    }
    for name in ["Code postal", "Código postal", "Carte", "Nombre"] { #expect(AgentOwner.secret("edit", name) == nil, "\(name)") }
}

@Test func captchaTypingPromptsNeedARealCaptchaSign() {
    for phrase in ["Enter the characters you see", "Type the characters shown above",
                   "Type the text you see in the image", "Enter the letters in the picture",
                   "Enter the security characters", "Escribe los caracteres que ves",
                   "Saisissez les caracteres que vous voyez", "Digite os caracteres que voce ve",
                   "Digita i caratteri che vedi", "Geben Sie die Zeichen ein, die Sie sehen"] {
        #expect(AgentOwner.isCaptchaPrompt(phrase), "\(phrase)")
    }
    for phrase in ["Copy text", "Type text", "Enter text here", "Enter text", "Write text",
                   "Enter the text of your message", "Type a word", "Enter numbers", "Enter the numbers",
                   "Enter letters", "Escribe los caracteres", "Saisissez les caracteres",
                   "Digite os caracteres", "Digita i caratteri", "Geben Sie die Zeichen ein", "zeichen eingeben"] {
        #expect(!AgentOwner.isCaptchaPrompt(phrase), "\(phrase)")
    }
}
