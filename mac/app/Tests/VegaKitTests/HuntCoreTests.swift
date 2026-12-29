import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import VegaKit

// A PC of made-up pictures. After `turns` actions of any kind it shows the next picture, so that a look alone changes nothing.
private final class HuntPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private let show: @Sendable (Int, [String]) -> CGImage
    private var _did: [String] = [], _looks = 0, _spots: [CGPoint] = []
    /// The picture for this look, with what was done so far.
    init(_ show: @escaping @Sendable (Int, [String]) -> CGImage) { self.show = show }
    var did: [String] { lock.withLock { _did } }
    var looks: Int { lock.withLock { _looks } }
    var spots: [CGPoint] { lock.withLock { _spots } }
    func look() async throws -> CGImage {
        let (n, did) = lock.withLock { () -> (Int, [String]) in defer { _looks += 1 }; return (_looks, _did) }
        return show(n, did)
    }
    private func act(_ text: String, _ at: [CGPoint] = []) { lock.withLock { _did.append(text); _spots += at } }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { act("click", [p]) }
    func hover(_ p: CGPoint) async throws { act("hover", [p]) }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act("drag", [from, to]) }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll \(down ? "down" : "up") \(notches)") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

private final class HuntBrain: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String], _asked: [String] = [], _pictures: [Data?] = []
    init(_ lines: [String]) { self.lines = lines }
    var asked: [String] { lock.withLock { _asked } }
    var pictures: [Data?] { lock.withLock { _pictures } }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        if system == Aim.rules { return Thought(text: #"{"missing": true}"#, tokens: 0) }
        return lock.withLock {
            _asked.append(text)
            _pictures.append(jpeg)
            return Thought(text: lines.count > 1 ? lines.removeFirst() : lines[0], tokens: 1)
        }
    }
}

private final class HuntTally: @unchecked Sendable {
    private let lock = NSLock()
    private var _hits: [String] = []
    var hits: [String] { lock.withLock { _hits } }
    func hit(_ why: String) { lock.withLock { _hits.append(why) } }
}

private func limits(_ steps: Int = 8) -> Pilot.Limits {
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = steps
    return limits
}

private func canvas(_ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    draw(c)
    return c.makeImage()!
}
/// Writes a line with its left end and its base line, counted from the top.
private func put(_ c: CGContext, _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 40) {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(rawValue: kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
        NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
    ]) as CFAttributedString)
    c.textPosition = CGPoint(x: x, y: 720 - y)
    CTLineDraw(line, c)
}
private func texts(_ all: [(String, CGFloat, CGFloat)], _ size: CGFloat = 40) -> CGImage { canvas { c in for (text, x, y) in all { put(c, text, x, y, size) } } }
private let done = #"{"do":"done","say":"Ready"}"#

private func go(_ pc: HuntPC, _ brain: HuntBrain, _ most: Pilot.Limits = limits(), approve: @escaping Pilot.Approve = { _, _ in true }, answer: @escaping Pilot.Answer = { _ in nil }, news: @escaping Pilot.News = { [] }) async throws -> Ending {
    try await Pilot(pc: pc, brain: brain, limits: most).run("test", on: { _ in }, approve: approve, answer: answer, news: news)
}

private let sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [Word(id: 1, text: "Name box", box: CGRect(x: 90, y: 40, width: 80, height: 20))], thumb: [])
private func call(_ name: String, _ parameters: [(String, String)]) -> String {
    "<|DSML| calls>\n<|DSML| invoke name=\"\(name)\">\n" + parameters.map { "<|DSML| parameter name=\"\($0.0)\" string=\"false\">\($0.1)</|DSML| parameter>\n" }.joined() + "</|DSML| invoke>\n</|DSML| calls>"
}

private final class HuntHelper: Helper, @unchecked Sendable {
    let list: ControlList
    init(_ list: ControlList) { self.list = list }
    func lists() async throws -> HelperLists { HelperLists() }
    func run(_ command: Command) async throws -> String { "" }
    func controls() async throws -> ControlList? { list }
}

private func part(_ words: String, _ image: CGImage) async throws -> (from: CGPoint, to: CGPoint)? { try await Eyes.span(words, in: image) }

/// Small rows that differ only in their number, as in a list of invoices.
private func rows(_ first: Int, count: Int = 12) -> CGImage {
    canvas { c in for i in 0..<count { put(c, "Invoice \(1000 + first + i)", 100, 100 + CGFloat(i) * 40, 15) } }
}
private func scrolled(_ did: [String]) -> Int {
    did.reduce(0) { sum, act in let part = act.split(separator: " "); return part.first == "scroll" ? max(0, sum + (part[1] == "down" ? 1 : -1) * (Int(part[2]) ?? 0)) : sum }
}

/// One after another: they read many pictures, and all tests share one text recognition.
@Suite(.serialized) struct HuntCoreTests {
    // MARK: Answers as a tool call

    @Test func huntAToolCallWithAChainBeginsWithItsFirstStep() throws {
        let plan = try Plan.read(call("click", [("text", "1"), ("then", #"[{"say":"Go to B7","do":"type","words":"B7","enter":true}]"#)]), sight: sight)
        guard case .click = plan.first.move else { Issue.record("began with \(plan.first.act)"); return }
        #expect(plan.later.count == 1 && plan.later.first?.types == true)
    }

    @Test func huntAToolCallKeepsAllOfTheText() throws {
        #expect(try Step.read(call("type", [("words", "=IF(A1<5,\"a\",\"b\")"), ("enter", "true")]), sight: sight).move == .type("=IF(A1<5,\"a\",\"b\")", enter: true))
        #expect(try Step.read(call("type", [("words", "Dear {name}")]), sight: sight).move == .type("Dear {name}", enter: false))
    }

    /// As DeepSeek really wrote it on 2026-12-27: our first key stands where the tool's name belongs.
    private static let odd = """
      <｜DSML｜ calls>
    <｜DSML｜ invoke name="say" string="true">Search the list</｜DSML｜ parameter>
    <｜DSML｜ parameter name="do" string="true">click</｜DSML｜ parameter>
    <｜DSML｜ parameter name="text" string="false">1</｜DSML｜ parameter>
    <｜DSML｜ parameter name="then" string="false">[{"say": "Type the name", "do": "type", "words": "Modern"}]</｜DSML｜ parameter>
    </｜DSML｜ invoke>
    </｜DSML｜ calls>
    """

    @Test func huntAnOddToolCallNeverLosesItsFirstStep() throws {
        let plan = try Plan.read(Self.odd, sight: sight)
        guard case .click = plan.first.move else { Issue.record("began with \(plan.first.act)"); return }
        #expect(plan.first.say == "Search the list" && plan.later.count == 1 && plan.later.first?.types == true)
    }

    @Test func huntAToolCallIsKeptAsTheJSONItStandsFor() throws {
        let kept = Step.plain(Self.odd)
        #expect(kept.hasPrefix("{") && !kept.contains("DSML"))
        let plan = try Plan.read(kept, sight: sight)
        #expect(plan.first.say == "Search the list" && plan.later.count == 1)
        #expect(Step.plain(done) == done && Step.plain("no idea") == "no idea")
    }

    @Test func huntAClickTellsWhatItBroughtUpAndClosed() {
        func words(_ all: [String]) -> [Word] { all.enumerated().map { Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 10, y: 20 * $0.offset, width: 80, height: 14)) } }
        let page = words(["Home", "Games", "Shop", "Friends"]), menu = words(["Home", "Games", "Shop", "Friends", "Notifications", "Your friend request"])
        #expect(Pilot.came(from: page, to: menu) == " (it brought up: \"Notifications\", \"Your friend request\")")
        #expect(Pilot.came(from: menu, to: page) == " (it closed what showed: \"Notifications\", \"Your friend request\")")
        #expect(Pilot.came(from: page, to: page) == nil)
        #expect(Pilot.came(from: page, to: words(["Alpha", "Beta", "Gamma", "Delta"])) == nil)
    }

    // MARK: Following a target that moves

    @Test func huntAnotherRowsButtonIsNotTaken() async throws {
        // Two buttons with the same words. The upper one, which was meant, goes away.
        let both = texts([("Anna", 100, 200), ("Open", 600, 200), ("Bert", 100, 400), ("Open", 600, 400)])
        let one = texts([("Bert", 100, 400), ("Open", 600, 400)])
        let id = try #require(try await Eyes.see(both, picture: false).words.first { $0.text == "Open" }).id
        let pc = HuntPC { n, _ in n == 0 ? both : one }, brain = HuntBrain([#"{"do":"click","text":\#(id)}"#, done])
        #expect(try await go(pc, brain) == .done("Ready") && pc.did.isEmpty)
    }

    @Test func huntAnIconIsNotFollowedToAWordOfTheSameName() async throws {
        // The icon at the right has no words. The PC calls it "Settings", and so does the title at the left.
        func view(_ gray: CGFloat) -> CGImage { canvas { c in put(c, "Settings", 60, 100); c.setFillColor(gray: gray, alpha: 1); c.fill(CGRect(x: 1000, y: 300, width: 60, height: 60)) } }
        let before = view(0.7), after = view(0.2)
        let helper = HuntHelper(ControlList(window: "", all: [Control(id: 3, kind: "button", name: "Settings", box: CGRect(x: 1000.0 / 1280, y: 360.0 / 720, width: 60.0 / 1280, height: 60.0 / 720))]))
        let pc = HuntPC { n, _ in n == 0 ? before : after }, brain = HuntBrain([#"{"do":"click","text":1003}"#, done])
        _ = try await Pilot(pc: pc, brain: brain, limits: limits(), helper: helper).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
        #expect(!pc.spots.contains { $0.x < 0.5 })
    }

    @Test func huntAClickBesideAWordStaysBesideItWhenItMoves() async throws {
        // A box at the left of its label: 100 to 130, the label begins at 136.
        func row(_ y: CGFloat) -> CGImage { canvas { c in c.setFillColor(gray: 0.2, alpha: 1); c.fill(CGRect(x: 100, y: 720 - y, width: 30, height: 30)); put(c, "Newsletter every week", 136, y) } }
        let before = row(120), after = row(220)
        let pc = HuntPC { n, _ in n == 0 ? before : after }, brain = HuntBrain([#"{"do":"click","x":130,"y":106}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        let spot = try #require(pc.spots.first)
        #expect(abs(spot.x * 1280 - 130) < 10 && abs(spot.y * 720 - 206) < 12)
    }

    @Test func huntAnApprovedStepOnAMovedTextHappens() async throws {
        let before = texts([("Uninstall", 100, 120)]), after = texts([("Uninstall", 100, 220)])
        let pc = HuntPC { n, _ in n == 0 ? before : after }, brain = HuntBrain([#"{"do":"click","text":1}"#, done]), asked = HuntTally()
        let end = try await go(pc, brain, approve: { _, why in asked.hit(why); return true })
        #expect(end == .done("Ready") && asked.hits.count == 1)
        #expect(pc.did.filter { $0 != "hover" } == ["click"])
        #expect(brain.asked.last?.contains("the screen changed while the owner was deciding") == false)
    }

    @Test func huntAClickWithoutEffectOnAMovedTextIsToldTruly() async throws {
        let before = texts([("Play", 100, 120)]), after = texts([("Play", 100, 220)])
        let pc = HuntPC { n, _ in n == 0 ? before : after }, brain = HuntBrain([#"{"do":"click","text":1}"#, done])
        #expect(try await go(pc, brain) == .done("Ready") && pc.did.filter { $0 != "hover" } == ["click"])
        #expect(brain.asked.last?.contains("the screen looks the same as before") == true)
    }

    // MARK: What the rules must not forget

    @Test func huntAHoverDoesNotForgetWhatWasTyped() async throws {
        let pc = HuntPC { _, did in texts([("Search \(did.count)", 100, 200)]) }, asked = HuntTally()
        let brain = HuntBrain([#"{"do":"type","words":"shutdown /s /t 0"}"#, #"{"do":"hover","x":600,"y":600}"#, #"{"do":"press","keys":"enter"}"#, done])
        #expect(try await go(pc, brain, approve: { _, why in asked.hit(why); return false }) == .stopped)
        #expect(asked.hits == ["This runs a command."] && !pc.did.contains("press enter"))
    }

    // MARK: Selecting text

    @Test func huntAnotherNumberIsNotSelected() async throws {
        let page = texts([("Payment for invoice 2024119 is due", 60, 200)])
        #expect(try await part("Payment for invoice 2024118 is due", page) == nil)
    }

    @Test func huntTheExactLineWinsOverOneThatIsNearlyTheSame() async throws {
        let page = texts([("The meeting with Martin was moved", 60, 200), ("The meeting with Martim was moved", 60, 320)])
        let found = try #require(try await part("The meeting with Martin was moved", page))
        #expect(abs(found.from.y * 720 - 188) < 20)
    }

    @Test func huntOnlyWholeWordsAreSelected() async throws {
        let page = texts([("The chocolate plates came late", 60, 200)])
        let found = try #require(try await part("late", page))
        let line = try #require(try await Eyes.see(page, picture: false).words.first)
        #expect(found.from.x * 1280 > line.box.maxX - 100)
        #expect(try await part("late", texts([("The chocolate plates", 60, 200)])) == nil)
    }

    @Test func huntTheSignsAroundTheWordsBelongToThem() async throws {
        let page = texts([("Send it (final draft) today", 60, 200)])
        let with = try #require(try await part("(final draft)", page)), without = try #require(try await part("final draft", page))
        #expect(with.from.x < without.from.x - 0.004 && with.to.x > without.to.x + 0.004)
    }

    @Test(arguments: zip(["Helvetica", "Times New Roman", "Menlo"], [CGFloat(36), 20, 14])) func huntASelectionBeginsAndEndsAtTheRightLetter(_ font: String, _ size: CGFloat) async throws {
        let text = "Send it (final draft) today. He wrote a letter."
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil),
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]) as CFAttributedString)
        let page = canvas { c in c.textPosition = CGPoint(x: 60, y: 500); CTLineDraw(line, c) }
        /// A program puts the cursor to the nearest gap between two letters.
        func gap(_ x: CGFloat) -> Int { (0...text.count).min { abs(CTLineGetOffsetForStringIndex(line, $0, nil) + 60 - x) < abs(CTLineGetOffsetForStringIndex(line, $1, nil) + 60 - x) }! }
        var right = 0
        for words in ["it", "final draft", "(final draft)", "today", "a letter", "a letter."] {
            // What it cannot read it does not select. That is safe, but it should be rare.
            guard let found = try await part(words, page) else { continue }
            let from = gap(found.from.x * 1280), to = gap(found.to.x * 1280)
            #expect(String(Array(text)[min(from, to)..<max(from, to)]) == words)
            right += 1
        }
        #expect(right >= 5)
    }

    @Test func huntTwoColumnsAreNotMixed() async throws {
        // The same words begin in both columns, and only the left one goes on as asked.
        let page = texts([("the old house was", 60, 200), ("the old house was", 700, 200), ("sold in May", 60, 260), ("torn down", 700, 260)])
        let found = try #require(try await part("the old house was sold in May", page))
        #expect(found.from.x < 0.1 && found.to.x < 0.4 && found.to.y > found.from.y)
        #expect(try await part("the old house was", page) == nil)
    }

    // MARK: Scrolling by itself

    @Test func huntRowsThatDifferOnlyInTheirNumberAreNotTheEnd() async throws {
        // At least one of these pages looks like the one before it in the tiny picture.
        #expect((0..<5).contains { Eyes.change(Eyes.thumb(rows(8 * $0)), Eyes.thumb(rows(8 * $0 + 8))) < 0.002 })
        let pc = HuntPC { _, did in rows(min(40, scrolled(did) * 2)) }, brain = HuntBrain([#"{"do":"scroll_to","words":"Invoice 1038","x":150,"y":300}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(brain.asked[1].contains("found, it is on the screen now"))
    }

    @Test func huntAScrollThatMovedSuchRowsIsNotCalledTheEnd() async throws {
        let pc = HuntPC { _, did in rows(scrolled(did) * 2) }, brain = HuntBrain([#"{"do":"scroll","x":150,"y":300,"amount":4}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(!brain.asked[1].contains("nothing moved"))
    }

    @Test func huntASmallListIsNotSkippedOver() async throws {
        // Four rows are visible, and one notch moves by three.
        let names = ["Avery Jones", "Blake Kim", "Casey Diaz", "Drew Adams", "Emery Cole", "Finley Shah", "Harper Lund", "Indra Bose", "Jules Marin", "Kendall Roy", "Logan Petit", "Morgan Vance", "Noor Aziz", "Oakley Trent", "Parker Quinn", "Quincy Hale"]
        let pc = HuntPC { _, did in
            let first = min(names.count - 4, scrolled(did) * 3)
            return texts((0..<4).map { (names[first + $0], 100, 200 + CGFloat($0) * 60) })
        }
        let brain = HuntBrain([#"{"do":"scroll_to","words":"Finley Shah","x":150,"y":300}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(brain.asked[1].contains("found, it is on the screen now"))
    }

    @Test func huntANumberIsNotFoundInALongerOne() {
        func seen(_ text: String) -> [Word] { [Word(id: 1, text: text, box: .zero)] }
        #expect(!Pilot.shows("Room 1", seen("Room 12")) && !Pilot.shows("Invoice 12", seen("Invoice 128")) && !Pilot.shows("2 items", seen("12 items")))
        #expect(Pilot.shows("Room 1", seen("Room 1, Room 12")) && Pilot.shows("Room 12", seen("Room 12 / 2 beds")))
        #expect(!Pilot.shows("Invoice 1187", seen("Invoice 1188")) && Pilot.shows("Invoice 1180", seen("Invoice 118O")))
    }

    @Test func huntAScrollThatMovesNothingAtAllSaysSo() async throws {
        let pc = HuntPC { _, _ in texts([("Avery Jones", 100, 200)]) }, brain = HuntBrain([#"{"do":"scroll_to","words":"Devon Patel"}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(brain.asked[1].contains("nothing moved at all"))
    }

    // MARK: The owner's words and stop

    @Test func huntTheOwnersWordsEndALongScroll() async throws {
        let pc = HuntPC { _, did in texts([("Page number \(scrolled(did))", 100, 200), ("Shade \(scrolled(did) * 7)", 100, 400)]) }
        let brain = HuntBrain([#"{"do":"scroll_to","words":"Devon Patel","then":[{"do":"press","keys":"enter"}]}"#, done])
        let told = HuntTally()
        let end = try await go(pc, brain, news: {
            guard scrolled(pc.did) == 8, told.hits.isEmpty else { return [] }
            told.hit("once")
            return ["No, stop, the other list"]
        })
        #expect(end == .done("Ready"))
        #expect(scrolled(pc.did) == 8 && !pc.did.contains("press enter"))
        #expect(brain.asked[1].contains("The owner now says: No, stop, the other list"))
    }

    @Test func huntAStopEndsALongScrollAtOnce() async throws {
        let pc = HuntPC { _, did in texts([("Page number \(did.count)", 100, 200), ("Shade \(did.count * 7)", 100, 400)]) }
        let brain = HuntBrain([#"{"do":"scroll_to","words":"Devon Patel"}"#, done])
        let task = Task { try await go(pc, brain) }
        while pc.did.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        let at = pc.did.count
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(pc.did.count <= at + 1)
    }

    @Test func huntTheOwnersWordsEndAWait() async throws {
        let pc = HuntPC { _, _ in texts([("Loading", 100, 200)]) }, brain = HuntBrain([#"{"do":"wait","seconds":20}"#, done]), told = HuntTally(), slow = HuntTally()
        let end = try await Pilot(pc: pc, brain: brain, limits: limits()).run("test", on: { event in
            if case .took(.act, let seconds) = event, seconds > 10 { slow.hit("\(seconds)") }
        }, approve: { _, _ in true }, answer: { _ in nil }, news: {
            // Right before acting it is asked for the third time. The next time is during the wait.
            told.hit("asked")
            return told.hits.count == 4 ? ["Go on"] : []
        })
        #expect(end == .done("Ready") && slow.hits.isEmpty)
        #expect(brain.asked[1].contains("The owner now says: Go on"))
    }

    // MARK: The owner's answer

    @Test func huntTheOwnersAnswerGivesNewTries() async throws {
        let still = texts([("Nothing here", 100, 200)]), press = #"{"do":"press","keys":"down"}"#
        let pc = HuntPC { _, _ in still }
        let brain = HuntBrain([press, press, press, press, press, press, #"{"do":"ask","question":"Shall I press up?"}"#, #"{"do":"press","keys":"up"}"#, done])
        let end = try await go(pc, brain, limits(12), answer: { _ in "Yes" })
        #expect(end == .done("Ready") && pc.did.last == "press up")
    }

    // MARK: Small changes

    @Test func huntAShortSelectionIsNotCalledNothing() async throws {
        let plain = texts([("Ask Bo to call me", 60, 200)], 16)
        let marked = canvas { c in c.setFillColor(CGColor(red: 0.4, green: 0.65, blue: 1, alpha: 1)); c.fill(CGRect(x: 92, y: 720 - 205, width: 18, height: 18)); put(c, "Ask Bo to call me", 60, 200, 16) }
        #expect(Eyes.change(Eyes.thumb(plain), Eyes.thumb(marked)) < 0.002)
        let pc = HuntPC { _, did in did.isEmpty ? plain : marked }
        let brain = HuntBrain([#"{"do":"select_text","words":"Bo","then":[{"do":"press","keys":"ctrl+b"}]}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(pc.did == ["drag", "press ctrl+b"])
    }

    @Test func huntAShortTextThatWasTypedIsNotCalledNothing() async throws {
        let empty = texts([("Name", 60, 200)], 16), full = texts([("Name", 60, 200), ("Bo", 160, 200)], 16)
        #expect(Eyes.change(Eyes.thumb(empty), Eyes.thumb(full)) < 0.002)
        let pc = HuntPC { _, did in did.isEmpty ? empty : full }, brain = HuntBrain([#"{"do":"type","words":"Bo"}"#, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(!brain.asked[1].contains("the screen looks the same as before"))
    }

    // MARK: Looking closer, and the last check

    @Test func huntAThirdCloserLookIsRefusedInPlainWords() async throws {
        let pc = HuntPC { _, _ in texts([("Code S0O8", 100, 200)]) }, look = #"{"do":"look_closer","text":1}"#
        let brain = HuntBrain([look, look, look, done])
        #expect(try await go(pc, brain) == .done("Ready"))
        #expect(brain.asked[3].contains("already looked closer twice") && !brain.asked[3].contains("\"do\" must be"))
    }

    @Test func huntTheLastCheckSeesTheWholeScreen() async throws {
        let pc = HuntPC { _, did in did.count % 2 == 0 ? texts([("Code S0O8", 100, 200)]) : texts([("Code S0O8", 100, 200), ("Another long line of this page", 100, 400)]) }, press = #"{"do":"press","keys":"down"}"#
        let brain = HuntBrain([press, press, press, press, press, #"{"do":"look_closer","text":1}"#, done, done])
        #expect(try await go(pc, brain, limits(12)) == .done("Ready"))
        try #require(brain.asked.count == 8)
        #expect(brain.asked[7].contains("You want to finish and say") && brain.pictures[7] == brain.pictures[5])
    }

    // MARK: Writing that this Mac cannot read

    @Test func huntHindiWordsAreNotCalledMissing() async throws {
        let page = texts([("नमस्ते दुनिया", 60, 200), ("Settings", 60, 300)])
        let pc = HuntPC { _, _ in page }
        let brain = HuntBrain([#"{"do":"scroll_to","words":"नमस्ते"}"#, #"{"do":"select_text","words":"दुनिया"}"#, done])
        #expect(try await go(pc, brain) == .done("Ready") && pc.did.isEmpty)
        #expect(brain.asked[1].contains("cannot read that writing") && !brain.asked[1].contains("not there."))
        #expect(brain.asked[2].contains("Click right before the first one"))
        #expect(Eyes.reads("Müller & Söhne, 3½ €") && !Eyes.reads("Привет") && !Eyes.reads("१२"))
    }

    // MARK: Going round in circles

    @Test func huntLookingForTheSameWordsAgainAndAgainIsNoticed() throws {
        let find = try Step.read(#"{"do":"scroll_to","words":"Devon Patel"}"#, sight: sight).act, scroll = try Step.read(#"{"do":"scroll","x":5,"y":5}"#, sight: sight).act
        #expect(Pilot.circling([find, find, find]) && !Pilot.circling([find, find]))
        #expect(!Pilot.circling([scroll, scroll, scroll, scroll]))
    }
}
