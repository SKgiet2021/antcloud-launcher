import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let screen = CGSize(width: 1280, height: 720)

private func mark(_ number: Int, _ kind: String = "button", _ name: String = "", x: CGFloat = 0.2, y: CGFloat = 0.4, w: CGFloat = 0.1, h: CGFloat = 0.1) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h))
}

private func makeView(_ marks: [AgentMark] = [], words: [String] = [], window: String? = nil, controls: [Control] = [], jpeg: String = "a") -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: screen, words: list, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class FakePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ text: String) { lock.withLock { _acts.append(text) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.2f,%.2f %@ x%d", point.x, point.y, button.rawValue, count))
    }
    func hover(_ point: CGPoint) async throws {
        note(String(format: "hover %.2f,%.2f", point.x, point.y))
    }
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {
        note(String(format: "drag %.2f,%.2f -> %.2f,%.2f", a.x, a.y, b.x, b.y))
    }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {
        note(String(format: "scroll %@ %d at %.2f,%.2f", down ? "down" : "up", notches, point.x, point.y))
    }
    func type(_ text: String) async throws { note("type \(text)") }
    private let cancelAfter: Int?
    init(cancelAfter: Int? = nil) { self.cancelAfter = cancelAfter }
    func press(_ keys: KeyPress) async throws {
        note("press \(keys.text)")
        if acts.count == cancelAfter { withUnsafeCurrentTask { $0?.cancel() } }
    }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class FakeHelper: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var _commands: [Command] = []
    private var _lists: HelperLists
    private var later: [HelperLists] = []
    private let _controls: ControlList?
    init(lists: HelperLists = HelperLists(), controls: ControlList? = nil) {
        _lists = lists; _controls = controls
    }
    var commands: [Command] { lock.withLock { _commands } }
    func setLists(_ lists: HelperLists) { lock.withLock { _lists = lists } }
    func thenList(_ lists: [HelperLists]) { lock.withLock { later = lists } }
    func lists() async throws -> HelperLists {
        lock.withLock {
            let answer = _lists
            if !later.isEmpty { _lists = later.removeFirst() }
            return answer
        }
    }
    func controls() async throws -> ControlList? { _controls }
    func run(_ command: Command) async throws -> String {
        lock.withLock { _commands.append(command) }
        return "Done."
    }
}

private final class SightSource: @unchecked Sendable {
    private let lock = NSLock()
    private let views: [AgentView]
    private var used = 0
    init(_ views: [AgentView]) { self.views = views }
    var looks: Int { lock.withLock { used } }
    func next() -> AgentView {
        lock.withLock {
            let pick = views[min(used, views.count - 1)]
            used += 1
            return pick
        }
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSinceReferenceDate: 1000)
    func now() -> Date { lock.withLock { time } }
    func advance(_ seconds: Double) { lock.withLock { time = time.addingTimeInterval(seconds) } }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var _bars: [String] = []
    private var _asked: [(step: Step, why: String)] = []
    var bars: [String] { lock.withLock { _bars } }
    var asked: [(step: Step, why: String)] { lock.withLock { _asked } }
    func bar(_ text: String) { lock.withLock { _bars.append(text) } }
    func ask(_ step: Step, _ why: String) { lock.withLock { _asked.append((step, why)) } }
}

private func fastTimings(open: Double = 0.08) -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.open = open; t.openPoll = 0.01
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func makeHand(
    pc: FakePC, helper: FakeHelper?, source: SightSource,
    clock: TestClock = TestClock(), log: Log = Log(), yes: Bool = true,
    timings: AgentHand.Timings = fastTimings(), ownerWords: String = "",
    reply: ApprovalReply? = nil
) -> AgentHand {
    let answerClosure: (@Sendable (Step, String) async -> ApprovalReply)? = reply.map { value in
        { @Sendable step, why in log.ask(step, why); return value }
    }
    return AgentHand(
        pc: pc, helper: helper,
        on: { log.bar($0) },
        approve: { step, why in log.ask(step, why); return yes },
        answer: answerClosure,
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { clock.now() },
        timings: timings,
        ownerWords: { ownerWords }
    )
}

private func step(_ act: AgentDo) -> AgentStep { AgentStep(see: "", point: 1, act: act) }

private func withProof(_ sentence: String, _ before: AgentView, _ after: AgentView) -> String {
    let proof = AgentEyes.difference(before, after).trimmingCharacters(in: .whitespacesAndNewlines)
    return proof.isEmpty ? sentence : sentence + " " + proof
}

// MARK: Click

@Test func clickHitsTheMiddleOfTheNumber() async throws {
    let pc = FakePC()
    let before = makeView([mark(7, "button", "Save", x: 0.2, y: 0.4)], jpeg: "a")
    let after = makeView([mark(7, "button", "Save", x: 0.2, y: 0.4)], words: ["Saved"], jpeg: "b")
    let log = Log()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, before, after, after]), log: log)
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.say == withProof("Clicked 7, Save.", before, after))
    #expect(result.changed)
    #expect(pc.acts == ["click 0.25,0.45 left x1"])
    #expect(log.bars == ["Click \"Save\""])
}

@Test func rightClickAndDoubleClickUseTheMiddle() async throws {
    let pc = FakePC()
    let before = makeView([mark(3, "button", "Play", x: 0.2, y: 0.2)], jpeg: "a")
    let after = makeView([], words: ["Menu"], jpeg: "b")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, before, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 3, double: false, right: true)))
    #expect(result.say == withProof("Right-clicked 3, Play.", before, after))
    #expect(pc.acts == ["click 0.25,0.25 right x1"])

    let pc2 = FakePC()
    let hand2 = makeHand(pc: pc2, helper: nil, source: SightSource([before, before, after, after]))
    _ = try await hand2.look()
    let result2 = try await hand2.perform(step(.click(mark: 3, double: true, right: false)))
    #expect(result2.say == withProof("Double-clicked 3, Play.", before, after))
    #expect(pc2.acts == ["click 0.25,0.25 left x2"])
}

@Test func unknownNumberLooksFreshAndCant() async throws {
    let pc = FakePC()
    let before = makeView([mark(7, "button", "Save")], jpeg: "a")
    let fresh = makeView([mark(7, "button", "Save")], jpeg: "b")
    let source = SightSource([before, fresh])
    let hand = makeHand(pc: pc, helper: nil, source: source)
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 14, double: false, right: false)))
    #expect(result.end == .cant)
    #expect(result.say == "There is no number 14 in the newest picture.")
    #expect(result.view?.jpeg == fresh.jpeg)
    #expect(source.looks == 2)
    #expect(pc.acts.isEmpty)
}

@Test func staleViewFindsTheSameMarkAtItsNewPlace() async throws {
    let pc = FakePC()
    let clock = TestClock()
    let old = makeView([mark(7, "button", "Save", x: 0.2, y: 0.4)], jpeg: "a")
    let fresh = makeView([mark(2, "button", "Save", x: 0.3, y: 0.4)], jpeg: "b")
    let after = makeView([mark(2, "button", "Save", x: 0.3, y: 0.4)], words: ["Saved"], jpeg: "c")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([old, fresh, after]), clock: clock)
    _ = try await hand.look()
    clock.advance(2.0)
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.say == withProof("Clicked 7, Save.", fresh, after))
    #expect(pc.acts == ["click 0.35,0.45 left x1"])
}

@Test func staleViewCantsWhenTheMarkIsGone() async throws {
    let pc = FakePC()
    let clock = TestClock()
    let old = makeView([mark(7, "button", "Save", x: 0.2, y: 0.4)], jpeg: "a")
    let fresh = makeView([mark(7, "button", "Save", x: 0.8, y: 0.8)], jpeg: "b")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([old, fresh]), clock: clock)
    _ = try await hand.look()
    clock.advance(2.0)
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .cant)
    #expect(result.say == "I can't find number 7 again. There is no clear target there now.")
    #expect(result.view?.jpeg == fresh.jpeg)
    #expect(pc.acts.isEmpty)
}

@Test func freshLookPrecedesTheClickAndTwoSettlingLooksFollow() async throws {
    let pc = FakePC()
    let before = makeView([mark(7, "button", "Save")], jpeg: "a")
    let after = makeView([mark(7, "button", "Save")], words: ["Saved"], jpeg: "b")
    let source = SightSource([before, before, after, after])
    let hand = makeHand(pc: pc, helper: nil, source: source)
    _ = try await hand.look()
    _ = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    // The pictured number, the check just before input, then two settling looks.
    #expect(source.looks == 4)
}

// MARK: Type

@Test func typeWithoutMarkTwiceNeedsNoClick() async throws {
    let pc = FakePC()
    let view = makeView(words: ["hello"], jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
    _ = try await hand.look()
    let first = try await hand.perform(step(.type("hello", mark: nil, enter: false)))
    let second = try await hand.perform(step(.type(" world", mark: nil, enter: false)))
    #expect(first.end == .did && second.end == .did)
    #expect(pc.acts == ["type hello", "type  world"])
}

@Test func typeWithMarkClicksItFirst() async throws {
    let pc = FakePC()
    let before = makeView([mark(5, "field", "Search", x: 0.1, y: 0.1, w: 0.5, h: 0.08)], jpeg: "a")
    let after = makeView([mark(5, "field", "Search", x: 0.1, y: 0.1, w: 0.5, h: 0.08)], words: ["hello"], jpeg: "b")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, before, before, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.type("hello", mark: 5, enter: false)))
    #expect(result.end == .did)
    #expect(result.say == withProof("Typed \"hello\" in 5, Search. I can read it on the screen.", before, after))
    #expect(pc.acts == ["click 0.35,0.14 left x1", "type hello"])
}

@Test func theNextPartOfATextNeedsNoSecondClick() async throws {
    let pc = FakePC()
    let view = makeView([mark(5, "document", "Page 1", x: 0.1, y: 0.1, w: 0.5, h: 0.6)], words: ["one", "two"], jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
    _ = try await hand.look()
    _ = try await hand.perform(step(.type("one", mark: 5, enter: false)))
    _ = try await hand.perform(step(.type("two", mark: 5, enter: false)))
    #expect(pc.acts == ["click 0.35,0.40 left x1", "type one", "type two"])
    // Any other act may have moved the cursor.
    _ = try await hand.perform(step(.press(KeyPress("up")!, times: 1)))
    _ = try await hand.perform(step(.type("two", mark: 5, enter: false)))
    #expect(pc.acts.suffix(2) == ["click 0.35,0.40 left x1", "type two"])
}

@Test func aSmallFieldIsClickedForEveryText() async throws {
    let pc = FakePC()
    let view = makeView([mark(5, "field", "Day", x: 0.1, y: 0.1, w: 0.1, h: 0.05)], words: ["one", "two"], jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
    _ = try await hand.look()
    _ = try await hand.perform(step(.type("one", mark: 5, enter: false)))
    _ = try await hand.perform(step(.type("two", mark: 5, enter: false)))
    #expect(pc.acts.filter { $0.hasPrefix("click") }.count == 2)
}

@Test func explorerShowsExactlyThisFolder() {
    #expect(AgentHand.showsFolder("Pictures - File Explorer", "Pictures"))
    #expect(AgentHand.showsFolder("Pictures and 2 more tabs - File Explorer", "Pictures"))
    #expect(AgentHand.showsFolder("Pictures", "Pictures"))
    #expect(AgentHand.showsFolder("C:\\Users\\Me\\Pictures - File Explorer", "Pictures"))
    #expect(!AgentHand.showsFolder("Pictures 2025 - File Explorer", "Pictures"))
    #expect(!AgentHand.showsFolder("Holiday Pictures - File Explorer", "Pictures"))
    #expect(!AgentHand.showsFolder("Pictures - Notepad", "Pictures"))
}

@Test func lineBreaksAreTypedAsLineBreaks() async throws {
    let pc = FakePC()
    let view = makeView(jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.type("one\ntwo", mark: nil, enter: false)))
    #expect(result.end == .did)
    #expect(pc.acts == ["type one\ntwo"])
}

@Test func tooLongTextIsRefusedBeforeTyping() async throws {
    let pc = FakePC()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView()]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.type(String(repeating: "a", count: 6001), mark: nil, enter: false)))
    #expect(result.end == .cant)
    #expect(pc.acts.isEmpty)
}

@Test func agentPasswordFieldsAreNeverTyped() async throws {
    let pc = FakePC()
    let field = Control(id: 1, kind: "edit", name: "Password", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let signIn = makeView(words: ["Sign in"], window: "Sign in", controls: [field], jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([signIn]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.type("secret", mark: nil, enter: false)))
    #expect(result.end == .refused)
    #expect(result.say == "Passwords are for the owner to type. Use act with do owner (do=owner) and tell the owner what to do.")
    #expect(pc.acts.isEmpty)

    let markPC = FakePC()
    let marked = makeView([mark(1, "field", "Password", x: 0.1, y: 0.1, w: 0.4, h: 0.08)], jpeg: "a")
    let markedHand = makeHand(pc: markPC, helper: nil, source: SightSource([marked]))
    _ = try await markedHand.look()
    let result2 = try await markedHand.perform(step(.type("secret", mark: 1, enter: false)))
    #expect(result2.end == .refused)
    #expect(result2.say == "Passwords are for the owner to type. Use act with do owner (do=owner) and tell the owner what to do.")
    #expect(markPC.acts.isEmpty)

    let underPC = FakePC()
    let email = Control(id: 1, kind: "edit", name: "Password", box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.08))
    let over = makeView([mark(1, "field", "Email", x: 0.1, y: 0.1, w: 0.4, h: 0.08)], controls: [email], jpeg: "a")
    let underHand = makeHand(pc: underPC, helper: nil, source: SightSource([over]))
    _ = try await underHand.look()
    let result3 = try await underHand.perform(step(.type("secret", mark: 1, enter: false)))
    #expect(result3.end == .refused)
    #expect(underPC.acts.isEmpty)
}

// MARK: Guard

@Test func riskyClickAsksAndGoesOnAfterYes() async throws {
    let pc = FakePC()
    let before = makeView([mark(4, "button", "Delete", x: 0.2, y: 0.2)], jpeg: "a")
    let fresh = makeView([mark(4, "button", "Delete", x: 0.2, y: 0.2)], jpeg: "a")
    let after = makeView(words: ["Deleted"], jpeg: "b")
    let log = Log()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, before, fresh, after, after]), log: log, yes: true)
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 4, double: false, right: false)))
    #expect(result.end == .did)
    #expect(result.say == withProof("Clicked 4, Delete.", fresh, after))
    #expect(log.asked.count == 1 && log.asked[0].why == "This can delete something.")
    #expect(pc.acts == ["click 0.25,0.25 left x1"])
}

@Test func riskyClickNoFromOwnerStopsIt() async throws {
    let pc = FakePC()
    let before = makeView([mark(4, "button", "Delete", x: 0.2, y: 0.2)], jpeg: "a")
    let log = Log()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before]), log: log, yes: false)
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 4, double: false, right: false)))
    #expect(result.end == .refused)
    #expect(result.say == "The owner said no.")
    #expect(log.asked.count == 1 && log.asked[0].why == "This can delete something.")
    #expect(pc.acts.isEmpty)
}

@Test func guardNeverRefusesWithoutAsking() async throws {
    let pc = FakePC()
    let before = makeView([mark(9, "button", "Close Antcloud", x: 0.2, y: 0.2)], jpeg: "a")
    let log = Log()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before]), log: log)
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 9, double: false, right: false)))
    #expect(result.end == .refused)
    #expect(result.say.contains("Antcloud's own programs"))
    #expect(log.asked.isEmpty)
    #expect(pc.acts.isEmpty)
}

@Test func typingACommandIsCheckedByTheGuard() async throws {
    let pc = FakePC()
    let browser = makeView(words: ["Search"], window: "Inbox - Gmail - Google Chrome", jpeg: "a")
    let log = Log()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([browser]), log: log, yes: false)
    _ = try await hand.look()
    let result = try await hand.perform(step(.type("del x", mark: nil, enter: true)))
    #expect(result.end == .refused)
    #expect(result.say == "The owner said no.")
    #expect(log.asked.count == 1 && log.asked[0].why == "This runs a command.")
    #expect(pc.acts.isEmpty)
}

@Test func nothingChangedIsSaidPlainly() async throws {
    let pc = FakePC()
    let view = makeView([mark(7, "button", "Save", x: 0.2, y: 0.4)], jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    #expect(result.end == .did)
    #expect(!result.changed)
    #expect(result.say == "Clicked 7, Save. Nothing has changed yet. The site may be slow: use wait and look before you click it again.")
    #expect(pc.acts == ["click 0.25,0.45 left x1"])
}

// MARK: Open and close

@Test func openWaitsForTheWindowAndAChange() async throws {
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
    let base = makeView(words: ["Desktop"], jpeg: "a")
    let front = makeView([mark(1, "text", "Untitled - Notepad")], window: "Untitled - Notepad", jpeg: "b")
    let settled = makeView([mark(1, "text", "Untitled - Notepad")], words: ["Hello"], window: "Untitled - Notepad", jpeg: "c")
    let log = Log()
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([base, base, front, settled, settled]), log: log)
    _ = try await hand.look()
    let result = try await hand.perform(step(.open("Notepad")))
    #expect(result.end == .did)
    #expect(result.say == withProof("Opened Notepad.", base, settled))
    #expect(result.view?.jpeg == settled.jpeg)
    #expect(result.changed)
    #expect(helper.commands == [Command(act: "open_app", name: "Notepad")])
    #expect(log.bars == ["Open Notepad"])
}

@Test func openTooSlowSaysItWasStartedOnly() async throws {
    let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
    let base = makeView(words: ["Desktop"], jpeg: "a")
    let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([base]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.open("Notepad")))
    #expect(result.end == .did)
    #expect(!result.changed)
    #expect(result.say == "Notepad was started, but I can't confirm its window yet. Nothing changed on the screen.")
    #expect(helper.commands == [Command(act: "open_app", name: "Notepad")])
}

@Test func openWithoutHelperCantsPlainly() async throws {
    let pc = FakePC()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView()]))
    _ = try await hand.look()
    let result = try await hand.perform(step(.open("Notepad")))
    #expect(result.end == .cant)
    #expect(result.say == "Click it in the picture: the start menu or the taskbar.")
    #expect(pc.acts.isEmpty)
}

@Test func agentClosingAGameAsksAboutProgress() async throws {
    let pc = FakePC()
    let helper = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"]))
    let log = Log()
    let desktop = makeView(words: ["Desktop"], window: "Desktop", jpeg: "a")
    let hand = makeHand(pc: pc, helper: helper, source: SightSource([desktop]), log: log, yes: false)
    let result = try await hand.perform(step(.close("Harbor Lights")))
    #expect(result.end == .refused)
    #expect(result.say == "The owner said no.")
    #expect(log.asked.count == 1 && log.asked[0].why == "The game may not have saved your progress.")
    #expect(pc.acts.isEmpty && helper.commands.isEmpty)
}

@Test func closingWithKeysAsksLikeClosingByName() async throws {
    for (window, why) in [
        ("Harbor Lights", "The game may not have saved your progress."),
        ("Setup - Editor", SpokenTrust.plainClose),
    ] {
        let pc = FakePC(), log = Log()
        let helper = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: [window]))
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: window, jpeg: "a")]), log: log, yes: false)
        let result = try await hand.perform(step(.press(try #require(KeyPress("alt+f4")), times: 1)))
        #expect(result.end == .refused && pc.acts.isEmpty)
        #expect(log.asked.map(\.why) == [why])
    }
}

// MARK: One after the other and cancellation

@Test func twoStepsAtOnceKeepOrder() async throws {
    let pc = FakePC()
    let view = makeView(jpeg: "a")
    let log = Log()
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]), log: log)
    _ = try await hand.look()
    let first = Task { try await hand.perform(step(.type("first", mark: nil, enter: false))) }
    try await Task.sleep(for: .milliseconds(30))
    let second = Task { try await hand.perform(step(.type("second", mark: nil, enter: false))) }
    _ = try await first.value
    _ = try await second.value
    #expect(pc.acts == ["type first", "type second"])
    #expect(log.bars == ["Type \"first\"", "Type \"second\""])
}

@Test func cancellationStopsBeforeTheAction() async throws {
    let pc = FakePC()
    let before = makeView([mark(7, "button", "Save")], jpeg: "a")
    let hand = makeHand(pc: pc, helper: nil, source: SightSource([before]))
    _ = try await hand.look()
    let task = Task<AgentResult, any Error> {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await hand.perform(step(.click(mark: 7, double: false, right: false)))
    }
    do {
        _ = try await task.value
        Issue.record("clicked after cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("wrong error: \(error)")
    }
    #expect(pc.acts.isEmpty)
}

@Test func aMovedMarkIsOnlyFollowedWhenThereIsOneLikeIt() {
    func mark(_ n: Int, _ name: String, _ y: CGFloat) -> AgentMark { AgentMark(number: n, kind: "button", name: name, box: CGRect(x: 0.5, y: y, width: 0.05, height: 0.03)) }
    func view(_ marks: [AgentMark]) -> AgentView { AgentView(jpeg: Data(), marks: marks, window: nil, sight: Sight(jpeg: Data(), size: CGSize(width: 1280, height: 720), words: [], thumb: [])) }
    let old = mark(3, "Delete", 0.40)
    // A new row pushed the list down: which Delete was meant is no longer sure.
    #expect(AgentHand.sameMark(old, in: view([mark(1, "Delete", 0.36), mark(2, "Delete", 0.44)])) == nil)
    #expect(AgentHand.sameMark(old, in: view([mark(1, "Delete", 0.36), mark(2, "Delete", 0.40)]))?.number == 2)
    #expect(AgentHand.sameMark(old, in: view([mark(7, "Delete", 0.45)]))?.number == 7)
    #expect(AgentHand.sameMark(mark(1, "Dark mode", 0.4), in: view([mark(2, "Dark mode.", 0.4)]))?.number == 2)
    #expect(AgentHand.sameMark(old, in: view([mark(1, "Archive", 0.40)])) == nil)
}

private func chain(_ act: AgentDo, _ then: AgentDo...) -> AgentStep {
    AgentStep(see: "", point: 1, act: act, then: then)
}

struct AgentHandTests {
    @Test func reuseIncludesMinimizedGamesAndMixedLists() async throws {
        let title = "Counter-Strike 2"
        let helper = FakeHelper(lists: HelperLists(games: [title], windows: ["Mail"], states: [
            WindowState(title: title, state: "minimized")
        ]))
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView(window: "Mail"), makeView(window: title)]))
        let result = try await hand.perform(step(.open("cs2")))
        #expect(result.end == .did)
        #expect(helper.commands == [Command(act: "show_window", name: title)])
    }

    @Test func chooseFrontBrowserOrFirstAndCount() async throws {
        let a = "Inbox – Google Chrome", b = "Search - Profile 1 - Google Chrome"
        for front in [true, false] {
            let lists = HelperLists(apps: ["Google Chrome"], windows: [a, b, "Chrome - Mozilla Firefox"], states: [
                WindowState(title: a, state: "normal"), WindowState(title: b, state: "full", front: front)
            ])
            let helper = FakeHelper(lists: lists)
            let target = front ? b : a
            let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView(window: front ? b : "Mail"), makeView(window: target)]))
            let result = try await hand.perform(step(.open("Chrome")))
            #expect(result.end == .did)
            #expect(result.say.contains("2 windows"))
            #expect(helper.commands == [Command(act: "show_window", name: target)])
        }
    }

    @Test func callerCanForceAnotherGame() async throws {
        let lists = HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"])
        let helper = FakeHelper(lists: lists)
        helper.thenList([HelperLists(windows: ["Harbor Lights", "Harbor Lights"])])
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView(window: "Harbor Lights")]))
        let result = try await hand.perform(step(.open("Harbor Lights", fresh: true)))
        #expect(helper.commands == [Command(act: "open_game", name: "Harbor Lights")])
        #expect(result.say.contains("Opened Harbor Lights") && result.say.contains("2 windows"))
    }

    @Test func lateLocalizedWindowIsBroughtForward() async throws {
        let base = HelperLists(apps: ["Notepad"], windows: ["Notepad - Google Chrome"])
        let title = "Unbenannt – Editor"
        let helper = FakeHelper(lists: base)
        helper.thenList([base, base, HelperLists(windows: [title]), HelperLists(windows: [title])])
        let browser = makeView(window: base.windows[0])
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([browser, browser, browser, browser, makeView(window: title)]),
                            timings: fastTimings(open: 0.3))
        let result = try await hand.perform(step(.open("Notepad")))
        #expect(helper.commands == [Command(act: "open_app", name: "Notepad"), Command(act: "show_window", name: title)])
        #expect(result.say.contains("Opened Notepad"))
        #expect(result.view?.window == title)
    }

    @Test func changedCounterKeepsOnlyTheSameControl() async throws {
        let old = mark(1, "button", "Inbox (9)")
        let next = mark(8, "button", "Inbox (10)")
        let fresh = makeView([next], controls: [Control(id: 3, kind: "button", name: next.name, box: next.box)], jpeg: "b")
        let pc = FakePC(), clock = TestClock()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView([old]), fresh, makeView(jpeg: "c")]), clock: clock)
        _ = try await hand.look()
        clock.advance(1)
        let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(result.end == .did)
        #expect(pc.acts.count == 1)
        #expect(AgentHand.sameMark(mark(1, "text", "Inbox (9)"), in: makeView([mark(2, "text", next.name)])) == nil)
        #expect(AgentHand.sameMark(old, in: makeView([mark(2, "button", next.name, x: 0.25)])) == nil)
        #expect(AgentHand.sameMark(mark(1, "button", "Archive"), in: makeView([mark(1, "button", "Unarchive")])) == nil)
    }

    @Test func replacementAndApprovalSwitchStopTheClick() async throws {
        for replacement in [makeView([mark(3, "button", "Send")], window: "Mail"),
                            makeView([mark(4, "button", "Delete")], window: "Other")] {
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView([mark(1, "button", "Delete")], window: "Mail"), replacement]))
            let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
            #expect(result.end == .cant)
            #expect(pc.acts.isEmpty)
            #expect(result.say.contains(replacement.window == "Mail" ? "Send" : "Other"))
        }
    }

    @Test func repeatedPressAsksOnceForTheWholeCount() async throws {
        let pc = FakePC(), log = Log()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView(window: "Mail")]), log: log)
        let result = try await hand.perform(step(.press(KeyPress("delete")!, times: 3)))
        #expect(result.end == .did)
        #expect(pc.acts == Array(repeating: "press delete", count: 3))
        #expect(log.asked.count == 1)
        #expect(log.asked.first?.step.say.contains("3 times") == true)
        for count in [0, 31] {
            let bad = try await hand.perform(step(.press(KeyPress("a")!, times: count)))
            #expect(bad.end == .cant)
        }
        #expect(pc.acts.count == 3)
    }

    @Test func cancellationInsideSecondPressStopsRepeats() async throws {
        let pc = FakePC(cancelAfter: 2)
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView()]))
        let task = Task { try await hand.perform(step(.press(KeyPress("ctrl+a")!, times: 30))) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(pc.acts == ["press ctrl+a", "press ctrl+a"])
    }

    @Test func hoverRevealsANewMark() async throws {
        let pc = FakePC(), before = makeView([mark(3, "link", "Menu")])
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, makeView([mark(1, "menu", "File")], jpeg: "b")]))
        let result = try await hand.perform(step(.hover(mark: 3)))
        #expect(pc.acts == ["hover 0.25,0.45"])
        #expect(result.view?.marks.first?.name == "File")
    }

    @Test func slideLooksAgainAndUsesTheActualBar() async throws {
        let pc = FakePC()
        let old = mark(3, "slider", "Timeline", x: 0.2, y: 0.4, w: 0.6, h: 0.04)
        let bar = Control(id: 2, kind: "slider", name: old.name, box: CGRect(x: 0.1, y: 0.41, width: 0.8, height: 0.02))
        let revealed = makeView([mark(5, "slider", old.name, x: 0.1, y: 0.41, w: 0.8, h: 0.02)], controls: [bar])
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView([old]), revealed]))
        let result = try await hand.perform(step(.slide(mark: 3, percent: 25)))
        #expect(result.end == .did)
        #expect(pc.acts == ["hover 0.50,0.42", "click 0.30,0.42 left x1"])
        let vertical = makeView([mark(1, "slider", "Volume", x: 0.1, y: 0.2, w: 0.04, h: 0.6)])
        let other = makeHand(pc: pc, helper: nil, source: SightSource([vertical]))
        _ = try await other.perform(step(.slide(mark: 1, percent: 25)))
        #expect(pc.acts.last == "click 0.12,0.65 left x1")
    }

    @Test func slideDoesNotClickTextOrAReplacement() async throws {
        for kind in ["button", "text", "slider"] {
            let pc = FakePC()
            let before = makeView([mark(3, kind, "Timeline", w: 0.6, h: 0.03)])
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, makeView([mark(1, "button", "Buy", w: 0.6, h: 0.03)])]))
            let result = try await hand.perform(step(.slide(mark: 3, percent: 50)))
            #expect(result.end == .cant)
            #expect(!pc.acts.contains { $0.hasPrefix("click") })
            #expect(result.say.contains(kind == "slider" ? "Buy" : "slider"))
        }
    }

    @Test func placeOnlyTakesKnownPlaces() async throws {
        let helper = FakeHelper()
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView()]))
        _ = try await hand.perform(step(.place(nil, "top_left")))
        _ = try await hand.perform(step(.place("Mail", "right")))
        let bad = try await hand.perform(step(.place("Mail", "other")))
        #expect(bad.end == .cant)
        #expect(helper.commands == [Command(act: "place_window", place: "top_left"), Command(act: "place_window", name: "Mail", place: "right")])
        let absent = makeHand(pc: FakePC(), helper: nil, source: SightSource([makeView()]))
        let result = try await absent.perform(step(.place(nil, "minimize")))
        #expect(result.say.contains("helper") && result.say.contains("win+down") && result.say.contains("win+up"))
    }

    @Test func chainChecksGuardAgainAndListsSkippedSteps() async throws {
        let pc = FakePC(), log = Log()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView(window: "Mail")]), log: log, yes: false)
        let result = try await hand.perform(chain(.press(KeyPress("down")!), .press(KeyPress("delete")!), .type("later", mark: nil, enter: false)))
        #expect(result.end == .refused)
        #expect(log.asked.count == 1)
        #expect(result.say.split(separator: "\n").count == 3)
        #expect(result.say.contains("owner said no"))
        #expect(pc.acts == ["press down"])
    }

    @Test func invalidChainStopsBeforeTheFirstStep() async throws {
        let pc = FakePC(), act = AgentDo.press(KeyPress("a")!)
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView(window: "Notes")]))
        for tail in [[act, .type("x", mark: 1, enter: false)], [.hover(mark: 2)], [.scroll(down: true, pages: 1, mark: 2)], Array(repeating: act, count: 6)] {
            let result = try await hand.perform(AgentStep(see: "", point: 1, act: act, then: tail))
            #expect(result.end != .did)
        }
        #expect(pc.acts.isEmpty)
    }

    @Test func popupStopsTheChainBeforeTyping() async throws {
        let pc = FakePC(), popup = makeView(window: "Unexpected", jpeg: "b")
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView(window: "Notes"), popup]))
        let result = try await hand.perform(chain(.press(KeyPress("tab")!), .type("private", mark: nil, enter: false)))
        #expect(result.end == .cant)
        #expect(result.view?.window == popup.window)
        #expect(result.say.split(separator: "\n").count == 2)
        #expect(pc.acts == ["press tab"])
    }

    @Test func typingReportsReadbackWithoutRepeatingLongWords() async throws {
        for (words, readable) in [(["hello", "wor1d"], true), (["hello", "wood"], false)] {
            let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([makeView(), makeView(words: words)]))
            let result = try await hand.perform(step(.type("hello world", mark: nil, enter: false)))
            #expect(result.say.contains(readable ? "I can read it on the screen." : "NOT SEEN: I can't find the text on the screen."))
        }
        let text = String(repeating: "another line ", count: 10)
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([makeView()]))
        let result = try await hand.perform(step(.type(text, mark: nil, enter: false)))
        #expect(!result.say.contains("another line"))
    }

    @Test func typingAFieldsLabelIsNoReadback() async throws {
        let field = mark(1, "field", "Search", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let control = Control(id: 1, kind: "edit", name: "Search", box: field.box)
        let view = makeView([field], window: "Form", controls: [control], jpeg: "a")
        let marked = makeHand(pc: FakePC(), helper: nil, source: SightSource([view]))
        let result = try await marked.perform(step(.type("Search", mark: 1, enter: false)))
        #expect(result.say.contains("NOT SEEN"))
        let bare = makeHand(pc: FakePC(), helper: nil, source: SightSource([view]))
        let result2 = try await bare.perform(step(.type("Search", mark: nil, enter: false)))
        #expect(result2.say.contains("NOT SEEN"))
    }

    @Test func typedTextStillCountsWhenTheFieldKeepsItsLabel() async throws {
        let field = mark(5, "field", "Search", x: 0.1, y: 0.1, w: 0.5, h: 0.08)
        let control = Control(id: 1, kind: "edit", name: "Search", box: field.box)
        let before = makeView([field], window: "Form", controls: [control], jpeg: "a")
        let after = makeView([field], words: ["hello"], window: "Form", controls: [control], jpeg: "b")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, before, before, after, after]))
        _ = try await hand.look()
        let result = try await hand.perform(step(.type("hello", mark: 5, enter: false)))
        #expect(result.end == .did)
        #expect(result.say.contains("I can read it on the screen."))
        #expect(!result.say.contains("NOT SEEN"))
    }

    @Test func typingWithoutMarkDoesNotCountWordsAlreadyOnScreen() async throws {
        let view = makeView(words: ["hello"], jpeg: "a")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([view]))
        _ = try await hand.look()
        let result = try await hand.perform(step(.type("hello", mark: nil, enter: false)))
        #expect(result.say.contains("NOT SEEN"))
    }

    @Test func questionBeatsVanishedTitleAndReportsRemainingWindows() async throws {
        let title = "One - Notepad", window = makeView(window: title)
        let helper = FakeHelper(lists: HelperLists(windows: [title, "Two - Notepad"]), controls: ControlList(window: title, all: []))
        helper.thenList([HelperLists(windows: ["Two - Notepad"])])
        let pc = FakePC()
        let prompt = makeView(words: ["Save changes?", "Cancel"], window: "Notepad")
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([window, window, window, prompt]))
        let result = try await hand.perform(step(.close("One")))
        #expect(result.end == .cant)
        #expect(result.say.lowercased().contains("save"))
        #expect(result.say.contains("1 window"))
        #expect(pc.acts == ["press alt+f4"])
    }
}

extension AgentHandTests {
    @Test func launchCannotUseAFuzzyTitleOrAnUnrelatedBrowserPageForTyping() async throws {
        for (act, title) in [(AgentDo.open("Steam"), "Stream"), (.site("Google", search: nil), "Mail - Google Chrome")] {
            let helper = FakeHelper(lists: HelperLists(apps: ["Steam"]))
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: "Desktop"), makeView(window: title)]))
            let result = try await hand.perform(chain(act, .type("private", mark: nil, enter: false)))
            #expect(result.end == .cant)
            #expect(result.say.contains("Skipped"))
            #expect(pc.acts.isEmpty)
        }
    }

    @Test func sixStepsMaySwitchToAVerifiedWindowAndAskSeparately() async throws {
        let editor = makeView(window: "Draft - Notepad")
        let pc = FakePC(), log = Log()
        let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
        let source = SightSource([makeView(window: "Desktop"), editor])
        let hand = makeHand(pc: pc, helper: helper, source: source, log: log)
        let del = AgentDo.press(KeyPress("delete")!)
        let result = try await hand.perform(chain(.open("Notepad"), .type("hello", mark: nil, enter: false), del, del, .volume(20), .mute(true)))
        #expect(result.end == .did)
        #expect(result.say.split(separator: "\n").count == 6)
        #expect(log.asked.count == 2)
        #expect(helper.commands.map(\.act) == ["open_app", "set_volume", "mute"])
        #expect(pc.acts == ["type hello", "press delete", "press delete"])
        #expect(result.view?.window == editor.window)
    }

    @Test func newDialogStopsInputWithinTheSameWindow() async throws {
        let page = makeView(window: "Mail")
        let prompt = makeView(words: ["Save changes?", "Cancel"], window: "Mail")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([page, prompt]))
        let result = try await hand.perform(chain(.press(KeyPress("tab")!), .type("private", mark: nil, enter: false)))
        #expect(result.end == .cant)
        #expect(pc.acts == ["press tab"])
        #expect(result.say.contains("Save changes?"))
    }

    @Test func recheckAfterClickAndBeforeEnter() async throws {
        let field = mark(2, "field", "Find")
        let before = makeView([field], window: "Notes")
        let popup = makeView([field], window: "Message")
        let password = makeView([field], window: "Notes", controls: [Control(id: 3, kind: "edit", name: "Password", box: field.box)])
        for changed in [popup, password] {
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, changed]))
            let result = try await hand.perform(step(.type("private", mark: 2, enter: false)))
            #expect(result.end != .did)
            #expect(!result.say.contains("private"))
            #expect(pc.acts == ["click 0.25,0.45 left x1"])
        }
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, popup]))
        let result = try await hand.perform(step(.type("draft", mark: nil, enter: true)))
        #expect(result.end == .cant)
        #expect(pc.acts == ["type draft"])
    }

    @Test func passwordMarkAlonePreventsUnmarkedTypingAndEcho() async throws {
        let pc = FakePC(), log = Log()
        let view = makeView([mark(1, "field", "Password")], window: "Login")
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]), log: log)
        let result = try await hand.perform(step(.type("private", mark: nil, enter: true)))
        #expect(result.end == .refused)
        #expect(!result.say.contains("private"))
        #expect(!log.bars.joined().contains("private"))
        #expect(pc.acts.isEmpty)
    }

    @Test func hiddenTimelineMustReturnAfterHover() async throws {
        let bar = mark(2, "slider", "Seek", x: 0.1, y: 0.7, w: 0.8, h: 0.04)
        let visible = makeView([bar], window: "Player")
        let blank = makeView(window: "Player")
        for returns in [true, false] {
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([visible, blank, returns ? visible : blank]))
            _ = try await hand.look()
            let result = try await hand.perform(step(.slide(mark: 2, percent: 75)))
            #expect(result.end == (returns ? .did : .cant))
            #expect(pc.acts == (returns ? ["hover 0.50,0.72", "click 0.70,0.72 left x1"] : ["hover 0.50,0.72"]))
        }
    }

    @Test func sliderCannotClickACoverOrAnInvalidPercent() async throws {
        let slider = mark(1, "slider", "Volume", x: 0.1, y: 0.4, w: 0.8, h: 0.04)
        let pc = FakePC()
        let cover = Control(id: 3, kind: "button", name: "Next", box: slider.box)
        let view = makeView([slider])
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view, makeView([slider], controls: [cover])]))
        let result = try await hand.perform(step(.slide(mark: 1, percent: 50)))
        #expect(result.end == .cant)
        #expect(!pc.acts.contains { $0.hasPrefix("click") })
        for percent in [Double.nan, .infinity, -1, 101] {
            let bad = makeHand(pc: pc, helper: nil, source: SightSource([view]))
            let failed = try await bad.perform(step(.slide(mark: 1, percent: percent)))
            #expect(failed.end == .cant)
        }
        #expect(pc.acts == ["hover 0.50,0.42"])
    }

    @Test func closeChecksFinalViewAndCountsBrowserWindows() async throws {
        let title = "Article - Google Chrome", other = "Mail - Google Chrome"
        let window = makeView(window: title)
        let after = makeView(window: other)
        for prompt in [true, false] {
            let pc = FakePC()
            let helper = FakeHelper(lists: HelperLists(windows: [title, other]), controls: ControlList(window: title, all: []))
            helper.thenList([HelperLists(windows: [other])])
            let final = prompt ? makeView(window: "Leave site?", controls: [Control(id: 1, kind: "button", name: "Cancel", box: .zero)]) : after
            let hand = makeHand(pc: pc, helper: helper, source: SightSource([window, window, window, after, final]))
            let result = try await hand.perform(step(.close("Article")))
            #expect(pc.acts == ["press ctrl+w"])
            #expect(result.end == (prompt ? .cant : .did))
            #expect(result.say.contains(prompt ? "Leave site?" : "Closed"))
            #expect(result.say.contains("1 window"))
            #expect(result.view?.window == final.window)
        }
    }

    @Test func repeatedKeysStopOnAQuestionAndCheckTheCountLimit() async throws {
        let pc = FakePC()
        let view = makeView(window: "Editor")
        let prompt = makeView(words: ["Discard changes?", "Cancel"], window: "Editor")
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view, prompt]))
        let result = try await hand.perform(step(.press(KeyPress("enter")!, times: 4)))
        #expect(result.end == .cant)
        #expect(pc.acts == ["press enter"])
        let other = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        let full = try await other.perform(step(.press(KeyPress("down")!, times: 30)))
        #expect(full.end == .did)
        #expect(pc.acts.count == 31)
    }
}

extension AgentHandTests {
    @Test func statesAloneCanConfirmWhereToType() async throws {
        let pc = FakePC()
        let helper = FakeHelper(lists: HelperLists(states: [WindowState(title: "Notes", state: "full", front: true)]))
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView()]))
        let result = try await hand.perform(chain(.show("Notes"), .type("draft", mark: nil, enter: false)))
        #expect(result.end == .did)
        #expect(pc.acts == ["type draft"])
        #expect(result.view?.windows.first?.title == "Notes")
    }

    @Test func duplicateTitlesCannotDirectFurtherTyping() async throws {
        let pc = FakePC(), title = "Untitled - Notepad"
        let helper = FakeHelper(lists: HelperLists(apps: ["Notepad"], windows: [title, title]))
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: title)]))
        let result = try await hand.perform(chain(.open("Notepad"), .type("draft", mark: nil, enter: false)))
        #expect(helper.commands == [Command(act: "show_window", name: title)])
        #expect(result.end == .cant)
        #expect(result.say.contains("2 windows"))
        #expect(pc.acts.isEmpty)
    }

    @Test func windowThatLosesFocusDuringOpeningIsNotProof() async throws {
        let pc = FakePC(), helper = FakeHelper(lists: HelperLists(apps: ["Notepad"]))
        let views = [makeView(window: "Desktop"), makeView(window: "Untitled - Notepad"), makeView(window: "Mail")]
        let hand = makeHand(pc: pc, helper: helper, source: SightSource(views))
        let result = try await hand.perform(chain(.open("Notepad"), .type("draft", mark: nil, enter: false)))
        #expect(result.end == .cant)
        #expect(!result.say.contains("Opened Notepad."))
        #expect(result.view?.window == "Mail")
        #expect(pc.acts.isEmpty)
    }

    @Test func visibleGameNeedsOneApprovalAndAConfirmedClose() async throws {
        let pc = FakePC(), log = Log(), title = "Harbor Lights"
        let game = makeView(window: title)
        let lists = HelperLists(games: [title], windows: [title])
        let helper = FakeHelper(lists: lists, controls: ControlList(window: title, all: []))
        helper.thenList([lists, HelperLists()])
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([game, game, game, makeView(window: "Desktop")]), log: log)
        let result = try await hand.perform(step(.close(title)))
        #expect(result.end == .did)
        #expect(log.asked.count == 1 && log.asked.first?.why.contains("progress") == true)
        #expect(pc.acts == ["press alt+f4"])
        #expect(result.say.contains("0 windows"))
    }

    @Test func revealedVideoTimelineUsesOnlyTheMatchingSlider() async throws {
        let player = mark(1, "video", "Movie", x: 0.1, y: 0.1, w: 0.8, h: 0.8)
        let seek = Control(id: 4, kind: "slider", name: "Playback", box: CGRect(x: 0.15, y: 0.8, width: 0.7, height: 0.02))
        let other = Control(id: 5, kind: "slider", name: "Volume", box: CGRect(x: 0.18, y: 0.84, width: 0.1, height: 0.02))
        let revealed = makeView([player], controls: [seek, other], jpeg: "b")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView([player]), revealed]))
        let result = try await hand.perform(step(.slide(mark: 1, percent: 100)))
        #expect(result.end == .did)
        #expect(pc.acts == ["hover 0.50,0.50", "click 0.85,0.81 left x1"])
    }

    @Test func placeGuardChecksTheFrontWindowEvenWithNoName() async throws {
        let helper = FakeHelper()
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView(window: "Antcloud")]))
        let result = try await hand.perform(step(.place(nil, "minimize")))
        #expect(result.end == .refused)
        #expect(helper.commands.isEmpty)
    }

    @Test func unchangedSoundCommandNeedsOnlyOneLookAfterInput() async throws {
        let source = SightSource([makeView(window: "Desktop")])
        let hand = makeHand(pc: FakePC(), helper: FakeHelper(), source: source)
        let result = try await hand.perform(step(.mute(true)))
        #expect(source.looks == 2)
        #expect(result.say == "Muted the sound. Nothing changed on the screen.")
    }
}

extension AgentHandTests {
    @Test func onlyAUniqueLongTitleIdentifiesTheBrowser() async throws {
        let prefix = String(repeating: "Page", count: 20), title = prefix + " - Google Chrome"
        for windows in [[title], [title, prefix + " - Notepad"]] {
            let pc = FakePC()
            let helper = FakeHelper(lists: HelperLists(apps: ["Google Chrome"], windows: windows))
            let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: "Desktop"), makeView(window: prefix)]))
            let result = try await hand.perform(chain(.open("Chrome"), .type("hello", mark: nil, enter: false)))
            #expect(helper.commands == [Command(act: "show_window", name: title)])
            #expect(result.end == (windows.count == 1 ? .did : .cant))
            #expect(pc.acts == (windows.count == 1 ? ["type hello"] : []))
        }
    }

    @Test func aBrowserSuffixCannotNameATab() async throws {
        let title = "Mail - Google Chrome"
        let helper = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: []))
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: title)]))
        let result = try await hand.perform(step(.close("Google")))
        #expect(result.end == .cant)
        #expect(pc.acts.isEmpty && helper.commands.isEmpty)
    }

    @Test func enterApprovalCannotBeUsedAfterAFocusChange() async throws {
        let pc = FakePC(), log = Log()
        let terminal = makeView(words: ["Command Prompt"], window: "Command Prompt")
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([terminal, makeView(window: "Mail")]), log: log)
        let result = try await hand.perform(step(.type("dir", mark: nil, enter: true)))
        #expect(result.end == .cant)
        #expect(result.view?.window == "Mail")
        #expect(log.asked.count == 1)
        #expect(pc.acts.isEmpty)
    }
}

extension AgentHandTests {
    @Test func aQuestionInTheLastHelperReadPreventsTheCloseKeys() async throws {
        let title = "Report - Notepad"
        let helper = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: [
            Control(id: 3, kind: "button", name: "Don't Save", box: .zero)
        ]))
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: title)]))
        let result = try await hand.perform(step(.close("Notepad")))
        #expect(result.end == .cant)
        #expect(result.say.contains("Don't Save") && result.say.contains("1 window"))
        #expect(pc.acts.isEmpty)
    }

    @Test func countersAreDistinctFromFileNumbers() async throws {
        for label in ["Inbox", "File"] {
            let old = mark(1, "button", "\(label) 9")
            let next = mark(1, "button", "\(label) 10")
            let fresh = makeView([next], controls: [Control(id: 1, kind: "button", name: next.name, box: next.box)])
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView([old]), fresh]))
            _ = try await hand.look()
            let result = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
            #expect(result.end == (label == "Inbox" ? .did : .cant))
            #expect(pc.acts.count == (label == "Inbox" ? 1 : 0))
        }
    }
}

extension AgentHandTests {
    @Test func typingAloneDoesNotProveEnterWorked() async throws {
        let before = makeView(window: "Notes", jpeg: "a")
        let typed = makeView(words: ["hello"], window: "Notes", jpeg: "b")
        let sent = makeView(words: ["Sent"], window: "Notes", jpeg: "c")
        for moved in [false, true] {
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, typed, moved ? sent : typed]))
            let result = try await hand.perform(step(.type("hello", mark: nil, enter: true)))
            #expect(pc.acts == ["type hello", "press enter"])
            #expect(result.changed)
            #expect(result.changes == [moved])
        }
    }

    @Test func aNewTitleOfTheSameProgramStopsNothing() async throws {
        // Notepad puts a star before the name while one types.
        let pc = FakePC()
        let plain = makeView(window: "Untitled - Notepad"), starred = makeView(words: ["hello"], window: "*hello - Notepad", jpeg: "b")
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([plain, starred]))
        let result = try await hand.perform(chain(.type("hello", mark: nil, enter: true), .press(KeyPress("ctrl+s")!)))
        #expect(result.end == .did)
        #expect(pc.acts == ["type hello", "press enter", "press ctrl+s"])

        // Each picture has its own title.
        let photos = FakePC()
        let next = (1...6).map { makeView(window: "holiday\($0).jpg ‎- Photos", jpeg: "\($0)") }
        let viewer = makeHand(pc: photos, helper: nil, source: SightSource(next))
        #expect(try await viewer.perform(step(.press(KeyPress("right")!, times: 3))).end == .did)
        #expect(photos.acts.count == 3)
    }

    @Test func anotherProgramIsNotTheSameWork() {
        func same(_ a: String, _ b: String) -> Bool { AgentHand.sameWork(makeView(window: a), makeView(window: b)) }
        #expect(same("New Tab - Google Chrome", "Poems - Google Chrome"))
        #expect(!same("Poems - Google Chrome", "Poems - Mozilla Firefox"))
        #expect(!same("poem - Notepad", "Save As"))
        #expect(!same("Steam", "Discord"))
        #expect(!same("poem - Notepad", "poem - Paint"))
        #expect(AgentHand.isBrowser("New tab - Personal - Microsoft\u{200B} Edge"))
    }

    @Test func keysIntoFocusedSecretFieldsAreRefusedAndOtherKeysStayFree() async throws {
        let secrets = [("Password", "Passwords are for the owner to type."),
                       ("Verification code", "Codes for signing in are for the owner to type."),
                       ("Card number", "Card details are for the owner to type.")]
        for (name, reason) in secrets {
            let field = mark(1, "field", name, x: 0.1, y: 0.1, w: 0.4, h: 0.08)
            let view = makeView([field], window: "Sign in", jpeg: "a")
            let pc = FakePC()
            let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
            _ = try await hand.look()
            let clicked = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
            #expect(clicked.end == .did, "\(name)")
            let keysToRefuse = [try #require(KeyPress("a")), try #require(KeyPress("7")), try #require(KeyPress("space")),
                                try #require(KeyPress("enter")), try #require(KeyPress("ctrl+v")),
                                try #require(KeyPress("shift+insert")), try #require(KeyPress("shift+a")),
                                try #require(KeyPress("plus"))]
            for key in keysToRefuse {
                let result = try await hand.perform(step(.press(key, times: 1)))
                #expect(result.end == .refused, "\(name) \(key.text)")
                #expect(result.say.contains(reason), "\(name) \(key.text): \(result.say)")
            }
            #expect(pc.acts == ["click 0.30,0.14 left x1"], "\(name)")
            for keys in ["tab", "escape", "up"] {
                let result = try await hand.perform(step(.press(try #require(KeyPress(keys)), times: 1)))
                #expect(result.end == .did, "\(name) \(keys): \(result.say)")
            }
        }
    }

    @Test func printableKeysAndPasteOnAProtectedPageNeedAKnownFocus() async throws {
        let field = mark(1, "field", "Password", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let view = makeView([field], window: "Sign in", jpeg: "a")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        _ = try await hand.look()
        let keysToRefuse = [try #require(KeyPress("a")), try #require(KeyPress("7")), try #require(KeyPress("ctrl+v")),
                            try #require(KeyPress("shift+insert"))]
        for key in keysToRefuse {
            let result = try await hand.perform(step(.press(key, times: 1)))
            #expect(result.end == .refused, "\(key.text)")
            #expect(result.say.contains("use the box number of another field"), "\(key.text): \(result.say)")
        }
        #expect(pc.acts.isEmpty)
        for keys in ["space", "enter", "tab", "escape"] {
            let result = try await hand.perform(step(.press(try #require(KeyPress(keys)), times: 1)))
            #expect(result.end == .did, "\(keys): \(result.say)")
        }
    }

    @Test func enterAfterTypingClearsTheClickedMark() async throws {
        let field = mark(1, "field", "Search", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let view = makeView([field], window: "Form", jpeg: "a")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([view]))
        _ = try await hand.look()
        let clicked = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(clicked.end == .did)
        let remembered = await hand.lastClicked
        #expect(remembered != nil)
        let typed = try await hand.perform(step(.type("hello", mark: nil, enter: true)))
        #expect(typed.end == .did, "\(typed.say)")
        let after = await hand.lastClicked
        #expect(after == nil)
    }

    @Test func aTabAfterAnotherFieldMakesTheFocusUnknownAgain() async throws {
        let email = mark(1, "field", "Email", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let pass = mark(2, "field", "Password", x: 0.6, y: 0.1, w: 0.3, h: 0.08)
        let view = makeView([email, pass], window: "Sign in", jpeg: "a")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        _ = try await hand.look()
        _ = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        let tab = try await hand.perform(step(.press(try #require(KeyPress("tab")), times: 1)))
        #expect(tab.end == .did)
        let typed = try await hand.perform(step(.press(try #require(KeyPress("a")), times: 1)))
        #expect(typed.end == .refused)
        #expect(typed.say.contains("use the box number of another field"))
        #expect(!pc.acts.contains("press a"))
    }

    @Test func keysAfterClickingANonSecretFieldAreAllowed() async throws {
        let email = mark(1, "field", "Email", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let pass = mark(2, "field", "Password", x: 0.6, y: 0.1, w: 0.3, h: 0.08)
        let view = makeView([email, pass], window: "Sign in", jpeg: "a")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        _ = try await hand.look()
        let clicked = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(clicked.end == .did)
        for keys in ["a", "7", "space", "enter"] {
            let result = try await hand.perform(step(.press(try #require(KeyPress(keys)), times: 1)))
            #expect(result.end == .did, "\(keys): \(result.say)")
        }
        #expect(pc.acts.first == "click 0.30,0.14 left x1")
        #expect(pc.acts.contains("press a"))
    }

    @Test func gamesKeepTheirKeysEvenWithAProtectedLookingField() async throws {
        let helper = FakeHelper(lists: HelperLists(games: ["Harbor Lights"], windows: ["Harbor Lights"]))
        let field = mark(1, "field", "Password", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let view = makeView([field], window: "Harbor Lights", jpeg: "a")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: helper, source: SightSource([view]))
        _ = try await hand.look()
        let result = try await hand.perform(step(.press(try #require(KeyPress("w")), times: 1)))
        #expect(result.end == .did)
        #expect(pc.acts == ["press w"])
    }

    @Test func vendorWindowsAreNeverClosedWithKeys() async throws {
        let hands = "That touches Antcloud's own programs, which keep the PC reachable."
        for title in ["Antcloud", "Apollo", "Sunshine", "vmauth"] {
            for keys in ["alt+f4", "ctrl+w"] {
                let pc = FakePC(), log = Log()
                let helper = FakeHelper(lists: HelperLists(windows: [title]))
                let hand = makeHand(pc: pc, helper: helper, source: SightSource([makeView(window: title)]), log: log)
                let result = try await hand.perform(step(.press(try #require(KeyPress(keys)), times: 1)))
                #expect(result.end == .refused, "\(title) \(keys)")
                #expect(result.say == hands, "\(title) \(keys): \(result.say)")
                #expect(pc.acts.isEmpty && log.asked.isEmpty, "\(title) \(keys)")
            }
        }
    }
}

// MARK: Unmarked typing after a field was clicked

extension AgentHandTests {
    private func signInView() -> AgentView {
        let email = mark(1, "field", "Email", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let password = mark(2, "field", "Password", x: 0.1, y: 0.5, w: 0.4, h: 0.08)
        return makeView([email, password], window: "Sign in", jpeg: "a")
    }

    @Test func unmarkedTypingAfterClickingANonSecretFieldIsAllowed() async throws {
        let view = signInView()
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        let clicked = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        #expect(clicked.end == .did)
        let result = try await hand.perform(step(.type("a@b.com", mark: nil, enter: false)))
        #expect(result.end == .did, "\(result.say)")
        #expect(!result.say.contains("Passwords are for the owner to type."))
        #expect(pc.acts.contains("type a@b.com"))
    }

    @Test func unmarkedTypingAfterClickingAPasswordFieldIsStillRefused() async throws {
        let view = signInView()
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        let clicked = try await hand.perform(step(.click(mark: 2, double: false, right: false)))
        #expect(clicked.end == .did)
        let result = try await hand.perform(step(.type("secret", mark: nil, enter: false)))
        #expect(result.end == .refused)
        #expect(result.say.hasPrefix("Passwords are for the owner to type."))
        #expect(!pc.acts.contains("type secret"))
    }

    @Test func unmarkedTypingWithUnknownFocusIsStillRefused() async throws {
        let view = signInView()
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        let result = try await hand.perform(step(.type("a@b.com", mark: nil, enter: false)))
        #expect(result.end == .refused)
        #expect(result.say.hasPrefix("Passwords are for the owner to type."))
        #expect(pc.acts.isEmpty)
    }

    @Test func tabAfterClickingEmailRefusesUnmarkedTyping() async throws {
        let view = signInView()
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        _ = try await hand.perform(step(.click(mark: 1, double: false, right: false)))
        let tab = try await hand.perform(step(.press(try #require(KeyPress("tab")), times: 1)))
        #expect(tab.end == .did)
        #expect(await hand.lastClicked == nil)
        let result = try await hand.perform(step(.type("a@b.com", mark: nil, enter: false)))
        #expect(result.end == .refused)
        #expect(!pc.acts.contains("type a@b.com"))
    }

    @Test func unmarkedTypingAfterFillIntoANonSecretFieldIsAllowed() async throws {
        let email = mark(1, "field", "Email", x: 0.1, y: 0.1, w: 0.4, h: 0.08)
        let password = mark(2, "field", "Password", x: 0.1, y: 0.5, w: 0.4, h: 0.08)
        let view = makeView([email, password], window: "Form", jpeg: "a")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([view]))
        let filled = try await hand.perform(step(.fill("a@b.com", mark: 1)))
        #expect(filled.end == .did, "\(filled.say)")
        let result = try await hand.perform(step(.type("more", mark: nil, enter: false)))
        #expect(result.end == .did, "\(result.say)")
        #expect(!result.say.contains("Passwords are for the owner to type."))
        #expect(pc.acts.contains("type more"))
    }
}

// MARK: A field that shows only part of the typed text

extension AgentHandTests {
    @Test func typingIntoANarrowBoxThatShowsPartIsPartlyRight() async throws {
        let field = mark(5, "field", "Search", x: 0.05, y: 0.05, w: 0.4, h: 0.12)
        let before = makeView([field], window: "Form", jpeg: "a")
        let after = makeView([field], words: ["john.doe@example.co"], window: "Form", jpeg: "b")
        let pc = FakePC()
        // The picture follows the typing, not the number of looks: a busy Mac takes fewer of them.
        let hand = AgentHand(pc: pc, helper: nil, on: { _ in }, approve: { _, _ in true },
                             lookAt: { _, _ in pc.acts.contains { $0.hasPrefix("type") } ? after : before },
                             changed: { $0.jpeg != $1.jpeg }, now: { Date(timeIntervalSinceReferenceDate: 1000) }, timings: fastTimings())
        let result = try await hand.perform(step(.type("john.doe@example.com", mark: 5, enter: false)))
        #expect(result.end == .did, "\(result.say)")
        #expect(result.say.contains("The box shows only a part of it, and that part is right."))
        #expect(!result.say.contains("I can read it on the screen."))
    }
}

// MARK: A lost line break

extension AgentHandTests {
    private var twelveMonths: [String] {
        ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    }
    private var twelveMonthsText: String { twelveMonths.joined(separator: "\n") }

    @Test func twelveCorrectLinesReadBackCleanly() async throws {
        let before = makeView(jpeg: "a")
        let after = makeView(words: twelveMonths, jpeg: "b")
        let pc = FakePC()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, after, after]))
        let result = try await hand.perform(step(.type(twelveMonthsText, mark: nil, enter: false)))
        #expect(result.end == .did, "\(result.say)")
        #expect(pc.acts == ["type \(twelveMonthsText)"])
        #expect(result.say.contains("I can read it on the screen."))
        #expect(!result.say.contains("NOT RIGHT"))
    }

    @Test func lostLineBreakBetweenTwoLinesIsSaidPlainly() async throws {
        let joined = ["JanuaryFebruary"] + Array(twelveMonths.dropFirst(2))
        let before = makeView(jpeg: "a")
        let after = makeView(words: joined, jpeg: "b")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, after, after]))
        let result = try await hand.perform(step(.type(twelveMonthsText, mark: nil, enter: false)))
        #expect(result.end == .did, "\(result.say)")
        #expect(result.say.contains("NOT RIGHT: the line break between \"January\" and \"February\" is missing. Put only that right: click between them and press Enter, or clear it and type it again."))
        #expect(!result.say.contains("I can read it on the screen."))
    }

    @Test func lostLineBreakWithOneSpaceIsAlsoSaid() async throws {
        let joined = ["January February"] + Array(twelveMonths.dropFirst(2))
        let before = makeView(jpeg: "a")
        let after = makeView(words: joined, jpeg: "b")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, after, after]))
        let result = try await hand.perform(step(.type(twelveMonthsText, mark: nil, enter: false)))
        #expect(result.say.contains("NOT RIGHT: the line break between \"January\" and \"February\" is missing."))
    }

    @Test func joinedWordsThereBeforeTypingGiveNoLineBreakWarning() async throws {
        let before = makeView(words: ["JanuaryFebruary"], jpeg: "a")
        let after = makeView(words: ["JanuaryFebruary"] + Array(twelveMonths.dropFirst(2)), jpeg: "b")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, after, after]))
        let result = try await hand.perform(step(.type(twelveMonthsText, mark: nil, enter: false)))
        #expect(!result.say.contains("NOT RIGHT"))
        #expect(result.say.contains("I can read it on the screen."))
    }

    @Test func joinedTextThatIsPartOfASingleTypedLineGivesNoWarning() async throws {
        let text = "January\nFebruary\nJanuaryFebruary\nMarch\nApril\nMay\nJune\nJuly"
        let before = makeView(jpeg: "a")
        let after = makeView(words: ["JanuaryFebruary", "JanuaryFebruary", "March", "April", "May", "June", "July"], jpeg: "b")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, after, after]))
        let result = try await hand.perform(step(.type(text, mark: nil, enter: false)))
        #expect(!result.say.contains("NOT RIGHT"))
    }

    @Test func lostLineBreakNamesAreClippedToThirtyCharacters() async throws {
        let a = String(repeating: "a", count: 35), b = String(repeating: "b", count: 35)
        let before = makeView(jpeg: "a")
        let after = makeView(words: [a + b], jpeg: "b")
        let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, after, after]))
        let result = try await hand.perform(step(.type("\(a)\n\(b)", mark: nil, enter: false)))
        let clippedA = String(repeating: "a", count: 29) + "…"
        let clippedB = String(repeating: "b", count: 29) + "…"
        #expect(result.say.contains("between \"\(clippedA)\" and \"\(clippedB)\" is missing"))
    }
}

// MARK: Launchers, the owner's close, another way, one yes, coming back to the front

extension AgentHandTests {
    @Test func launcherIsNoGameAndOwnerAskedCloseAsksNoProgressQuestion() async throws {
        let title = "Epic Games Launcher"
        let helper = FakeHelper(lists: HelperLists(games: [title], windows: [title]))
        let log = Log()
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView(window: title)]), log: log, yes: false, ownerWords: "close \(title)")
        let result = try await hand.perform(step(.close(title)))
        #expect(result.end == .refused)
        #expect(log.asked.map(\.why) == [SpokenTrust.plainClose])
    }

    @Test func ownerAskedCloseWithSaveDialogStillStopsAndAsksNothing() async throws {
        let title = "Notes"
        let helper = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: []))
        let log = Log()
        let hand = makeHand(pc: FakePC(), helper: helper, source: SightSource([makeView(words: ["Save changes?", "Cancel"], window: title)]), log: log, ownerWords: "close Notes")
        let result = try await hand.perform(step(.close(title)))
        #expect(result.end == .cant)
        #expect(result.say.contains("Save changes?"))
        #expect(log.asked.isEmpty)
    }

    @Test func refusingTheWayIsNoApprovalAndReportsTheOwnersWords() async throws {
        let pc = FakePC(), log = Log()
        let words = "Don't close it with Alt+F4, close it with the mouse"
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([makeView(window: "Notes")]), log: log, reply: .otherWay(words))
        let result = try await hand.perform(step(.press(try #require(KeyPress("alt+f4")), times: 1)))
        #expect(result.end == .cant)
        #expect(pc.acts.isEmpty)
        #expect(result.say == "The owner does not want it this way. They said: \"\(words)\". Do it the way they said.")
    }

    @Test func aYesToAQuestionNotCarriedOutIsUsedOnceForTheSameThing() async throws {
        let delete = mark(4, "button", "Delete", x: 0.2, y: 0.2)
        let before = makeView([delete], window: "One - Notepad", jpeg: "a")
        let prompt = makeView([delete], words: ["Save changes?"], window: "One - Notepad", jpeg: "b")
        let next = makeView([delete], window: "One - Notepad", jpeg: "c")
        let pc = FakePC(), log = Log()
        let hand = makeHand(pc: pc, helper: nil, source: SightSource([before, prompt, next]), log: log)
        let click = step(.click(mark: 4, double: false, right: false))
        let first = try await hand.perform(click)
        #expect(first.end == .cant)
        #expect(log.asked.count == 1)
        // The same act again uses that one yes, without another question.
        let second = try await hand.perform(click)
        #expect(second.end == .did)
        #expect(log.asked.count == 1)
        #expect(pc.acts.count == 1)
        // It is used only once: a third time asks again.
        _ = try await hand.perform(click)
        #expect(log.asked.count == 2)
    }

    @Test func aYesForAnotherWindowOrAnotherStepOrLaterIsNeverUsed() async throws {
        let delete = mark(4, "button", "Delete", x: 0.2, y: 0.2)
        let before = makeView([delete], window: "One - Notepad", jpeg: "a")
        let prompt = makeView([delete], words: ["Save changes?"], window: "One - Notepad", jpeg: "b")
        let other = makeView([delete], window: "Two - Notepad", jpeg: "c")
        // Another window asks again.
        do {
            let log = Log()
            let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, prompt, other]), log: log)
            let click = step(.click(mark: 4, double: false, right: false))
            _ = try await hand.perform(click)
            _ = try await hand.perform(click)
            #expect(log.asked.count == 2)
        }
        // Another step on the same window asks again.
        do {
            let log = Log()
            let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, prompt, makeView([delete], window: "One - Notepad", jpeg: "d")]), log: log)
            _ = try await hand.perform(step(.click(mark: 4, double: false, right: false)))
            _ = try await hand.perform(step(.press(try #require(KeyPress("delete")), times: 1)))
            #expect(log.asked.count == 2)
        }
        // After ten seconds it is gone.
        do {
            let log = Log(), clock = TestClock()
            let hand = makeHand(pc: FakePC(), helper: nil, source: SightSource([before, prompt, makeView([delete], window: "One - Notepad", jpeg: "d")]), clock: clock, log: log)
            let click = step(.click(mark: 4, double: false, right: false))
            _ = try await hand.perform(click)
            clock.advance(11)
            _ = try await hand.perform(click)
            #expect(log.asked.count == 2)
        }
    }

    @Test func afterYesToCloseTheSameWindowComesBackAndClosesUnderThatYes() async throws {
        let title = "Steam"
        let helper = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: []))
        helper.thenList([HelperLists()])
        let views = [makeView(window: title, jpeg: "a"), makeView(window: title, jpeg: "b"),
                     makeView(window: "Desktop", jpeg: "c"), makeView(window: title, jpeg: "d"), makeView(window: "Desktop", jpeg: "e")]
        let pc = FakePC(), log = Log()
        let hand = makeHand(pc: pc, helper: helper, source: SightSource(views), log: log, ownerWords: "close \(title)")
        let result = try await hand.perform(step(.close(title)))
        #expect(result.end == .did)
        #expect(log.asked.count == 1)
        #expect(pc.acts == ["press alt+f4"])
        #expect(helper.commands.filter { $0.act == "show_window" }.count == 2)
    }

    @Test func afterYesToCloseAWindowThatCannotComeBackIsNotClosed() async throws {
        let title = "Steam"
        let helper = FakeHelper(lists: HelperLists(windows: [title]), controls: ControlList(window: title, all: []))
        let views = [makeView(window: title, jpeg: "a"), makeView(window: title, jpeg: "b"), makeView(window: "Desktop", jpeg: "c")]
        let pc = FakePC(), log = Log()
        let hand = makeHand(pc: pc, helper: helper, source: SightSource(views), log: log, ownerWords: "close \(title)")
        let result = try await hand.perform(step(.close(title)))
        #expect(result.end == .cant)
        #expect(result.say == "\(title) is not in front, so I did not close it.")
        #expect(pc.acts.isEmpty)
        #expect(log.asked.count == 1)
        #expect(helper.commands.filter { $0.act == "show_window" }.count == 2)
    }
}
