import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let listScreen = CGSize(width: 1280, height: 720)

private func listMark(_ number: Int, _ kind: String = "field", _ name: String = "", x: CGFloat = 0.05, y: CGFloat = 0.05,
                      w: CGFloat = 0.4, h: CGFloat = 0.1, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h), on: on)
}

private func listView(_ marks: [AgentMark] = [], words: [String] = [], window: String? = nil,
                      controls: [Control] = [], jpeg: String = "a", wordBox: CGRect? = nil) -> AgentView {
    let area = wordBox ?? CGRect(x: 0.05, y: 0.05, width: 0.4, height: 0.12)
    let px = CGRect(x: area.minX * listScreen.width, y: area.minY * listScreen.height,
                    width: area.width * listScreen.width, height: area.height * listScreen.height)
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element,
             box: CGRect(x: px.minX + 6, y: px.minY + 4 + 22 * CGFloat($0.offset), width: max(20, 10 * CGFloat($0.element.count)), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: listScreen, words: list, thumb: [])
    if window != nil || !controls.isEmpty { seen.controls = ControlList(window: window ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class ListPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _acts: [String] = []
    var acts: [String] { lock.withLock { _acts } }
    private func note(_ text: String) { lock.withLock { _acts.append(text) } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        note(String(format: "click %.2f,%.2f %@ x%d", point.x, point.y, button.rawValue, count))
    }
    func hover(_ point: CGPoint) async throws { note(String(format: "hover %.2f,%.2f", point.x, point.y)) }
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {
        note(String(format: "scroll %@ %d at %.2f,%.2f", down ? "down" : "up", notches, point.x, point.y))
    }
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class ListHelper: Helper, @unchecked Sendable {
    private let lock = NSLock()
    private var _fills = 0
    private var _picks = 0
    private var _ticks = 0
    private let fillAnswer: @Sendable (String) throws -> FormAnswer
    private let pickAnswer: @Sendable (String) throws -> FormAnswer
    private let tickAnswer: @Sendable (Bool) throws -> FormAnswer
    init(fill: @escaping @Sendable (String) throws -> FormAnswer = { _ in FormAnswer(say: "Filled.", done: true, match: true) },
         pick: @escaping @Sendable (String) throws -> FormAnswer = { _ in FormAnswer(say: "Picked.", done: true, match: true) },
         tick: @escaping @Sendable (Bool) throws -> FormAnswer = { _ in FormAnswer(say: "Set.", done: true, match: true) }) {
        fillAnswer = fill; pickAnswer = pick; tickAnswer = tick
    }
    var fills: Int { lock.withLock { _fills } }
    var picks: Int { lock.withLock { _picks } }
    var ticks: Int { lock.withLock { _ticks } }
    func lists() async throws -> HelperLists { HelperLists(can: ["files", "fields"]) }
    func run(_ command: Command) async throws -> String { "Done." }
    func fillField(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer {
        lock.withLock { _fills += 1 }
        return try fillAnswer(text)
    }
    func pickOption(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer {
        lock.withLock { _picks += 1 }
        return try pickAnswer(text)
    }
    func setTick(x: Double, y: Double, window: String, on: Bool) async throws -> FormAnswer {
        lock.withLock { _ticks += 1 }
        return try tickAnswer(on)
    }
}

private final class ListSource: @unchecked Sendable {
    private let lock = NSLock()
    private let views: [AgentView]
    private var used = 0
    init(_ views: [AgentView]) { self.views = views }
    func next() -> AgentView {
        lock.withLock {
            let pick = views[min(used, views.count - 1)]
            used += 1
            return pick
        }
    }
}

private final class ListLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _bars: [String] = []
    private var _asked: [(step: Step, why: String)] = []
    var bars: [String] { lock.withLock { _bars } }
    var asked: [(step: Step, why: String)] { lock.withLock { _asked } }
    func bar(_ text: String) { lock.withLock { _bars.append(text) } }
    func ask(_ step: Step, _ why: String) { lock.withLock { _asked.append((step, why)) } }
}

private func listTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func listHand(pc: ListPC = ListPC(), helper: (any Helper)? = nil, source: ListSource,
                      log: ListLog = ListLog(), yes: Bool = true) -> AgentHand {
    AgentHand(
        pc: pc, helper: helper,
        on: { log.bar($0) },
        approve: { step, why in log.ask(step, why); return yes },
        lookAt: { _, _ in source.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date(timeIntervalSinceReferenceDate: 1000) },
        timings: listTimings()
    )
}

private func listStep(_ act: AgentDo) -> AgentStep { AgentStep(see: "", point: 1, act: act) }

private func noListHelper() -> ListHelper {
    ListHelper(pick: { _ in FormAnswer(say: "There is no list there to choose from.", done: false) })
}

// MARK: Pure list reading

@Test func listReadsEntriesAndMatchesExactlyThenBySingleStart() {
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let germany = listMark(10, "list", "Germany", x: 0.1, y: 0.30, w: 0.2, h: 0.05)
    let ghana = listMark(11, "link", "Ghana", x: 0.1, y: 0.36, w: 0.2, h: 0.05)
    let far = listMark(12, "link", "Germany", x: 0.7, y: 0.30, w: 0.1, h: 0.04)
    let view = listView([box, germany, ghana, far])
    let rows = AgentPickList.entries(in: view, around: box, appearedSince: nil, minCount: 2)
    #expect(rows.map(\.number) == [10, 11])

    // Exact name wins over a starting match.
    let france = listMark(13, "menu", "France", x: 0.1, y: 0.42, w: 0.2, h: 0.05)
    let frank = listMark(14, "option", "Frankfurt", x: 0.1, y: 0.48, w: 0.2, h: 0.05)
    let all = [germany, ghana, france, frank]
    #expect(AgentPickList.bestMatch("Germany", in: all) == .one(germany))
    #expect(AgentPickList.bestMatch("germany", in: all) == .one(germany))
    #expect(AgentPickList.bestMatch("Gha", in: all) == .one(ghana))
    // Two entries start with it: no guess.
    #expect(AgentPickList.bestMatch("Fran", in: all) == .several([france, frank]))
    // A neighbour with letters swapped is never chosen.
    #expect(AgentPickList.bestMatch("Germani", in: all) == .none)
    // Text entries count in a column of short texts.
    let box2 = listMark(5, "field", "Pick", x: 0.1, y: 0.1, w: 0.4, h: 0.06)
    let texts = [listMark(20, "text", "Arabic", x: 0.1, y: 0.2, w: 0.1, h: 0.035),
                 listMark(21, "text", "English", x: 0.1, y: 0.26, w: 0.1, h: 0.035)]
    let textRows = AgentPickList.entries(in: listView([box2] + texts), around: box2, appearedSince: nil, minCount: 2)
    #expect(textRows.map(\.number) == [20, 21])
}

@Test func aLongerNumberIsNotAStartingMatch() {
    for name in ["Size 120", "Size 12.5", "Size 12,5"] {
        let row = listMark(5, "list", name)
        #expect(AgentPickList.bestMatch("Size 12", in: [row]) == .none)
    }
    let row = listMark(6, "list", "Size 12 cm")
    #expect(AgentPickList.bestMatch("Size 12", in: [row]) == .one(row))
}

@Test func openingAListCanGiveTheBoxNumberToAnEntryOrSearchField() {
    let box = listMark(1, "field", "Language")
    let old = listView([box])
    let entry = listMark(1, "list", "English", y: 0.21, h: 0.04)
    let opened = listView([entry, listMark(2, "field", "Language")])
    let rows = AgentPickList.entries(in: opened, around: box, appearedSince: old, minCount: 1)
    #expect(rows == [entry])
    #expect(AgentPickList.stillThere(entry, in: opened, around: box) == entry)

    let search = listMark(1, "field", "Search", y: 0.16, h: 0.04)
    let row = listMark(2, "list", "English", y: 0.21, h: 0.04)
    let searchable = listView([search, row, listMark(3, "field", "Language")])
    #expect(AgentPickList.searchField(in: searchable, box: box, entries: [row], since: old) == search)
}

@Test func listReadsControlsAndAppearedOnly() {
    let box = listMark(4, "field", "Languages", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let controls = [Control(id: 1, kind: "listitem", name: "Arabic", box: CGRect(x: 0.1, y: 0.30, width: 0.2, height: 0.05)),
                    Control(id: 2, kind: "link", name: "English", box: CGRect(x: 0.1, y: 0.36, width: 0.2, height: 0.05)),
                    Control(id: 3, kind: "list", name: "Languages", box: CGRect(x: 0.1, y: 0.30, width: 0.2, height: 0.12))]
    let open = listView([box], window: "Page", controls: controls)
    let rows = AgentPickList.entries(in: open, around: box, appearedSince: nil, minCount: 2)
    #expect(rows.map(\.name) == ["Arabic", "English"])
    // When they already stood in the older view, they did not appear.
    #expect(AgentPickList.entries(in: open, around: box, appearedSince: open, minCount: 1).isEmpty)
}

@Test func listFindsItsOwnSearchFieldAndReadsChips() {
    let box = listMark(4, "field", "Languages", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let search = listMark(5, "field", "Search", x: 0.1, y: 0.29, w: 0.4, h: 0.035)
    let entry = listMark(10, "list", "English", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let found = AgentPickList.searchField(in: listView([box, search, entry]), box: box, entries: [entry])
    #expect(found?.number == 5)
    #expect(AgentPickList.searchField(in: listView([box, entry]), box: box, entries: [entry]) == nil)

    let chip = listMark(30, "text", "Arabic", x: 0.11, y: 0.225, w: 0.07, h: 0.025)
    let x = listMark(31, "text", "×", x: 0.185, y: 0.225, w: 0.015, h: 0.025)
    let withChip = listView([box, chip, x, entry])
    #expect(AgentPickList.chosenChips(in: withChip, box: box.box, excluding: "English") == ["Arabic"])
    #expect(AgentPickList.chosenChips(in: withChip, box: box.box, excluding: "Arabic").isEmpty)
    let combined = listMark(32, "button", "Urdu ×", x: 0.11, y: 0.225, w: 0.09, h: 0.025)
    #expect(AgentPickList.chosenChips(in: listView([box, combined]), box: box.box, excluding: "English") == ["Urdu"])
    // One plain value without an x is no chip.
    let plain = listMark(33, "text", "Arabic", x: 0.12, y: 0.23, w: 0.07, h: 0.025)
    #expect(AgentPickList.chosenChips(in: listView([box, plain]), box: box.box, excluding: "English").isEmpty)
}

@Test func listNotFoundNamesAtMost25ReadableEntries() {
    let names = (1...40).map { "Entry \($0)" }
    let said = AgentHand.notFoundList("\"Missing\"", in: "\"List\"", names: names)
    #expect(said.contains("The list shows:"))
    #expect(said.contains("\"Entry 1\""))
    #expect(said.contains("\"Entry 25\""))
    #expect(!said.contains("\"Entry 26\""))
    #expect(!said.contains("\n"))
    #expect(AgentHand.notFoundList("\"Missing\"", in: "\"List\"", names: []).contains("nothing else"))
}

// MARK: Pick through the fake PC

@Test func pickPageDrawnListClicksBoxThenEntryAndChecksTheBox() async throws {
    let pc = ListPC()
    let helper = noListHelper()
    let box = listMark(4, "field", "Languages", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let arabic = listMark(10, "list", "Arabic", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let english = listMark(11, "list", "English", x: 0.1, y: 0.40, w: 0.2, h: 0.05)
    let before = listView([box], window: "Page", jpeg: "a")
    let open = listView([box, arabic, english], window: "Page", jpeg: "b")
    let after = listView([box], words: ["English"], window: "Page", jpeg: "c", wordBox: box.box)
    let hand = listHand(pc: pc, helper: helper, source: ListSource([before, before, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"English\" in \"Languages\""))
    #expect(helper.picks == 1, "the helper was asked first")
    #expect(pc.acts == ["click 0.30,0.24 left x1", "click 0.20,0.43 left x1"])
}

@Test func pickChecksTheBoxNotTheFirstRowOfTheOpenList() async throws {
    let box = listMark(4, "field", "Language", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let row = listMark(10, "list", "English", x: 0.1, y: 0.281, w: 0.2, h: 0.05)
    let entry = Control(id: 10, kind: "listitem", name: row.name, box: row.box)
    let open = listView([box, row], words: ["English"], window: "Page", controls: [entry], wordBox: row.box)
    let same = listHand(source: ListSource([open]))
    _ = try await same.look()
    let pick = listStep(.pick("English", mark: 4))
    let missed = try await same.perform(pick)
    #expect(missed.end == .cant)
    #expect(!missed.say.contains("Chose"))

    let value = Control(id: 4, kind: "combobox", name: row.name, box: box.box)
    let closed = listView([box], window: "Page", controls: [value], jpeg: "b")
    let changed = listHand(source: ListSource([open, open, closed]))
    _ = try await changed.look()
    let chosen = try await changed.perform(pick)
    #expect(chosen.end == .did)
    #expect(chosen.say.contains("Chose"))
}

@Test func pickAlreadyOpenListSkipsTheBoxClickAndStillReports() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Languages", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let arabic = listMark(10, "list", "Arabic", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let english = listMark(11, "list", "English", x: 0.1, y: 0.40, w: 0.2, h: 0.05)
    let before = listView([box, arabic, english], window: "Page", jpeg: "a")
    let after = listView([box], words: ["English"], window: "Page", jpeg: "b", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["click 0.20,0.43 left x1"])
}

@Test func pickSearchChecksTheNewFieldAndNeverTypesKeysThatLeaveIt() async throws {
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let row = listMark(10, "list", "Arabic", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let before = listView([box], window: "Page")
    for (name, wanted) in [("Password", "India"), ("Search", "India\nJapan"), ("Search", "India\tJapan")] {
        let field = listMark(5, "field", name, x: 0.1, y: 0.29, w: 0.4, h: 0.035)
        let open = listView([box, field, row], window: "Page", jpeg: "b")
        let pc = ListPC()
        let hand = listHand(pc: pc, source: ListSource([before, before, open]))
        _ = try await hand.look()
        let result = try await hand.perform(listStep(.pick(wanted, mark: 4)))
        #expect(result.end == (name == "Password" ? .refused : .cant))
        #expect(pc.acts == ["click 0.30,0.24 left x1"])
    }
}

@Test func pickTypesInTheListsOwnSearchFieldWithoutEnter() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Select Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let search = listMark(5, "field", "Search", x: 0.1, y: 0.29, w: 0.4, h: 0.035)
    let arabic = listMark(10, "list", "Arabic", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let india = listMark(12, "list", "India", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let before = listView([box], window: "Page", jpeg: "a")
    let open = listView([box, search, arabic], window: "Page", jpeg: "b")
    let filtered = listView([box, search, india], window: "Page", jpeg: "c")
    let after = listView([box], words: ["India"], window: "Page", jpeg: "d", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open, filtered, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("India", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"India\" in \"Select Country\""))
    #expect(pc.acts == ["click 0.30,0.24 left x1", "click 0.30,0.31 left x1", "type India", "click 0.20,0.37 left x1"])
}

@Test func pickingChecksTheFieldThatWouldReceiveTheSearchText() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Country", y: 0.2, h: 0.08)
    let code = listMark(5, "field", "Verification code", y: 0.29, h: 0.035)
    let row = listMark(6, "list", "India", y: 0.34, h: 0.05)
    let before = listView([box], window: "Page")
    let open = listView([box, code, row], window: "Page", jpeg: "b")
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("France", mark: 4)))
    #expect(result.end == .refused)
    #expect(pc.acts == ["click 0.25,0.24 left x1"])
}

@Test func pickScrollsTheListUntilTheEntryAppears() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let a = listMark(10, "list", "Albania", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let b = listMark(11, "list", "Algeria", x: 0.1, y: 0.40, w: 0.2, h: 0.05)
    let c = listMark(12, "list", "Andorra", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let d = listMark(13, "list", "India", x: 0.1, y: 0.40, w: 0.2, h: 0.05)
    let before = listView([box], window: "Page", jpeg: "a")
    let open = listView([box, a, b], window: "Page", jpeg: "b")
    let scrolled1 = listView([box, c, d], window: "Page", jpeg: "c")
    let after = listView([box], words: ["India"], window: "Page", jpeg: "d", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open, scrolled1, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("India", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"India\""))
    #expect(pc.acts.filter { $0.hasPrefix("scroll down 3") }.count == 1)
    #expect(pc.acts.last == "click 0.20,0.43 left x1")
}

@Test func pickNotFoundNamesEntriesAndClosesOnlyAListItOpened() async throws {
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let a = listMark(10, "list", "Albania", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let b = listMark(11, "list", "Algeria", x: 0.1, y: 0.40, w: 0.2, h: 0.05)
    let before = listView([box], window: "Page", jpeg: "a")
    let open = listView([box, a, b], window: "Page", jpeg: "b")
    let pc = ListPC()
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open, open, open]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("India", mark: 4)))
    #expect(result.end == .cant)
    #expect(result.say.contains("can't find"))
    #expect(result.say.contains("\"Albania\"") && result.say.contains("\"Algeria\""))
    #expect(pc.acts.contains("press escape"))

    // The list was already open before this step: leave it open.
    let pc2 = ListPC()
    let already = listView([box, a, b], window: "Page", jpeg: "a")
    let hand2 = listHand(pc: pc2, helper: nil, source: ListSource([already, already, already, already]))
    _ = try await hand2.look()
    let result2 = try await hand2.perform(listStep(.pick("India", mark: 4)))
    #expect(result2.end == .cant)
    #expect(!pc2.acts.contains("press escape"))
    #expect(!pc2.acts.contains { $0.hasPrefix("click") })
}

@Test func pickSaysAnotherChipIsAlreadyChosenAndLeavesIt() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Languages", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let chip = listMark(30, "text", "Arabic", x: 0.11, y: 0.225, w: 0.07, h: 0.025)
    let x = listMark(31, "text", "×", x: 0.185, y: 0.225, w: 0.015, h: 0.025)
    let english = listMark(11, "list", "English", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let before = listView([box, chip, x], window: "Page", jpeg: "a")
    let open = listView([box, chip, x, english], window: "Page", jpeg: "b")
    let after = listView([box, chip, x], words: ["English", "Arabic"], window: "Page", jpeg: "c", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"English\" in \"Languages\"."))
    #expect(result.say.contains("\"Arabic\" is chosen there too."))
    #expect(pc.acts == ["click 0.30,0.24 left x1", "click 0.20,0.37 left x1"])
}

@Test func pickOnAnEntryMarkItselfClicksItDirectly() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Languages", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let arabic = listMark(10, "list", "Arabic", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let english = listMark(11, "list", "English", x: 0.1, y: 0.40, w: 0.2, h: 0.05)
    let france = listMark(12, "list", "French", x: 0.1, y: 0.46, w: 0.2, h: 0.05)
    let before = listView([box, arabic, english, france], window: "Page", jpeg: "a")
    let after = listView([box], words: ["English"], window: "Page", jpeg: "b", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 11)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"English\""))
    #expect(pc.acts == ["click 0.20,0.43 left x1"])
}

@Test func pickWithoutWordsAndPasswordAndGuardChecksStayBeforeTheMouse() async throws {
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let view = listView([box], window: "Page", jpeg: "a")
    let emptyHand = listHand(helper: nil, source: ListSource([view]))
    _ = try await emptyHand.look()
    let empty = try await emptyHand.perform(listStep(.pick("", mark: 4)))
    #expect(empty.end == .cant)
    #expect(empty.say.contains("I opened"))

    // A password box is refused before anything is clicked.
    let secret = listMark(4, "field", "Password", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let secretPC = ListPC()
    let secretHand = listHand(pc: secretPC, helper: nil, source: ListSource([listView([secret], window: "Page", jpeg: "a")]))
    _ = try await secretHand.look()
    let refused = try await secretHand.perform(listStep(.pick("English", mark: 4)))
    #expect(refused.end == .refused)
    #expect(refused.say.hasPrefix("Passwords are for the owner to type."))
    #expect(secretPC.acts.isEmpty)

    // The owner's no stops the step before the box is clicked.
    let log = ListLog()
    let guardedPC = ListPC()
    let guarded = listHand(pc: guardedPC, helper: noListHelper(), source: ListSource([view]), log: log, yes: false)
    _ = try await guarded.look()
    let denied = try await guarded.perform(AgentStep(see: "", point: 1, act: .pick("Delete", mark: 4), target: "Country"))
    #expect(denied.end == .refused)
    #expect(log.asked.count >= 1)
    #expect(guardedPC.acts.isEmpty)
}

@Test func pickListAboveTheBoxAndASingleStartingEntry() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.7, w: 0.4, h: 0.08)
    let arabic = listMark(10, "list", "Arabic", x: 0.1, y: 0.60, w: 0.2, h: 0.05)
    let english = listMark(11, "list", "English", x: 0.1, y: 0.54, w: 0.2, h: 0.05)
    let before = listView([box], window: "Page", jpeg: "a")
    let open = listView([box, arabic, english], window: "Page", jpeg: "b")
    let after = listView([box], words: ["English"], window: "Page", jpeg: "c", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("Eng", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"Eng\" in \"Country\""))
    #expect(pc.acts.count == 2)
    #expect(pc.acts.first == "click 0.30,0.74 left x1")
    #expect(pc.acts.last?.hasPrefix("click 0.20,") == true)
}

// MARK: Fill read-back and the list message

private func fillHand(helper: ListHelper, source: ListSource, pc: ListPC = ListPC()) -> AgentHand {
    listHand(pc: pc, helper: helper, source: source)
}

@Test func fillHelperMismatchIsCheckedAgainstThePictureAfterSettling() async throws {
    let field = listMark(5, "field", "First Name", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let before = listView([field], window: "Form", jpeg: "a")
    // Helper says it does not match, though the box shows exactly the words: no false alarm.
    for answer in [FormAnswer(say: "Filled.", done: true, match: false), FormAnswer(say: "Filled.", done: true)] {
        let after = listView([field], words: ["John"], window: "Form", jpeg: "b", wordBox: field.box)
        let helper = ListHelper(fill: { _ in answer })
        let hand = fillHand(helper: helper, source: ListSource([before, before, after, after]))
        _ = try await hand.look()
        let result = try await hand.perform(listStep(.fill("John", mark: 5)))
        #expect(result.end == .did, "\(result.say)")
        #expect(result.say.contains("The box now says exactly that"), "\(result.say)")
        #expect(!result.say.contains("something else"))
    }
    // A cut reading in a narrow box that starts the words is right too.
    let cut = listView([field], words: ["john.doe@example.co"], window: "Form", jpeg: "b", wordBox: field.box)
    let helper = ListHelper(fill: { _ in FormAnswer(say: "Filled.", done: true, match: false) })
    let hand = fillHand(helper: helper, source: ListSource([before, before, cut, cut]))
    _ = try await hand.look()
    let cutResult = try await hand.perform(listStep(.fill("john.doe@example.com", mark: 5)))
    #expect(cutResult.end == .did, "\(cutResult.say)")
    #expect(cutResult.say.contains("part of it, and that part is right"))
    #expect(!cutResult.say.contains("something else"))
    // Nothing readable in the box: say so, not that it holds something else.
    let blank = listView([field], window: "Form", jpeg: "b")
    let hand2 = fillHand(helper: ListHelper(fill: { _ in FormAnswer(say: "Filled.", done: true, match: false) }),
                         source: ListSource([before, before, blank, blank]))
    _ = try await hand2.look()
    let blankResult = try await hand2.perform(listStep(.fill("John", mark: 5)))
    #expect(blankResult.end == .did, "\(blankResult.say)")
    #expect(blankResult.say.contains("I could not read it back, look in the close-up"))
    #expect(!blankResult.say.contains("something else"))
    // Really another readable value: only then the mismatch sentence.
    let other = listView([field], words: ["Jane"], window: "Form", jpeg: "b", wordBox: field.box)
    let hand3 = fillHand(helper: ListHelper(fill: { _ in FormAnswer(say: "Filled.", done: true, match: false) }),
                         source: ListSource([before, before, other, other]))
    _ = try await hand3.look()
    let otherResult = try await hand3.perform(listStep(.fill("John", mark: 5)))
    #expect(otherResult.say.contains("something else"), "\(otherResult.say)")
    // Spaces are normalised before comparing: two spaces in the words match one in the box.
    let spaced = listView([field], words: ["John", "Doe"], window: "Form", jpeg: "b", wordBox: field.box)
    let hand4 = fillHand(helper: ListHelper(fill: { _ in FormAnswer(say: "Filled.", done: true, match: false) }),
                         source: ListSource([before, before, spaced, spaced]))
    _ = try await hand4.look()
    let spacedResult = try await hand4.perform(listStep(.fill("John  Doe", mark: 5)))
    #expect(spacedResult.end == .did, "\(spacedResult.say)")
    #expect(spacedResult.say.contains("The box now says exactly that"), "\(spacedResult.say)")
}

@Test func fillOnAReadOnlyBoxSaysToPickButAComboboxThatTakesWordsIsFilled() async throws {
    let field = listMark(5, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let before = listView([field], window: "Page", jpeg: "a")
    let pc = ListPC()
    let hand = fillHand(helper: ListHelper(fill: { _ in FormAnswer(say: "That box is read only.", done: false) }),
                        source: ListSource([before, before]), pc: pc)
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.fill("English", mark: 5)))
    #expect(result.end == .cant)
    #expect(result.say == AgentHand.readOnlyBox)
    #expect(pc.acts.isEmpty)

    // The file name in a Save window and the search box of many pages are comboboxes that take words.
    let control = Control(id: 1, kind: "combobox", name: "Country", box: field.box)
    let comboView = listView([field], window: "Page", controls: [control], jpeg: "a")
    let helper = ListHelper()
    let combo = fillHand(helper: helper, source: ListSource([comboView]))
    _ = try await combo.look()
    let comboResult = try await combo.perform(listStep(.fill("notes", mark: 5)))
    #expect(comboResult.end == .did, "\(comboResult.say)")
    #expect(helper.fills == 1)
}

@Test func pickDoesNotTakeTheWordsBelowABoxForAnOpenList() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let label = listMark(5, "text", "Your city", x: 0.1, y: 0.30, w: 0.2, h: 0.03)
    let next = listMark(6, "text", "Write it in English", x: 0.1, y: 0.34, w: 0.3, h: 0.03)
    let a = listMark(10, "list", "Arabic", x: 0.1, y: 0.29, w: 0.2, h: 0.05)
    let b = listMark(11, "list", "English", x: 0.1, y: 0.35, w: 0.2, h: 0.05)
    let before = listView([box, label, next], window: "Page", jpeg: "a")
    let open = listView([box, a, b], window: "Page", jpeg: "b")
    let after = listView([box, label, next], words: ["English"], window: "Page", jpeg: "c", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([before, before, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["click 0.30,0.24 left x1", "click 0.20,0.38 left x1"] || pc.acts == ["click 0.30,0.24 left x1", "click 0.20,0.37 left x1"], "\(pc.acts)")
}

@Test func pickDoesNotReopenAListOnTopOfAnotherButton() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let a = listMark(10, "text", "Arabic", x: 0.1, y: 0.30, w: 0.2, h: 0.04)
    let b = listMark(11, "text", "English", x: 0.1, y: 0.36, w: 0.2, h: 0.04)
    let open = listView([box, a, b], window: "Page")
    let send = listMark(4, "button", "Send", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let closed = listView([send], window: "Page", jpeg: "b")
    let hand = listHand(pc: pc, source: ListSource([open, open, closed]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 4)))
    #expect(result.end == .cant)
    #expect(pc.acts == ["click 0.30,0.24 left x1"])
}

@Test func pickOpensAListOfPlainWordsAgainWhenItsOwnClickClosedIt() async throws {
    let pc = ListPC()
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let a = listMark(10, "text", "Arabic", x: 0.1, y: 0.30, w: 0.2, h: 0.04)
    let b = listMark(11, "text", "English", x: 0.1, y: 0.36, w: 0.2, h: 0.04)
    let open = listView([box, a, b], window: "Page", jpeg: "a")
    let closed = listView([box], window: "Page", jpeg: "b")
    let after = listView([box], words: ["English"], window: "Page", jpeg: "c", wordBox: box.box)
    let hand = listHand(pc: pc, helper: noListHelper(), source: ListSource([open, open, closed, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.pick("English", mark: 4)))
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["click 0.30,0.24 left x1", "click 0.30,0.24 left x1", "click 0.20,0.38 left x1"], "\(pc.acts)")
}

@Test func aPageSearchBesideTheListDoesNotReceiveTheWantedOption() {
    let box = listMark(4, "field", "Country", y: 0.2, h: 0.08)
    let pageSearch = listMark(2, "field", "Search", y: 0.13, h: 0.05)
    let listSearch = listMark(5, "field", "Filter", y: 0.29, h: 0.035)
    let row = listMark(6, "list", "India", y: 0.34, h: 0.05)
    let page = listView([pageSearch, box])
    let open = listView([pageSearch, box, row])
    #expect(AgentPickList.searchField(in: open, box: box, entries: [row], since: page) == nil)
    let both = listView([pageSearch, box, listSearch, row])
    #expect(AgentPickList.searchField(in: both, box: box, entries: [row], since: page) == listSearch)
}

@Test func theNextBoxOfThePageIsNoSearchFieldOfTheList() {
    let box = listMark(4, "field", "Country", x: 0.1, y: 0.2, w: 0.4, h: 0.08)
    let city = listMark(6, "field", "City", x: 0.1, y: 0.42, w: 0.4, h: 0.06)
    let entry = listMark(10, "list", "Arabic", x: 0.1, y: 0.34, w: 0.2, h: 0.05)
    let page = listView([box, city])
    #expect(AgentPickList.searchField(in: listView([box, city, entry]), box: box, entries: [entry], since: page) == nil)
    #expect(AgentPickList.searchField(in: listView([box, city, entry]), box: box, entries: [entry], since: listView([box])) == city)
}

// MARK: Tick gives one true sentence

@Test func tickDoesNotReportTheStateOfTheSwitchThatTookItsPlace() async throws {
    let box = listMark(6, "switch", "Notifications", x: 0.1, y: 0.2, w: 0.03, h: 0.03, on: false)
    let before = listView([box], window: "Settings")
    for (name, window) in [("Auto-save", "Settings"), ("Notifications", "Mail")] {
        let other = AgentMark(number: 6, kind: "switch", name: name, box: box.box, on: true)
        let after = listView([other], window: window, jpeg: "b")
        let pc = ListPC()
        let hand = listHand(pc: pc, source: ListSource([before, before, after]))
        _ = try await hand.look()
        let result = try await hand.perform(listStep(.tick(mark: 6, on: true)))
        #expect(result.end == .cant)
        #expect(!result.say.contains("Ticked"))
        #expect(pc.acts.count == 1)
    }
}

@Test func tickReadsTheFreshViewAndWaitsForItToTurn() async throws {
    let box = listMark(6, "checkbox", "Cricket", x: 0.1, y: 0.2, w: 0.03, h: 0.03, on: false)
    let on = AgentMark(number: 6, kind: "checkbox", name: "Cricket", box: box.box, on: true)
    // The helper's read-back disagrees, but the fresh view shows it on: one true sentence.
    let helper = ListHelper(tick: { _ in FormAnswer(say: "Done.", done: true, match: false) })
    let before = listView([box], window: "Form", jpeg: "a")
    let after = listView([on], window: "Form", jpeg: "b")
    let hand = listHand(pc: ListPC(), helper: helper, source: ListSource([before, before, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(listStep(.tick(mark: 6, on: true)))
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say == "Ticked \"Cricket\".")
    #expect(!result.say.contains("other state"))
    #expect(!result.say.contains("still"))

    // Without the helper: the first fresh view still shows off, the next one on.
    let offView = listView([box], window: "Form", jpeg: "b")
    let pc = ListPC()
    let mouse = listHand(pc: pc, helper: nil, source: ListSource([before, before, offView, offView, after]))
    _ = try await mouse.look()
    let turned = try await mouse.perform(listStep(.tick(mark: 6, on: true)))
    #expect(turned.end == .did, "\(turned.say)")
    #expect(turned.say == "Ticked \"Cricket\".")
    #expect(pc.acts == ["click 0.12,0.22 left x1"])

    // It never turns: one honest sentence, never both claims.
    let stuck = listView([box], window: "Form", jpeg: "b")
    let never = listHand(pc: ListPC(), helper: nil, source: ListSource([before, before, stuck, stuck]))
    _ = try await never.look()
    let failed = try await never.perform(listStep(.tick(mark: 6, on: true)))
    #expect(failed.end == .cant)
    #expect(failed.say.contains("still off"))
    #expect(!failed.say.contains("Ticked"))
}
