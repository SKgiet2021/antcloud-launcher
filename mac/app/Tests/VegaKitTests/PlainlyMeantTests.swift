import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let pmScreen = CGSize(width: 1280, height: 720)

private func pmMark(_ number: Int, _ kind: String = "field", _ name: String = "",
                    x: CGFloat = 0.05, y: CGFloat = 0.05, w: CGFloat = 0.4, h: CGFloat = 0.1, on: Bool? = nil) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: CGRect(x: x, y: y, width: w, height: h), on: on)
}

private func pmView(_ marks: [AgentMark] = [], words: [String] = [], window: String? = nil,
                    jpeg: String = "a", wordBox: CGRect? = nil) -> AgentView {
    let area = wordBox ?? CGRect(x: 0.06, y: 0.085, width: 0.4, height: 0.12)
    let px = CGRect(x: area.minX * pmScreen.width, y: area.minY * pmScreen.height,
                    width: area.width * pmScreen.width, height: area.height * pmScreen.height)
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element,
             box: CGRect(x: px.minX + 4, y: px.minY + 2 + 22 * CGFloat($0.offset), width: max(20, 10 * CGFloat($0.element.count)), height: 16))
    }
    var seen = Sight(jpeg: Data(jpeg.utf8), size: pmScreen, words: list, thumb: [])
    if let window { seen.controls = ControlList(window: window, all: []) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: window, sight: seen)
}

private final class PMPC: PC, @unchecked Sendable {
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
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws { note("type \(text)") }
    func press(_ keys: KeyPress) async throws { note("press \(keys.text)") }
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class PMSource: @unchecked Sendable {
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

private final class PMLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [(step: Step, why: String)] = []
    var asked: [(step: Step, why: String)] { lock.withLock { _asked } }
    func ask(_ step: Step, _ why: String) { lock.withLock { _asked.append((step, why)) } }
}

private func pmTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.01; t.settleAgain = 0.01; t.settleAll = 0.05; t.settlePoll = 0.01
    t.hover = 0.001; t.repeatKey = 0.001
    t.closeFront = 0.05; t.closeGone = 0.05; t.closePoll = 0.01
    return t
}

private func pmHand(pc: PMPC = PMPC(), source: PMSource, log: PMLog = PMLog(), yes: Bool = true) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { step, why in log.ask(step, why); return yes },
        lookAt: { _, _ in source.next() },
        changed: { old, new in
            old.jpeg != new.jpeg || old.window != new.window
                || old.sight.words.map(\.text) != new.sight.words.map(\.text)
                || old.marks != new.marks
        },
        now: { Date(timeIntervalSinceReferenceDate: 1000) },
        timings: pmTimings()
    )
}

private func pmStep(_ act: AgentDo, see: String = "", target: String? = nil) -> AgentStep {
    AgentStep(see: see, point: 1, act: act, target: target)
}

private func pmOne(_ extra: [String: String]) throws -> AgentDo {
    var arguments = ["see": "the screen", "point": "1"]
    arguments.merge(extra) { _, new in new }
    guard case .act(let step) = try AgentTalk.read("act", arguments) else { throw PilotError.brain("not an act") }
    return step.act
}

private func pmAct(_ extra: [String: String]) throws -> AgentStep {
    var arguments = ["see": "the screen", "point": "1"]
    arguments.merge(extra) { _, new in new }
    guard case .act(let step) = try AgentTalk.read("act", arguments) else { throw PilotError.brain("not an act") }
    return step
}

// MARK: Parsing

@Test func actWithoutSeeIsNeverRefused() throws {
    guard case .act(let step) = try AgentTalk.read("act", ["do": "click", "mark": "34", "target": "Save"]) else {
        Issue.record("not an act")
        return
    }
    #expect(step.see == "")
    #expect(step.act == .click(mark: 34, double: false, right: false))
    guard case .act(let blank) = try AgentTalk.read("act", ["do": "mute", "see": "   "]) else {
        Issue.record("not an act")
        return
    }
    #expect(blank.see == "")
}

@Test func plainActionNamesAndShapesAreUnderstood() throws {
    let f5 = try #require(KeyPress("f5"))
    let back = try #require(KeyPress("alt+left"))
    let forward = try #require(KeyPress("alt+right"))
    let newTab = try #require(KeyPress("ctrl+t"))
    let closeTab = try #require(KeyPress("ctrl+w"))
    let ctrlT = try #require(KeyPress("ctrl+t"))
    let enter = try #require(KeyPress("enter"))

    try #expect(pmOne(["do": "tap", "mark": "3"]) == .click(mark: 3, double: false, right: false))
    try #expect(pmOne(["do": "select", "mark": "5", "words": "Light"]) == .pick("Light", mark: 5))
    try #expect(pmOne(["do": "choose", "mark": "5", "words": "Dark"]) == .pick("Dark", mark: 5))
    try #expect(pmOne(["do": "check", "mark": "7"]) == .tick(mark: 7, on: true))
    try #expect(pmOne(["do": "check", "mark": "7", "on": "false"]) == .tick(mark: 7, on: false))
    try #expect(pmOne(["do": "uncheck", "mark": "7"]) == .tick(mark: 7, on: false))
    try #expect(pmOne(["do": "enter_text", "mark": "2", "words": "hi"]) == .type("hi", mark: 2, enter: false))
    try #expect(pmOne(["do": "key", "key": "ctrl+t"]) == .press(ctrlT))
    try #expect(pmOne(["do": "hotkey", "keys": "enter"]) == .press(enter))
    try #expect(pmOne(["do": "scroll", "direction": "up", "pages": "2"]) == .scroll(down: false, pages: 2, mark: nil))
    try #expect(pmOne(["do": "maximize_window"]) == .place(nil, "full"))
    try #expect(pmOne(["do": "minimize window", "name": "Steam"]) == .place("Steam", "minimize"))
    try #expect(pmOne(["do": "restore_window"]) == .place(nil, "normal"))
    try #expect(pmOne(["do": "fullscreen"]) == .place(nil, "full"))
    try #expect(pmOne(["do": "reload"]) == .press(f5))
    try #expect(pmOne(["do": "refresh"]) == .press(f5))
    try #expect(pmOne(["do": "back"]) == .press(back))
    try #expect(pmOne(["do": "go forward"]) == .press(forward))
    try #expect(pmOne(["do": "new_tab"]) == .press(newTab))
    try #expect(pmOne(["do": "close_tab"]) == .press(closeTab))
    // Closing a tab is only ever the tab's key, never the window's.
    #expect(try pmOne(["do": "close_tab"]) != .press(try #require(KeyPress("alt+f4"))))
}

@Test func slideReadsPointOrTargetWithoutMark() throws {
    try #expect(pmOne(["do": "slide", "percent": "20", "target": "volume slider"]) == .slide(mark: 0, percent: 20))
    try #expect(pmOne(["do": "slide", "percent": "20", "x": "85", "y": "802"]) == .slide(mark: 0, percent: 20))
    try #expect(pmOne(["do": "slide", "percent": "20", "x": "85", "y": "802", "target": "volume slider"]) == .slide(mark: 0, percent: 20))
    try #expect(pmOne(["do": "slide", "mark": "5", "percent": "40"]) == .slide(mark: 5, percent: 40))
    #expect(throws: PilotError.self) { _ = try pmOne(["do": "slide", "percent": "20"]) }
    #expect(throws: PilotError.self) { _ = try pmOne(["do": "slide", "target": "volume slider"]) }
}

// MARK: Pick

private let pmBox = pmMark(16, "field", "Choose your color dropdown", x: 0.05, y: 0.05, w: 0.4, h: 0.1)
private let pmLight = pmMark(20, "list", "Light", x: 0.05, y: 0.18, w: 0.2, h: 0.05)
private let pmDark = pmMark(21, "list", "Dark", x: 0.05, y: 0.24, w: 0.2, h: 0.05)
private let pmBlue = pmMark(22, "list", "Blue", x: 0.05, y: 0.30, w: 0.2, h: 0.05)

@Test func pickWithoutWordsReadsEntryFromSeeInOpenList() async throws {
    let open = pmView([pmBox, pmLight, pmDark, pmBlue], window: "Page", jpeg: "a")
    let after = pmView([pmBox], words: ["Light"], window: "Page", jpeg: "b", wordBox: pmBox.box)
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([open, open, after, after]))
    _ = try await hand.look()
    let step = try pmAct(["do": "pick", "mark": "16", "see": "Light", "target": "Choose your color dropdown"])
    let result = try await hand.perform(step)
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"Light\""))
    #expect(pc.acts.count == 1)
    #expect(pc.acts.allSatisfy { $0.hasPrefix("click 0.15,") }, "\(pc.acts)")
}

@Test func pickWithoutWordsReadsEntryFromTargetInOpenList() async throws {
    let box = pmMark(16, "field", "Country", x: 0.05, y: 0.05, w: 0.4, h: 0.1)
    let france = pmMark(20, "list", "France", x: 0.05, y: 0.18, w: 0.2, h: 0.05)
    let germany = pmMark(21, "list", "Germany", x: 0.05, y: 0.24, w: 0.2, h: 0.05)
    let open = pmView([box, france, germany], window: "Page", jpeg: "a")
    let after = pmView([box], words: ["France"], window: "Page", jpeg: "b", wordBox: box.box)
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([open, after, after, after]))
    _ = try await hand.look()
    // The target names the entry here: hand it straight to the pick with the box as the mark.
    let hint = AgentTalk.pickHintMark + "France" + AgentTalk.pickHintMark
    let result = try await hand.pickEntry(hint, mark: box, number: 16, view: open)
    #expect(result.end == .did, "\(result.say)")
    #expect(result.say.contains("Chose \"France\""))
    #expect(pc.acts.count == 1)
}

@Test func pickWithoutWordsNeverGuessesBetweenTwoOpenEntries() async throws {
    let open = pmView([pmBox, pmLight, pmDark], window: "Page", jpeg: "a")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([open, open, open]))
    _ = try await hand.look()
    let step = try pmAct(["do": "pick", "mark": "16", "see": "Light or Dark is shown", "target": "Choose your color dropdown"])
    let result = try await hand.perform(step)
    #expect(result.end == .cant, "\(result.say)")
    #expect(result.say.contains("can't tell"))
    #expect(result.say.contains("\"Light\"") && result.say.contains("\"Dark\""))
    #expect(pc.acts.isEmpty)
}

@Test func pickWithoutWordsOpensClosedListAndAnswersWithItsEntries() async throws {
    let before = pmView([pmBox], window: "Page", jpeg: "a")
    let opened = pmView([pmBox, pmLight, pmDark], window: "Page", jpeg: "b")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([before, before, opened, opened, opened]))
    _ = try await hand.look()
    let step = try pmAct(["do": "pick", "mark": "16", "see": ""])
    let result = try await hand.perform(step)
    #expect(result.end == .cant, "\(result.say)")
    #expect(result.say.contains("I opened"))
    #expect(result.say.contains("\"Light\"") && result.say.contains("\"Dark\""))
    #expect(pc.acts == ["click 0.25,0.10 left x1"], "only the box is clicked, no entry: \(pc.acts)")
}

@Test func pickOnAnOpenEntryMarkClicksThatEntryDirectly() async throws {
    let open = pmView([pmBox, pmLight, pmDark], window: "Page", jpeg: "a")
    let after = pmView([pmBox], words: ["Light"], window: "Page", jpeg: "b", wordBox: pmBox.box)
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([open, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(pmStep(.pick("Light", mark: 20)))
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["click 0.15,0.20 left x1"], "\(pc.acts)")
}

@Test func pickOnAnEntryMarkWithoutWordsUsesSee() async throws {
    let open = pmView([pmBox, pmLight, pmDark], window: "Page", jpeg: "a")
    let after = pmView([pmBox], words: ["Light"], window: "Page", jpeg: "b", wordBox: pmBox.box)
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([open, open, after, after]))
    _ = try await hand.look()
    let step = try pmAct(["do": "pick", "mark": "20", "see": "Light", "target": "list Light"])
    let result = try await hand.perform(step)
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["click 0.15,0.20 left x1"], "\(pc.acts)")
}

@Test func pickOnOpenDropdownWithOneEntryChoosesItWithoutOpeningAgain() async throws {
    let open = pmView([pmBox, pmLight], window: "Page", jpeg: "a")
    let after = pmView([pmBox], words: ["Light"], window: "Page", jpeg: "b", wordBox: pmBox.box)
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([open, open, after, after]))
    _ = try await hand.look()
    let result = try await hand.perform(pmStep(.pick("Light", mark: 16)))
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["click 0.15,0.20 left x1"], "the box is never clicked again: \(pc.acts)")
}

@Test func pickFromSeeStillAsksGuardBeforeClicking() async throws {
    let delete = pmMark(20, "list", "Delete", x: 0.05, y: 0.18, w: 0.2, h: 0.05)
    let cancel = pmMark(21, "list", "Cancel", x: 0.05, y: 0.24, w: 0.2, h: 0.05)
    let open = pmView([pmBox, delete, cancel], window: "Page", jpeg: "a")
    let pc = PMPC()
    let log = PMLog()
    let hand = pmHand(pc: pc, source: PMSource([open, open, open]), log: log, yes: false)
    _ = try await hand.look()
    let step = try pmAct(["do": "pick", "mark": "16", "see": "Delete", "target": "Choose your color dropdown"])
    let result = try await hand.perform(step)
    #expect(result.end == .refused, "\(result.say)")
    #expect(!log.asked.isEmpty)
    #expect(pc.acts.isEmpty)
}

// MARK: Slide

private let pmVolume = pmMark(5, "slider", "Volume", x: 0.1, y: 0.4, w: 0.8, h: 0.04)
private let pmPlayback = pmMark(6, "slider", "Playback", x: 0.1, y: 0.6, w: 0.8, h: 0.04)

@Test func slideWithoutMarkUsesTheTargetNamedSlider() async throws {
    let view = pmView([pmVolume, pmPlayback], window: "Player", jpeg: "a")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([view, view, view]))
    _ = try await hand.look()
    let result = try await hand.slide(mark: nil, number: 0, percent: 25, view: view, target: "volume slider")
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts.last == "click 0.30,0.42 left x1", "\(pc.acts)")
    #expect(!pc.acts.contains { $0.contains("0.50,0.62") })
}

@Test func slideRefusesASeekBarWhenVolumeWasWanted() async throws {
    let seek = pmMark(6, "slider", "Seek slider", x: 0.1, y: 0.6, w: 0.8, h: 0.04)
    let view = pmView([pmVolume, seek], window: "Player", jpeg: "a")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([view]))
    _ = try await hand.look()
    let given = try await hand.slide(mark: seek, number: 6, percent: 50, view: view, target: "Seek slider", jobWords: "Turn down the volume")
    #expect(given.end == .cant, "\(given.say)")
    #expect(given.say.contains("not the volume"))
    #expect(pc.acts.isEmpty)
    let targeted = try await hand.slide(mark: nil, number: 0, percent: 50, view: view, target: "volume")
    #expect(targeted.end == .did, "\(targeted.say)")
    #expect(pc.acts.last?.contains("0.50,0.42") == true, "\(pc.acts)")
}

@Test func slideOnANumberThatIsNotASliderUsesTheSliderBesideIt() async throws {
    let label = pmMark(47, "button", "Volume", x: 0.1, y: 0.38, w: 0.08, h: 0.05)
    let slider = pmMark(5, "slider", "Volume", x: 0.22, y: 0.4, w: 0.6, h: 0.04)
    let view = pmView([label, slider], window: "Player", jpeg: "a")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([view, view, view]))
    _ = try await hand.look()
    let result = try await hand.slide(mark: label, number: 47, percent: 50, view: view, target: "volume slider")
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts.contains("click 0.52,0.42 left x1"), "\(pc.acts)")
}

@Test func slideOnAVolumeButtonRevealsTheSliderThatAppears() async throws {
    let mute = pmMark(30, "button", "Mute", x: 0.8, y: 0.8, w: 0.06, h: 0.06)
    let before = pmView([mute], window: "Player", jpeg: "a")
    let volume = pmMark(31, "slider", "Volume", x: 0.6, y: 0.85, w: 0.2, h: 0.02)
    let shown = pmView([mute, volume], window: "Player", jpeg: "b")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([shown, shown, shown]))
    let result = try await hand.slide(mark: nil, number: 0, percent: 30, view: before, target: "volume slider")
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["hover 0.83,0.83", "click 0.66,0.86 left x1"], "\(pc.acts)")
}

@Test func slideForVolumeRevealsHiddenSliderInsteadOfUsingTheTimeline() async throws {
    let seek = pmMark(6, "slider", "Seek slider", x: 0.1, y: 0.6, w: 0.8, h: 0.04)
    let mute = pmMark(30, "button", "Mute", x: 0.8, y: 0.8, w: 0.06, h: 0.06)
    let before = pmView([seek, mute], window: "Player", jpeg: "a")
    let volume = pmMark(31, "slider", "Volume", x: 0.6, y: 0.85, w: 0.2, h: 0.02)
    let shown = pmView([seek, mute, volume], window: "Player", jpeg: "b")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([shown, shown, shown]))
    let result = try await hand.slide(mark: nil, number: 0, percent: 30, view: before, target: "volume slider")
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts.last == "click 0.66,0.86 left x1", "\(pc.acts)")
}

@Test func slideOnAMuteButtonNumberRevealsTheSliderThatAppears() async throws {
    let mute = pmMark(47, "button", "Mute", x: 0.8, y: 0.8, w: 0.06, h: 0.06)
    let before = pmView([mute], window: "Player", jpeg: "a")
    let volume = pmMark(31, "slider", "Volume", x: 0.6, y: 0.85, w: 0.2, h: 0.02)
    let shown = pmView([mute, volume], window: "Player", jpeg: "b")
    let pc = PMPC()
    let hand = pmHand(pc: pc, source: PMSource([shown, shown, shown]))
    let result = try await hand.slide(mark: mute, number: 47, percent: 30, view: before, target: "volume")
    #expect(result.end == .did, "\(result.say)")
    #expect(pc.acts == ["hover 0.83,0.83", "click 0.66,0.86 left x1"], "\(pc.acts)")
}

@Test func aSlideWithOnlyAPlaceKeepsThePlace() throws {
    let step = try pmAct(["do": "slide", "percent": "20", "x": "85", "y": "802", "picture": "1"])
    #expect(step.act == .slide(mark: 0, percent: 20))
    #expect(step.place?.x == 85)
    #expect(step.place?.y == 802)
}

@Test func namingTheEntryInsteadOfTheBoxIsNoMixUpForPick() {
    let box = pmMark(5, "field", "Language", x: 0.1, y: 0.4, w: 0.4, h: 0.04)
    let view = pmView([box], window: "Form", jpeg: "a")
    #expect(AgentTarget.mismatch("English", act: .pick("English", mark: 5), in: view) == nil)
}
