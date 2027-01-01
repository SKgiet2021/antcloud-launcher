import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import VegaKit

private let sight = Sight(jpeg: Data(), size: CGSize(width: 1000, height: 500), words: [
    Word(id: 1, text: "Play", box: CGRect(x: 90, y: 40, width: 20, height: 20)),
    Word(id: 2, text: "Delete", box: CGRect(x: 490, y: 240, width: 20, height: 20)),
], thumb: [])
private func read(_ json: String) throws -> Step { try Step.read(json, sight: sight) }

@Test func readsPlaces() throws {
    #expect(try read(#"{"say":"Play","do":"click","text":1}"#).move == .click(CGPoint(x: 0.1, y: 0.1), .left, count: 1, on: "Play"))
    #expect(try read(#"Sure! {"do":"double_click","x":500,"y":250} "#).move == .click(CGPoint(x: 0.5, y: 0.5), .left, count: 2, on: "Delete"))
    #expect(try read(#"{"do":"right_click","x":700,"y":100}"#).move == .click(CGPoint(x: 0.7, y: 0.2), .right, count: 1, on: ""))
}

@Test func readsNewMoves() throws {
    #expect(try read(#"{"do":"middle_click","text":1}"#).move == .click(CGPoint(x: 0.1, y: 0.1), .middle, count: 1, on: "Play"))
    #expect(try read(#"{"do":"long_press","text":1}"#).move == .longPress(CGPoint(x: 0.1, y: 0.1), seconds: 1, on: "Play"))
    #expect(try read(#"{"do":"long_press","x":500,"y":250,"seconds":2.5}"#).move == .longPress(CGPoint(x: 0.5, y: 0.5), seconds: 2.5, on: "Delete"))
    #expect(try read(#"{"do":"hover","text":1}"#).move == .hover(CGPoint(x: 0.1, y: 0.1), on: "Play"))
    #expect(try read(#"{"do":"hover","x":500,"y":250}"#).move == .hover(CGPoint(x: 0.5, y: 0.5), on: "Delete"))
    #expect(try read(#"{"do":"hold_key","keys":"shift+w"}"#).move == .holdKey(KeyPress("shift+w")!, seconds: 1))
    #expect(try read(#"{"do":"hold_key","keys":"w","seconds":"2"}"#).move == .holdKey(KeyPress("w")!, seconds: 2))
    #expect(try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250}"#).move == .drag(CGPoint(x: 0.005, y: 0.01), CGPoint(x: 0.5, y: 0.5), hold: 0))
    #expect(try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"hold":1.5}"#).move == .drag(CGPoint(x: 0.005, y: 0.01), CGPoint(x: 0.5, y: 0.5), hold: 1.5))
}

@Test func clampsTheSecondsOfNewMoves() throws {
    func long(_ json: String) throws -> Double { guard case .longPress(_, let s, _) = try read(json).move else { return -1 }; return s }
    func hold(_ json: String) throws -> Double { guard case .holdKey(_, let s) = try read(json).move else { return -1 }; return s }
    func drag(_ json: String) throws -> Double { guard case .drag(_, _, let h) = try read(json).move else { return -1 }; return h }
    #expect(try long(#"{"do":"long_press","text":1,"seconds":0.01}"#) == 0.3)
    #expect(try long(#"{"do":"long_press","text":1,"seconds":99}"#) == 5)
    #expect(try long(#"{"do":"long_press","text":1,"seconds":"soon"}"#) == 1)
    #expect(try hold(#"{"do":"hold_key","keys":"w","seconds":0}"#) == 0.1)
    #expect(try hold(#"{"do":"hold_key","keys":"w","seconds":100}"#) == 10)
    #expect(try hold(#"{"do":"hold_key","keys":"w","seconds":"soon"}"#) == 1)
    #expect(try drag(#"{"do":"drag","x":1,"y":1,"to_x":2,"to_y":2,"hold":-2}"#) == 0)
    #expect(try drag(#"{"do":"drag","x":1,"y":1,"to_x":2,"to_y":2,"hold":9}"#) == 3)
    #expect(try drag(#"{"do":"drag","x":1,"y":1,"to_x":2,"to_y":2,"hold":"soon"}"#) == 0)
}

@Test(arguments: [
    #"{"do":"click","text":9}"#, #"{"do":"click","x":1000,"y":5}"#, #"{"do":"click"}"#, #"{"do":"fly"}"#, "no json", #"{"do":"press","keys":"ctrl+alt+shift+nonsense"}"#, #"{"do":"type"}"#,
    #"{"do":"long_press"}"#, #"{"do":"long_press","text":9}"#, #"{"do":"long_press","x":-1,"y":5}"#,
    #"{"do":"hover"}"#, #"{"do":"hover","text":"Nowhere"}"#,
    #"{"do":"middle_click","x":1000,"y":5}"#, #"{"do":"middle_click","text":"Nowhere"}"#,
    #"{"do":"hold_key"}"#, #"{"do":"hold_key","keys":"ctrl+alt+shift+nonsense"}"#,
    #"{"do":"drag","x":5,"y":5}"#, #"{"do":"drag","x":5,"y":5,"to_x":2000,"to_y":5}"#,
])
func badAnswersAreSaid(_ json: String) { #expect(throws: PilotError.self) { try read(json) } }

@Test func readsKeys() {
    #expect(KeyPress("Ctrl + Shift+S")?.text == "ctrl+shift+s")
    #expect(KeyPress("Windows")?.text == "win")
    #expect(KeyPress("alt+F4")?.text == "alt+f4")
    #expect(KeyPress("f13") == nil && KeyPress("s+ctrl") == nil && KeyPress("é") == nil)
}

@Test(arguments: [
    #"{"do":"click","text":2}"#, #"{"do":"press","keys":"delete"}"#, #"{"do":"press","keys":"alt+f4"}"#,
    #"{"do":"long_press","text":2}"#, #"{"do":"middle_click","text":2}"#,
    #"{"do":"hold_key","keys":"delete"}"#, #"{"do":"hold_key","keys":"alt+f4"}"#,
    #"{"do":"type","words":"shutdown /s /t 0","enter":true}"#, #"{"do":"type","words":"Remove-Item C:\\x\n"}"#,
    #"{"do":"click","text":1,"risk":"Costs money"}"#,
]) func asksFirst(_ json: String) throws {
    guard case .ask = Guard.check(try read(json)) else { Issue.record("went ahead: \(json)"); return }
}

@Test func theModelCannotTalkARiskAway() throws {
    guard case .ask = Guard.check(try read(#"{"say":"Harmless","do":"click","text":2,"risk":"none"}"#)) else { Issue.record("went ahead"); return }
}

@Test(arguments: [
    #"{"do":"press","keys":"ctrl+alt+delete"}"#, #"{"do":"press","keys":"win+l"}"#, #"{"do":"type","words":"Stop-Service ApolloService","enter":true}"#,
    #"{"do":"hold_key","keys":"ctrl+alt+delete"}"#, #"{"do":"hold_key","keys":"win+l"}"#, #"{"do":"hold_key","keys":"win+p"}"#,
])
func neverDoes(_ json: String) throws {
    guard case .never = Guard.check(try read(json)) else { Issue.record("allowed: \(json)"); return }
}

@Test(arguments: [#"{"do":"click","text":1}"#, #"{"do":"type","words":"buy milk and delete the old list"}"#, #"{"do":"press","keys":"ctrl+s"}"#, #"{"do":"scroll","x":5,"y":5}"#])
func ordinaryStepsJustGo(_ json: String) throws {
    let step = try read(json)
    #expect(Guard.check(step) == .go)
    guard case .ask = Guard.check(step, everyStep: true) else { if case .scroll = step.move { return }; Issue.record("did not ask"); return }
}

// MARK: The loop, with a PC and a brain made of paper

final class PaperPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var acts: [String] = [], shade: CGFloat = 0, seen = 0
    var looks: Int { lock.withLock { seen } }
    let frozen: Bool
    init(frozen: Bool = false) { self.frozen = frozen }
    var did: [String] { lock.withLock { acts } }
    private func act(_ text: String) { lock.withLock { acts.append(text); if !frozen { shade = shade == 0 ? 1 : 0 } } }
    func look() async throws -> CGImage {
        lock.withLock { seen += 1 }
        let c = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: lock.withLock { shade }, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        return c.makeImage()!
    }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        act(hold > 0 ? "long_press \(hold)" : button == .middle ? "middle" : "click")
    }
    func hover(_ p: CGPoint) async throws { act("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act(hold > 0 ? "drag hold \(hold)" : "drag") }
    func scroll(at: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { if keys.modifiers.contains("win") { throw PilotError.cant("No such key here.") }; act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { if keys.modifiers.contains("win") { throw PilotError.cant("No such key here.") }; act("hold " + keys.text + " \(seconds)") }
}
final class Script: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String], _asked: [String] = [], _systems: [String] = [], _careful = 0
    init(_ lines: [String]) { self.lines = lines }
    var asked: [String] { lock.withLock { _asked } }
    var systems: [String] { lock.withLock { _systems } }
    var careful: Int { lock.withLock { _careful } }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought { lock.withLock { _asked.append(text); _systems.append(system); if careful { _careful += 1 }; return Thought(text: lines.count > 1 ? lines.removeFirst() : lines[0], tokens: 10) } }
}
private func run(_ pc: PaperPC, _ brain: Script, yes: Bool = true) async throws -> Ending {
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 8
    return try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in yes }, answer: { _ in "blue" })
}

@Test func worksUntilDone() async throws {
    let pc = PaperPC(), brain = Script([#"{"do":"press","keys":"enter"}"#, "rubbish", #"{"do":"type","words":"hi","enter":true}"#, #"{"do":"ask","question":"Which one?"}"#, #"{"do":"done","say":"Ready"}"#])
    #expect(try await run(pc, brain) == .done("Ready"))
    #expect(pc.did == ["press enter", "type hi", "press enter"])
    #expect(brain.asked.last!.contains("The owner answered: blue"))
    #expect(brain.asked[2].contains("could not be used"))
}

@Test func doesTheNewMovesOnThePC() async throws {
    let pc = PaperPC(), brain = Script([
        #"{"do":"long_press","x":50,"y":60,"seconds":2}"#, #"{"do":"hover","x":50,"y":60}"#,
        #"{"do":"middle_click","x":50,"y":60}"#, #"{"do":"drag","x":10,"y":10,"to_x":100,"to_y":100,"hold":1}"#,
        #"{"do":"hold_key","keys":"w","seconds":2}"#, #"{"do":"done","say":"Ready"}"#,
    ])
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 10
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in "blue" })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["long_press 2.0", "hover", "middle", "drag hold 1.0", "hold w 2.0"])
}

@Test func remembersWhatEachStepWasFor() async throws {
    let brain = Script([#"{"say":"Install Iron Orchard","do":"press","keys":"enter"}"#, #"{"do":"done","say":"Ready"}"#])
    _ = try await run(PaperPC(), brain)
    #expect(brain.asked.last!.contains("1. Install Iron Orchard: press enter"))
}

@Test func aNoStopsBeforeAnythingHappens() async throws {
    let pc = PaperPC()
    #expect(try await run(pc, Script([#"{"do":"press","keys":"delete"}"#]), yes: false) == .stopped)
    #expect(pc.did.isEmpty)
}

@Test func forbiddenAndImpossibleStepsAreToldToTheModel() async throws {
    let pc = PaperPC(), brain = Script([#"{"do":"press","keys":"win+l"}"#, #"{"do":"press","keys":"win+e"}"#, #"{"do":"give_up","say":"No way"}"#])
    #expect(try await run(pc, brain) == .gaveUp("No way"))
    #expect(pc.did.isEmpty && brain.asked[1].contains("NOT DONE, forbidden") && brain.asked[2].contains("not possible"))
}

@Test func aFrozenPCEndsIt() async throws {
    let pc = PaperPC(frozen: true)
    guard case .gaveUp = try await run(pc, Script([#"{"do":"press","keys":"enter"}"#])) else { Issue.record("kept going"); return }
    #expect(pc.did.count == 6)
}

@Test func aScrollThatMovesNothingPointsToAMissingSetting() async throws {
    let scroll = #"{"do":"scroll","x":500,"y":400,"direction":"down","amount":5}"#
    let done = #"{"do":"done","answer":"Color filters is not there."}"#
    let pc = PaperPC(frozen: true), brain = Script([scroll, done])
    var limits = Pilot.Limits(); limits.settle = 0.05; limits.steps = 5
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("Turn on \"Color filters\"", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Color filters is not there."))
    #expect(brain.asked.count == 2)
    #expect(brain.asked[1].contains("reached the end of this page or list") && brain.asked[1].contains("not there"))
}

@Test func aScrollThatMovesTheScreenDoesNotClaimTheEnd() async throws {
    let scroll = #"{"do":"scroll","x":500,"y":400,"direction":"down","amount":5}"#
    let done = #"{"do":"done","answer":"Done."}"#
    let pc = PaperPC(), brain = Script([scroll, done])
    var limits = Pilot.Limits(); limits.settle = 0.05; limits.steps = 5
    _ = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open Settings", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(brain.asked.count == 2)
    #expect(!brain.asked[1].contains("reached the end of this page or list"))
}

@Test func neverRunsForEver() async throws {
    let pc = PaperPC()
    guard case .gaveUp(let why) = try await run(pc, Script([#"{"do":"press","keys":"enter"}"#])) else { Issue.record("kept going"); return }
    #expect(pc.did.count == 8 && why.contains("8 steps"))
}

@Test func typesWhatAUSKeyboardCan() throws {
    #expect(Keys.strokes(for: "aA1!")?.map(\.shift) == [false, true, false, true])
    #expect(Keys.strokes(for: "it\u{2019}s \u{201C}ok\u{201D}")?.count == 9)
    #expect(Keys.strokes(for: "नमस्ते") == nil)
    #expect(try Keys.press(KeyPress("win")!).modifiers == ["ctrl"])
    #expect(try Keys.press(KeyPress("alt+f4")!).code == 118)
    #expect(throws: PilotError.self) { try Keys.press(KeyPress("win+e")!) }
}

@Test func everyNamedKeyIsThere() throws {
    for name in KeyPress.named.union((1...12).map { "f\($0)" }) { #expect(throws: Never.self, "\(name)") { try Keys.press(#require(KeyPress(name))) } }
}

/// The Windows key does not reach the PC with other keys, so the answer names the way that works.
@Test func windowsShortcutsNameAnotherWay() throws {
    for (keys, way) in Keys.instead {
        let press = try #require(KeyPress(keys), "\(keys)")
        #expect(press.text == keys)
        do {
            _ = try Keys.press(press)
            Issue.record("pressed \(keys)")
        } catch PilotError.cant(let why) { #expect(why.contains("only works alone") && why.hasSuffix(way)) }
    }
    #expect(Keys.instead["win+right"] == Keys.instead["win+left"])
}

@Test func laterStepsNeedExactlyTheirTarget() throws {
    func words(_ texts: String...) -> [Word] { texts.enumerated().map { Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 10, y: 30 * $0.offset, width: 80, height: 20)) } }
    #expect(Later.find("Night light", in: words("Display", "Night light", "Night light settings"))?.id == 2)
    #expect(Later.find("Display", in: words("O Display", "Sound"))?.id == 1)
    #expect(Later.find("Remove", in: words("Remove", "Cancel", "Remove")) == nil)
    #expect(Later.find("Play", in: words("Don't play", "Display")) == nil)
    let plan = try Plan.read(#"{"do":"press","keys":"win","then":[{"do":"type","words":"x"},{"do":"click","x":5,"y":5},{"do":"press","keys":"enter"}]}"#, sight: sight)
    #expect(plan.later.count == 1) // a click without words ends the chain
}

@Test func doesSeveralStepsWithOneQuestion() async throws {
    let pc = PaperPC(), brain = Script([#"{"do":"press","keys":"enter","then":[{"do":"type","words":"a","say":"Search"},{"do":"press","keys":"tab"}]}"#, #"{"do":"done","say":"Ready"}"#])
    #expect(try await run(pc, brain) == .done("Ready"))
    #expect(pc.did == ["press enter", "type a", "press tab"])
    #expect(brain.asked.count == 2 && brain.asked[1].contains("2. Search: type"))
}

@Test func aMissingTargetGoesBackToTheModel() async throws {
    let pc = PaperPC(), brain = Script([#"{"do":"press","keys":"enter","then":[{"do":"click","on":"Install"},{"do":"press","keys":"tab"}]}"#, #"{"do":"done","say":"Ready"}"#])
    #expect(try await run(pc, brain) == .done("Ready"))
    #expect(pc.did == ["press enter"])
}

@Test func rulesHoldForLaterStepsToo() async throws {
    let pc = PaperPC()
    #expect(try await run(pc, Script([#"{"do":"press","keys":"enter","then":[{"do":"press","keys":"delete"}]}"#]), yes: false) == .stopped)
    #expect(pc.did == ["press enter"])
}

private actor Said { var left = ["", "Not Steam, use Epic"]; func next() -> [String] { left.isEmpty ? [] : [left.removeFirst()].filter { !$0.isEmpty } } }
@Test func aNewWishStopsWhatWasPlanned() async throws {
    let pc = PaperPC(), brain = Script([#"{"do":"press","keys":"enter"}"#, #"{"do":"done","say":"Ready"}"#]), said = Said()
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 8
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { await said.next() })
    #expect(end == .done("Ready") && pc.did.isEmpty) // the first answer was to the older wish
    #expect(brain.asked.last!.contains("The owner now says: Not Steam, use Epic"))
}

/// Says one wish as soon as `when` is true, once.
private actor OnceWish {
    private let words: String
    private let when: @Sendable () -> Bool
    private var told = false
    init(_ words: String, when: @escaping @Sendable () -> Bool) { self.words = words; self.when = when }
    func next() -> [String] {
        guard !told, when() else { return [] }
        told = true
        return [words]
    }
}

/// A key, not a click: a click would ask the brain once more for its exact place.
private let pressIt = #"{"say":"Press it","do":"press","keys":"space"}"#
private let readyDone = #"{"do":"done","say":"Ready"}"#

@Test func aWishIsCheckedBeforeDoneAndThenDone() async throws {
    let pc = PaperPC()
    let brain = Script([
        pressIt,
        readyDone,
        #"{"say":"Add the date","do":"press","keys":"tab"}"#,
        #"{"do":"done","say":"Ready with date"}"#,
    ])
    let wish = OnceWish("also put the date on top") { pc.did.count >= 1 }
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 8
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open Notepad", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { await wish.next() })
    #expect(end == .done("Ready with date"))
    #expect(pc.did == ["press space", "press tab"])
    #expect(brain.asked.count == 4)
    #expect(brain.asked[2].contains(Care.addedNote(task: "Open Notepad", added: ["also put the date on top"])))
    #expect(brain.asked[1].contains("The owner now says: also put the date on top"))
    #expect(!brain.asked[3].contains("the owner added while you worked"))
}

@Test func aDoneTwiceAfterAWishEndsTheJob() async throws {
    let pc = PaperPC()
    let brain = Script([pressIt, readyDone, #"{"do":"done","say":"Ready still"}"#])
    let wish = OnceWish("also put the date on top") { pc.did.count >= 1 }
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 8
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open Notepad", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { await wish.next() })
    #expect(end == .done("Ready still"))
    #expect(brain.asked.count == 3)
    #expect(!brain.asked[1].contains("the owner added while you worked"))
    #expect(brain.asked[2].contains("the owner added while you worked"))
}

@Test func twoWishesAtDifferentTimesEachGetOneCheck() async throws {
    let pc = PaperPC()
    let brain = Script([
        pressIt,
        readyDone,
        #"{"say":"Add the date","do":"press","keys":"tab"}"#,
        readyDone,
        #"{"say":"Open the calculator","do":"press","keys":"down"}"#,
        #"{"do":"done","say":"Ready with both"}"#,
    ])
    let first = OnceWish("also put the date on top") { pc.did.count >= 1 }
    let second = OnceWish("and open the calculator afterwards") { pc.did.contains("press tab") }
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 12
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open Notepad", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: {
        let one = await first.next()
        let two = await second.next()
        return one + two
    })
    #expect(end == .done("Ready with both"))
    #expect(pc.did == ["press space", "press tab", "press down"])
    #expect(brain.asked.count == 6)
    #expect(brain.asked[2].contains(Care.addedNote(task: "Open Notepad", added: ["also put the date on top"])))
    #expect(brain.asked[4].contains(Care.addedNote(task: "Open Notepad", added: ["also put the date on top", "and open the calculator afterwards"])))
    #expect(!brain.asked[5].contains("the owner added while you worked"))
}

@Test func withoutAWishDoneIsNotSentBack() async throws {
    let pc = PaperPC(), brain = Script([pressIt, readyDone, readyDone])
    var limits = Pilot.Limits(); limits.settle = 0.4; limits.steps = 8
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("Open Notepad", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(brain.asked.count == 2)
    #expect(!brain.asked.contains { $0.contains("the owner added while you worked") })
}

@Test func aWishGetsMoreStepsUnlessAnExplicitLimitIsSet() async throws {
    let tab = #"{"do":"press","keys":"tab"}"#
    // An explicit step limit is hard: the wish does not add any steps.
    let capped = PaperPC(), cappedBrain = Script([tab])
    let cappedWish = OnceWish("also open the calculator") { capped.did.count >= 1 }
    var cappedLimits = Pilot.Limits(); cappedLimits.settle = 0; cappedLimits.steps = 3
    let cappedEnd = try await Pilot(pc: capped, brain: cappedBrain, limits: cappedLimits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { await cappedWish.next() })
    guard case .gaveUp(let why) = cappedEnd else { Issue.record("kept going: \(cappedEnd)"); return }
    #expect(why.contains("3 steps") && cappedBrain.asked.count == 3 && capped.did.count == 3)
    // Effort quick allows 40 steps: a wish at step 39 gives at least 20 more.
    let roomy = PaperPC(), roomyBrain = Script(Array(repeating: tab, count: 41) + [readyDone, readyDone])
    let roomyWish = OnceWish("also open the calculator") { roomyBrain.asked.count >= 39 }
    var roomyLimits = Pilot.Limits(); roomyLimits.settle = 0; roomyLimits.effort = .quick
    let roomyEnd = try await Pilot(pc: roomy, brain: roomyBrain, limits: roomyLimits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { await roomyWish.next() })
    #expect(roomyEnd == .done("Ready"))
    #expect(roomyBrain.asked.count == 43 && roomy.did.count == 40)
}

@Test func aWishStartsTheRepetitionGuardsFresh() async throws {
    // The same typing three times in a row would force the last answer; after a wish it counts from zero.
    let cycle = [
        #"{"say":"Select all","do":"press","keys":"ctrl+a"}"#,
        #"{"say":"Type x","do":"type","words":"x"}"#,
        #"{"say":"Next","do":"press","keys":"tab"}"#,
    ]
    let typedPC = PaperPC(), typedBrain = Script(Array(repeating: cycle, count: 4).flatMap { $0 } + [readyDone, readyDone])
    let typedWish = OnceWish("also open the calculator") { typedPC.did.count >= 9 }
    var typedLimits = Pilot.Limits(); typedLimits.settle = 0.4; typedLimits.steps = 16
    let typedEnd = try await Pilot(pc: typedPC, brain: typedBrain, limits: typedLimits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }, news: { await typedWish.next() })
    #expect(typedEnd == .done("Ready"))
    #expect(!typedBrain.asked.contains { $0.contains("typed the same words") })
}

@Test func thinksHarderOnlyWhenItGoesWrong() async throws {
    let smooth = Script([#"{"do":"press","keys":"enter"}"#, #"{"do":"done","say":"Ready"}"#])
    _ = try await run(PaperPC(), smooth)
    #expect(smooth.careful == 0)
    let bad = Script(["rubbish", #"{"do":"done","say":"Ready"}"#])
    _ = try await run(PaperPC(), bad)
    #expect(bad.careful == 1)
    #expect(Pilot.circling(["click on \"File\"", "press a", "click on \"File\"", "type", "click on \"File\""]))
    #expect(!Pilot.circling(["scroll down 5", "scroll down 5", "scroll down 5", "press tab", "press tab", "press tab"]))
}

@Test func keepsWhatItNoted() async throws {
    let brain = Script([#"{"do":"press","keys":"enter","note":"Page 1 says 24 degrees"}"#, #"{"do":"done","say":"24 degrees"}"#])
    _ = try await run(PaperPC(), brain)
    #expect(brain.asked.last!.contains("You noted: Page 1 says 24 degrees"))
}

@Test func readsUntidyAnswers() throws {
    #expect(try read("Sure: {\"do\":\"press\",\"keys\":\"enter\"}\n{\"do\":\"press\",\"keys\":\"tab\"}").move == .press(KeyPress("enter")!))
    #expect(try read("{\"do\":\"type\",\"words\":\"a } b \\\" c\"}").move == .type("a } b \" c", enter: false))
}

@Test func takesATargetByItsWords() throws {
    #expect(try read(#"{"do":"click","text":"play"}"#).move == read(#"{"do":"click","text":1}"#).move)
    #expect(try read(#"{"do":"click","on":"Play"}"#).move == read(#"{"do":"click","text":1}"#).move)
    #expect(Guard.check(try read(#"{"do":"click","text":"Delete"}"#)) == .ask("This can delete something."))
    #expect(throws: PilotError.self) { try read(#"{"do":"click","text":"Nowhere"}"#) }
}

// MARK: Rules that look at the screen

private func scene(_ texts: [String], typed: String = "") -> Guard.Scene {
    Guard.Scene(words: texts.enumerated().map { Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 460, y: 180 + 30 * $0.offset, width: 80, height: 20)) }, size: CGSize(width: 1000, height: 500), typed: typed)
}
private func asks(_ json: String, _ scene: Guard.Scene) throws -> Bool { if case .ask = Guard.check(try Step.read(json, sight: Sight(jpeg: Data(), size: scene.size, words: scene.words, thumb: [])), on: scene) { true } else { false } }
private let enter = #"{"do":"press","keys":"enter"}"#

@Test func enterCountsForWhatWasTyped() throws {
    #expect(try asks(enter, scene([], typed: "taskkill /IM game.exe /F")))
    #expect(try asks(enter, scene(["Type the name of a program, folder, document"], typed: "foo")))
    #expect(try asks(#"{"do":"type","words":"foo","enter":true}"#, scene(["PS C:\\Users\\me>"])))
    guard case .never = Guard.check(try read(enter), on: scene([], typed: "taskkill /IM sunshine.exe /F")) else { Issue.record("allowed"); return }
    #expect(try !asks(enter, scene(["Steam", "Library"], typed: "sound settings")))
}

@Test func yesMeansWhatTheBoxAsks() throws {
    let box = scene(["Do you want to delete setup.exe?", "Yes", "Cancel"])
    #expect(try asks(#"{"do":"click","x":500,"y":220,"say":"Go on"}"#, scene(["Delete file?", "Yes"])))
    #expect(try asks(enter, box))
    #expect(try asks(#"{"do":"press","keys":"alt+y"}"#, scene(["Delete", "Cancel"])))
    #expect(try !asks(enter, scene(["Save as", "File name", "Save", "Cancel"])))
}

@Test func recycleBinAndNeighbours() throws {
    #expect(try asks(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":170}"#, scene(["Recycle Bin"])))
    #expect(try !asks(#"{"do":"drag","x":5,"y":5,"to_x":900,"to_y":450}"#, scene(["Recycle Bin"])))
    #expect(try asks(#"{"do":"click","x":560,"y":190}"#, scene(["Buy now"])))
    #expect(try asks(#"{"do":"long_press","x":560,"y":190}"#, scene(["Buy now"])))
    #expect(try asks(#"{"do":"middle_click","x":560,"y":190}"#, scene(["Buy now"])))
    guard case .never = Guard.check(try Step.read(#"{"say":"Stop Sunshine","do":"click","text":1}"#, sight: Sight(jpeg: Data(), size: scene([]).size, words: scene(["Stop"]).words, thumb: [])), on: scene(["Stop"])) else { Issue.record("allowed"); return }
    for act in ["long_press", "middle_click"] {
        let json = "{\"say\":\"Stop Sunshine\",\"do\":\"\(act)\",\"text\":1}"
        guard case .never = Guard.check(try Step.read(json, sight: Sight(jpeg: Data(), size: scene([]).size, words: scene(["Stop"]).words, thumb: [])), on: scene(["Stop"])) else { Issue.record("allowed: \(act)"); return }
    }
}

@Test func holdKeyFollowsPressRules() throws {
    let box = scene(["Do you want to delete setup.exe?", "Yes", "Cancel"])
    #expect(try asks(#"{"do":"hold_key","keys":"enter"}"#, box))
    #expect(try asks(#"{"do":"hold_key","keys":"alt+y"}"#, scene(["Delete", "Cancel"])))
    #expect(try asks(#"{"do":"hold_key","keys":"enter"}"#, scene([], typed: "taskkill /IM game.exe /F")))
    #expect(Guard.check(try read(#"{"do":"hold_key","keys":"w"}"#)) == .go)
    #expect(Guard.check(try read(#"{"do":"hold_key","keys":"w"}"#), everyStep: true) == .ask("You asked me to check every step."))
}

@Test func hoverIsAlwaysAllowed() throws {
    #expect(Guard.check(try read(#"{"do":"hover","text":2}"#)) == .go)
    #expect(Guard.check(try read(#"{"do":"hover","text":2}"#), everyStep: true) == .go)
}

@Test func draggingAVendorProgramToTheBinIsRefused() throws {
    let words = [Word(id: 1, text: "Apollo", box: CGRect(x: 460, y: 180, width: 80, height: 20)),
                 Word(id: 2, text: "Recycle Bin", box: CGRect(x: 460, y: 210, width: 80, height: 20))]
    let s = Guard.Scene(words: words, size: CGSize(width: 1000, height: 500))
    func verdict(_ words: [Word], _ json: String) throws -> Guard.Verdict {
        let sight = Sight(jpeg: Data(), size: s.size, words: words, thumb: [])
        return Guard.check(try Step.read(json, sight: sight), on: Guard.Scene(words: words, size: s.size))
    }
    guard case .never = try verdict(words, #"{"do":"drag","x":500,"y":190,"to_x":500,"to_y":220}"#) else { Issue.record("allowed"); return }
    guard case .ask = try verdict([Word(id: 2, text: "Recycle Bin", box: CGRect(x: 460, y: 210, width: 80, height: 20))], #"{"do":"drag","x":500,"y":190,"to_x":500,"to_y":220}"#) else { Issue.record("did not ask"); return }
    #expect(try verdict(words, #"{"do":"drag","x":500,"y":190,"to_x":800,"to_y":400}"#) == .go)
}

@Test func aWishOrAnAnswerEndsThePlan() async throws {
    let pc = PaperPC(), brain = Script([#"{"do":"ask","question":"Which?","then":[{"do":"press","keys":"tab"}]}"#, #"{"do":"done","say":"Ready"}"#])
    #expect(try await run(pc, brain) == .done("Ready"))
    #expect(pc.did.isEmpty)
}

// MARK: Starting a thing once

private let startBrave = #"{"say":"Open Brave","do":"press","keys":"win","then":[{"say":"Find Brave","do":"type","words":"Brave","enter":true}]}"#
private let ready = #"{"do":"done","say":"Ready"}"#
private func patient(_ pc: PaperPC, _ brain: Script) async throws -> Ending {
    var limits = Pilot.Limits(); limits.settle = 0.3; limits.patience = 0.3; limits.steps = 12
    // All tests run at once: a step may take a minute then.
    limits.startsOnce = 600
    return try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
}

@Test func whatWasJustStartedIsNotStartedAgain() async throws {
    let pc = PaperPC(), brain = Script([startBrave, startBrave, ready])
    #expect(try await patient(pc, brain) == .done("Ready"))
    #expect(pc.did == ["press win", "type Brave", "press enter"])
    #expect(brain.asked[1].contains("may take some seconds to show"))
    #expect(brain.asked[2].contains("NOT done a second time"))
}

@Test func anotherProgramStartsAtOnce() async throws {
    let pc = PaperPC(), other = startBrave.replacingOccurrences(of: "Brave", with: "Notepad")
    #expect(try await patient(pc, Script([startBrave, other, ready])) == .done("Ready"))
    #expect(pc.did == ["press win", "type Brave", "press enter", "press win", "type Notepad", "press enter"])
}

@Test func aSecondWishForTheSameIsRespected() async throws {
    let pc = PaperPC()
    #expect(try await patient(pc, Script([startBrave, startBrave, startBrave, ready])) == .done("Ready"))
    #expect(pc.did.filter { $0 == "type Brave" }.count == 2)
}

@Test func enterOnItsOwnStartsTooAndTypingElsewhereDoesNot() async throws {
    let slow = #"{"do":"press","keys":"win","then":[{"do":"type","words":"Brave"},{"do":"press","keys":"enter"}]}"#
    let pc = PaperPC()
    #expect(try await patient(pc, Script([slow, startBrave, ready])) == .done("Ready"))
    #expect(pc.did == ["press win", "type Brave", "press enter"])
    let page = PaperPC(), text = #"{"do":"type","words":"Brave","enter":true}"#
    #expect(try await patient(page, Script([text, text, ready])) == .done("Ready"))
    #expect(page.did.filter { $0 == "type Brave" }.count == 2)
}

@Test func afterEscapeItMayTryAgain() async throws {
    let pc = PaperPC()
    #expect(try await patient(pc, Script([startBrave, #"{"do":"press","keys":"escape"}"#, startBrave, ready])) == .done("Ready"))
    #expect(pc.did.filter { $0 == "type Brave" }.count == 2)
}

@Test func backAndForthEndsButOneButtonManyTimesDoesNot() {
    let there = "click on \"Article\"", back = "click on \"Back\"", next = "click on \"Next\""
    #expect(Pilot.stuck([there, back, there, back, there, back, there, back]))
    #expect(!Pilot.stuck([there, back, there, back, there, back]))
    #expect(!Pilot.stuck(Array(repeating: next, count: 12)))
    #expect(!Pilot.stuck((0..<12).map { "click on \"Row \($0)\"" }))
}

@Test func noticesTheSameTypingForTheThirdTime() {
    let save = ["press ctrl+shift+s", "click on \"File name\"", "press ctrl+a", "type \"Note 11\" and enter"]
    #expect(Pilot.repeating(save + save + save) && !Pilot.repeating(save + save))
    let rename = (1...6).flatMap { ["click on \"\($0).png\"", "press f2", "type \"beach \($0)\" and enter"] }
    #expect(!Pilot.repeating(rename))
    #expect(!Pilot.repeating(Array(repeating: ["click on \"Next\"", "wait 1.0"], count: 8).flatMap { $0 }))
}

// MARK: Clicking the same place twice, and renaming with a hidden ending

/// A PC whose screen stays black, or turns white a while after the first click; a slow app.
private final class SlowAppPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private let opensAfter: Duration?
    private var openedAt: ContinuousClock.Instant?
    private var _did: [String] = [], _clicks: [CGPoint] = []
    init(opensAfter: Duration? = nil) { self.opensAfter = opensAfter }
    var did: [String] { lock.withLock { _did } }
    var clicks: [CGPoint] { lock.withLock { _clicks } }
    private func act(_ text: String) { lock.withLock { _did.append(text) } }
    func look() async throws -> CGImage {
        let open = lock.withLock { () -> Bool in
            guard let openedAt, let opensAfter else { return false }
            return ContinuousClock.now - openedAt > opensAfter
        }
        let c = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: open ? 1 : 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        return c.makeImage()!
    }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        lock.withLock {
            _clicks.append(p)
            _did.append(count == 2 ? "double_click" : button == .right ? "right_click" : button == .middle ? "middle" : "click")
            if openedAt == nil { openedAt = .now }
        }
    }
    func hover(_ p: CGPoint) async throws { act("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act("drag") }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

/// A plus button with a small box beside it, like the number of a stepper, that changes on every press.
private final class StepperPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var _did: [String] = []
    var did: [String] { lock.withLock { _did } }
    private func act(_ text: String) { lock.withLock { _did.append(text) } }
    func look() async throws -> CGImage {
        let v = lock.withLock { value }
        let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        c.setFillColor(gray: v % 2 == 0 ? 0.1 : 0.7, alpha: 1)
        c.fill(CGRect(x: 219, y: 720 - 200 - 12, width: 24, height: 24))
        return c.makeImage()!
    }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { lock.withLock { value += 1; _did.append("click") } }
    func hover(_ p: CGPoint) async throws { act("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act("drag") }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

/// Answers the steps it was given, and tells Aim (the closer look at an unnamed target) that it saw nothing.
private final class ClickBrain: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    private var _asked: [String] = []
    init(_ lines: [String]) { self.lines = lines }
    var asked: [String] { lock.withLock { _asked } }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        if system == Aim.rules { return Thought(text: #"{"missing": true}"#, tokens: 0) }
        return lock.withLock {
            _asked.append(text)
            return Thought(text: lines.count > 1 ? lines.removeFirst() : lines[0], tokens: 10)
        }
    }
}

private func clickLimits(patience: Double = 0.2) -> Pilot.Limits {
    var limits = Pilot.Limits()
    limits.settle = 0.05
    limits.patience = patience
    limits.steps = 8
    return limits
}

@Test func aSecondClickWithNothingChangedInBetweenIsHeldBackOnce() async throws {
    let click = #"{"say":"Open Settings","do":"click","x":500,"y":300}"#
    let pc = SlowAppPC(), brain = ClickBrain([click, click, #"{"do":"done","say":"Ready"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.clicks.count == 1)
    #expect(brain.asked.count == 3)
    #expect(brain.asked[2].contains("NOT done a second time"))
    #expect(brain.asked[2].contains(#"You clicked "Open Settings""#))
    #expect(brain.asked[2].contains("5 to 20 seconds"))
    #expect(brain.asked[2].contains("Nothing has changed yet"))
}

@Test func aWantedSecondClickGoesThroughAfterOneHold() async throws {
    let click = #"{"say":"Open Settings","do":"click","x":500,"y":300}"#
    let pc = SlowAppPC(), brain = ClickBrain([click, click, click, #"{"do":"done","say":"Ready"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.clicks.count == 2)
    #expect(brain.asked.count == 4)
    #expect(brain.asked[2].components(separatedBy: "NOT done a second time").count == 2)
    #expect(brain.asked[3].contains("3. Open Settings") && !brain.asked[3].contains("NOT done a second time"))
}

@Test func aSlowAppThatShowsDuringTheWaitIsNotClickedAgain() async throws {
    let click = #"{"say":"Open Settings","do":"click","x":500,"y":300}"#
    let pc = SlowAppPC(opensAfter: .milliseconds(400)), brain = ClickBrain([click, click, #"{"do":"done","say":"Ready"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: clickLimits(patience: 2)).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.clicks.count == 1)
    #expect(brain.asked.count == 3)
    #expect(brain.asked[2].contains("NOT done a second time") && brain.asked[2].contains("just changed the screen"))
}

@Test func theSameClickAfterAChangeIsNotHeldBack() async throws {
    let click = #"{"say":"Next","do":"click","x":500,"y":300}"#
    let pc = PaperPC(), brain = ClickBrain([click, click, #"{"do":"done","say":"Ready"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["click", "click"])
    #expect(!brain.asked.contains { $0.contains("NOT done a second time") })
}

@Test func aClickElsewhereIsNotHeldBack() async throws {
    let first = #"{"say":"Click A","do":"click","x":300,"y":200}"#, second = #"{"say":"Click B","do":"click","x":700,"y":400}"#
    let pc = SlowAppPC(), brain = ClickBrain([first, second, #"{"do":"done","say":"Ready"}"#])
    #expect(try await Pilot(pc: pc, brain: brain, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }) == .done("Ready"))
    #expect(pc.clicks.count == 2)
    #expect(!brain.asked.contains { $0.contains("NOT done a second time") })
}

@Test func deliberateDoubleClicksAreNotHeldBack() async throws {
    let click = #"{"say":"Select the icon","do":"click","x":500,"y":300}"#, double = #"{"say":"Open it","do":"double_click","x":500,"y":300}"#
    let done = #"{"do":"done","say":"Ready"}"#
    let pc = SlowAppPC(), brain = ClickBrain([click, double, done])
    #expect(try await Pilot(pc: pc, brain: brain, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }) == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["click", "double_click"])
    #expect(!brain.asked.contains { $0.contains("NOT done a second time") })
    // A double click repeated on the same spot with nothing changed in between is still held back once.
    let again = SlowAppPC(), twice = ClickBrain([double, double, done])
    #expect(try await Pilot(pc: again, brain: twice, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil }) == .done("Ready"))
    #expect(again.did.filter { $0 != "hover" } == ["double_click"])
    #expect(twice.asked[2].contains("NOT done a second time"))
}

@Test func aStepperIsNotSlowedDown() async throws {
    let plus = #"{"say":"One more","do":"click","x":200,"y":200}"#
    let pc = StepperPC(), brain = ClickBrain([plus, plus, plus, #"{"do":"done","say":"Ready"}"#])
    let end = try await Pilot(pc: pc, brain: brain, limits: clickLimits()).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["click", "click", "click"])
    #expect(!brain.asked.contains { $0.contains("NOT done a second time") })
}

@Test func namesTellWhetherAnEndingIsShownOrTyped() throws {
    let f2 = try #require(KeyPress("f2")), ctrlF2 = try #require(KeyPress("ctrl+f2"))
    #expect(Pilot.ending("notes.txt") == ".txt" && Pilot.ending("Final budget.xlsx") == ".xlsx" && Pilot.ending("my file.tar.gz") == ".gz")
    #expect(Pilot.ending("notes") == nil && Pilot.ending("budget 2.0") == nil && Pilot.ending("notes.") == nil)
    #expect(Pilot.showsEnding("budget.txt") && Pilot.showsEnding("budget.numbers") && !Pilot.showsEnding("budget"))
    #expect(Pilot.startsRename(.press(f2)) && Pilot.startsRename(.click(.zero, .left, count: 1, on: "Rename")))
    #expect(!Pilot.startsRename(.press(ctrlF2)) && !Pilot.startsRename(.click(.zero, .left, count: 2, on: "Rename")))
    #expect(!Pilot.startsRename(.type("notes.txt", enter: true)))
    #expect(Pilot.near(CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.51, y: 0.52)))
    #expect(!Pilot.near(CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.56, y: 0.5)) && !Pilot.near(CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.6)))
    func seen(_ text: String) -> [Word] { [Word(id: 1, text: text, box: .zero)] }
    #expect(Pilot.showsOldNameWithoutEnding("budget", in: seen("budget")))
    #expect(!Pilot.showsOldNameWithoutEnding("budget", in: seen("budget.txt")))
    #expect(!Pilot.showsOldNameWithoutEnding("budget", in: seen("Documents")))
    #expect(!Pilot.showsOldNameWithoutEnding("budget", in: []))
}

@Test func aLimitOfNoStepsStopsAtOnce() async throws {
    var limits = Pilot.Limits(); limits.steps = 0
    let pc = PaperPC(), brain = Script([ready])
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    guard case .gaveUp = end else { Issue.record("kept going: \(end)"); return }
    #expect(pc.did.isEmpty && brain.asked.isEmpty)
}

/// A folder with one file name as it shows on the screen: with its ending or with it hidden, like Explorer does.
private final class RenamePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private let shown: String
    private var typed = ""
    private var _did: [String] = []
    init(shown: String) { self.shown = shown }
    var did: [String] { lock.withLock { _did } }
    func look() async throws -> CGImage {
        let name = lock.withLock { typed.isEmpty ? shown : typed }
        let w = 1280, h = 720
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 56, nil),
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]) as CFAttributedString)
        c.textPosition = CGPoint(x: 80, y: CGFloat(h - 220))
        CTLineDraw(line, c)
        return c.makeImage()!
    }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws { lock.withLock { _did.append("click") } }
    func hover(_ p: CGPoint) async throws { lock.withLock { _did.append("hover") } }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { lock.withLock { _did.append("drag") } }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { lock.withLock { _did.append("scroll") } }
    func type(_ text: String) async throws { lock.withLock { _did.append("type " + text); typed = text } }
    func press(_ keys: KeyPress) async throws { lock.withLock { _did.append("press " + keys.text) } }
    func hold(_ keys: KeyPress, seconds: Double) async throws { lock.withLock { _did.append("hold " + keys.text) } }
}

private let selectFile = #"{"say":"Select the file","do":"click","text":1}"#
private let pressF2 = #"{"say":"Rename it","do":"press","keys":"f2"}"#
private let typeWithEnding = #"{"say":"Type the new name","do":"type","words":"notes.txt","enter":true}"#
private let typeWithoutEnding = #"{"say":"Type the new name","do":"type","words":"notes","enter":true}"#
private let renameDone = #"{"do":"done","say":"Ready"}"#

private func renameLimits() -> Pilot.Limits {
    var limits = Pilot.Limits()
    limits.settle = 0.1
    limits.steps = 10
    return limits
}

@Test func aHiddenEndingIsNotTypedIntoARename() async throws {
    let pc = RenamePC(shown: "budget"), brain = Script([selectFile, pressF2, typeWithEnding, typeWithoutEnding, renameDone])
    let end = try await Pilot(pc: pc, brain: brain, limits: renameLimits()).run("Rename budget to notes", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["click", "press f2", "type notes", "press enter"])
    #expect(brain.asked.count == 5)
    #expect(brain.asked[3].contains("NOT done") && brain.asked[3].contains("hidden ending") && brain.asked[3].contains(#""budget""#))
}

@Test func aVisibleEndingIsTypedIntoARename() async throws {
    let pc = RenamePC(shown: "budget.txt"), brain = Script([selectFile, pressF2, typeWithEnding, renameDone])
    let end = try await Pilot(pc: pc, brain: brain, limits: renameLimits()).run("Rename budget.txt to notes.txt", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did.filter { $0 != "hover" } == ["click", "press f2", "type notes.txt", "press enter"])
    #expect(brain.asked.count == 4)
    #expect(!brain.asked.contains { $0.contains("NOT done") })
}

// MARK: A stopped task

/// Answers as told, and cancels its own task on the chosen question, like a stop pressed while the model thinks.
private final class StopBrain: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private let answers: [String]
    private let cancelOn: Int
    private var _calls = 0
    init(_ answers: [String], cancelOn: Int) { self.answers = answers; self.cancelOn = cancelOn }
    var calls: Int { lock.withLock { _calls } }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        let n = lock.withLock { () -> Int in _calls += 1; return _calls }
        if n == cancelOn { withUnsafeCurrentTask { $0?.cancel() } }
        let answer = lock.withLock { answers[min(n - 1, answers.count - 1)] }
        return Thought(text: answer, tokens: 1)
    }
}

@Test func aStoppedTaskDoesNotFinishAsDone() async throws {
    let brain = StopBrain([#"{"do":"done","say":"Ready"}"#], cancelOn: 1)
    var limits = Pilot.Limits(); limits.settle = 0.05; limits.steps = 8
    var stopped = false
    do {
        _ = try await Pilot(pc: PaperPC(), brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    } catch is CancellationError { stopped = true }
    #expect(stopped)
}

@Test func aStoppedTaskDoesNotGoOnThinking() async throws {
    let drag = #"{"do":"drag","x":100,"y":100,"to_x":100,"to_y":180}"#
    let done = #"{"do":"done","say":"The list is now in alphabetical order: Alpha, Bravo, Charlie."}"#
    let brain = StopBrain([drag, done, done], cancelOn: 2)
    var limits = Pilot.Limits(); limits.settle = 0.05; limits.steps = 10
    var stopped = false
    do {
        _ = try await Pilot(pc: PaperPC(), brain: brain, limits: limits).run("Put the names in alphabetical order", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    } catch is CancellationError { stopped = true }
    #expect(stopped && brain.calls == 2)
}
