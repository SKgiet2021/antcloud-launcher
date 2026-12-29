import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let picture = CGSize(width: 1000, height: 500)
private func sight(_ words: [String] = []) -> Sight {
    Sight(jpeg: Data(), size: picture, words: words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 460, y: 180 + 30 * $0.offset, width: 80, height: 20))
    }, thumb: [])
}
private func read(_ json: String) throws -> Step { try Step.read(json, sight: sight(["Play"])) }
private let play = CGPoint(x: 0.5, y: 0.38)
private let first = CGPoint(x: 0.005, y: 0.01), second = CGPoint(x: 0.5, y: 0.5)

// MARK: Reading the model's new actions

@Test func readsNewClicks() throws {
    #expect(try read(#"{"do":"triple_click","x":500,"y":250}"#).move == .click(second, .left, count: 3, on: ""))
    #expect(try read(#"{"do":"back_click","x":500,"y":250}"#).move == .click(second, .back, count: 1, on: ""))
    #expect(try read(#"{"do":"forward_click","x":500,"y":250}"#).move == .click(second, .forward, count: 1, on: ""))
    #expect(try read(#"{"do":"back_click","x":500,"y":250}"#).act == "back_click on a spot without text")
    #expect(try read(#"{"do":"forward_click","x":500,"y":250}"#).act == "forward_click on a spot without text")
    #expect(try read(#"{"do":"triple_click","x":500,"y":250}"#).act == "triple_click on a spot without text")
    #expect(try read(#"{"do":"triple_click","text":1}"#).move == .click(play, .left, count: 3, on: "Play"))
    #expect(try read(#"{"do":"back_click","text":1,"with":"ctrl"}"#).held == ["ctrl"])
}

@Test func readsLongPressButtons() throws {
    #expect(try read(#"{"do":"long_press","text":1}"#).move == .longPress(play, seconds: 1, on: "Play"))
    #expect(try read(#"{"do":"long_press","text":1,"button":"left"}"#).move == .longPress(play, seconds: 1, on: "Play"))
    #expect(try read(#"{"do":"long_press","text":1,"button":"right"}"#).move == .longPressButton(play, button: .right, seconds: 1, on: "Play"))
    #expect(try read(#"{"do":"long_press","text":1,"button":"middle","seconds":2.5}"#).move == .longPressButton(play, button: .middle, seconds: 2.5, on: "Play"))
    #expect(try read(#"{"do":"long_press","x":500,"y":250,"button":"right","seconds":0.01}"#).move == .longPressButton(second, button: .right, seconds: 0.3, on: ""))
}

@Test func readsDragWithButtonKeysOrPath() throws {
    let plain = try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250}"#)
    #expect(plain.move == .drag(first, second, hold: 0) && plain.held.isEmpty)
    let explicitLeft = try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"button":"left"}"#)
    #expect(explicitLeft.move == .drag(first, second, hold: 0))
    let middle = try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"button":"middle","hold":1.5}"#)
    #expect(middle.move == .sweep(Sweep(points: [first, second], button: .middle, hold: 1.5)) && middle.held.isEmpty)
    let right = try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"button":"right"}"#)
    #expect(right.move == .sweep(Sweep(points: [first, second], button: .right, hold: 0)))
    let shifted = try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"with":"ctrl+shift"}"#)
    #expect(shifted.move == .sweep(Sweep(points: [first, second], button: .left, hold: 0)))
    #expect(shifted.held == ["ctrl", "shift"])
    #expect(shifted.act == "ctrl+shift+drag through 2 points")
    let path = try read(#"{"do":"drag","path":[[100,100],[300,100],[300,300]],"button":"right","with":"alt","hold":0.5}"#)
    #expect(path.move == .sweep(Sweep(points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.3, y: 0.6)], button: .right, hold: 0.5)))
    #expect(path.held == ["alt"])
    let leftPath = try read(#"{"do":"drag","path":[[100,100],[300,300]]}"#)
    #expect(leftPath.move == .sweep(Sweep(points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.3, y: 0.6)], button: .left, hold: 0)))
}

@Test(arguments: [
    #"{"do":"drag","path":[[100,100]]}"#,
    #"{"do":"drag","path":"across"}"#,
    #"{"do":"drag","path":[[100,100],[1000,100]]}"#,
    #"{"do":"drag","path":[[100,100],[100,-1]]}"#,
    #"{"do":"drag","path":[[100,100],[100]]}"#,
    #"{"do":"drag","path":[[100,100],["a",100]]}"#,
    #"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"button":"back"}"#,
    #"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"button":3}"#,
    #"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"with":"win"}"#,
    #"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250,"with":"ctrl+meta"}"#,
])
func refusesBadDrags(_ json: String) { #expect(throws: PilotError.self) { try read(json) } }

@Test func aDragPathOf201PointsIsRefused() throws {
    let points = (0..<201).map { "[\(10 + $0 * 2),100]" }.joined(separator: ",")
    #expect(throws: PilotError.self) { try read("{\"do\":\"drag\",\"path\":[\(points)]}") }
    let ok = (0..<200).map { "[\(10 + $0 * 2),100]" }.joined(separator: ",")
    #expect(throws: Never.self) { try read("{\"do\":\"drag\",\"path\":[\(ok)]}") }
}

@Test func readsScrollDirectionsAndKeys() throws {
    let middle = CGPoint(x: 0.5, y: 0.5)
    #expect(try read(#"{"do":"scroll","x":500,"y":250,"direction":"down","amount":5}"#).move == .scroll(middle, down: true, notches: 5))
    #expect(try read(#"{"do":"scroll","x":500,"y":250,"direction":"up","amount":3}"#).move == .scroll(middle, down: false, notches: 3))
    #expect(try read(#"{"do":"scroll","x":500,"y":250,"direction":"left","amount":3}"#).move == .scrollWays(middle, direction: .left, notches: 3))
    let right = try read(#"{"do":"scroll","x":500,"y":250,"direction":"right","amount":2}"#)
    #expect(right.move == .scrollWays(middle, direction: .right, notches: 2) && right.held.isEmpty)
    let zoom = try read(#"{"do":"scroll","x":500,"y":250,"direction":"up","with":"ctrl","amount":4}"#)
    #expect(zoom.move == .scrollWays(middle, direction: .up, notches: 4) && zoom.held == ["ctrl"])
    #expect(zoom.act == "ctrl+scroll up 4")
    let shifted = try read(#"{"do":"scroll","direction":"down","with":"shift"}"#)
    #expect(shifted.move == .scrollWays(middle, direction: .down, notches: 5) && shifted.held == ["shift"])
    #expect(try read(#"{"do":"scroll","direction":"down","with":"control"}"#).held == ["ctrl"])
}

@Test(arguments: [
    #"{"do":"scroll","direction":"sideways"}"#,
    #"{"do":"scroll","direction":"left","with":"win"}"#,
    #"{"do":"scroll","direction":"right","with":"cmd"}"#,
])
func refusesBadScrolls(_ json: String) { #expect(throws: PilotError.self) { try read(json) } }

@Test func readsTurn() throws {
    #expect(try read(#"{"do":"turn","dx":120,"dy":-60}"#).move == .turn(MouseTurn(dx: 120, dy: -60, seconds: 0.4, button: nil)))
    let fast = try read(#"{"do":"turn","dx":120,"dy":0,"seconds":0.01,"button":"right","with":"ctrl"}"#)
    #expect(fast.move == .turn(MouseTurn(dx: 120, dy: 0, seconds: 0.1, button: .right)))
    #expect(fast.held == ["ctrl"])
    #expect(fast.act == "ctrl+turn 120,0 over 0.1s with right button")
    #expect(try read(#"{"do":"turn","dx":-5,"dy":5,"seconds":99}"#).move == .turn(MouseTurn(dx: -5, dy: 5, seconds: 3, button: nil)))
    #expect(try read(#"{"do":"turn","dx":10,"dy":10,"seconds":"soon"}"#).move == .turn(MouseTurn(dx: 10, dy: 10, seconds: 0.4, button: nil)))
    #expect(try read(#"{"do":"turn","dx":12.6,"dy":-0.4,"button":"middle"}"#).move == .turn(MouseTurn(dx: 13, dy: 0, seconds: 0.4, button: .middle)))
    #expect(try read(#"{"do":"turn","dx":4000,"dy":-4000}"#).move == .turn(MouseTurn(dx: 4000, dy: -4000, seconds: 0.4, button: nil)))
}

@Test(arguments: [
    #"{"do":"turn"}"#,
    #"{"do":"turn","dx":10}"#,
    #"{"do":"turn","dx":"fast","dy":10}"#,
    #"{"do":"turn","dx":4001,"dy":0}"#,
    #"{"do":"turn","dx":0,"dy":-4001}"#,
    #"{"do":"turn","dx":0,"dy":0}"#,
    #"{"do":"turn","dx":0.4,"dy":0.2}"#,
    #"{"do":"turn","dx":10,"dy":0,"button":"back"}"#,
    #"{"do":"turn","dx":10,"dy":0,"with":"win"}"#,
])
func refusesBadTurns(_ json: String) { #expect(throws: PilotError.self) { try read(json) } }

@Test func onlyTripleClickIsAllowedInThenLists() throws {
    let triple = try Plan.read(#"{"do":"press","keys":"enter","then":[{"do":"triple_click","on":"Play"}]}"#, sight: sight(["Play"]))
    #expect(triple.later.count == 1)
    #expect(triple.later[0].step(on: sight(["Play"]))?.move == .click(play, .left, count: 3, on: "Play"))
    for entry in [
        #"{"do":"back_click","on":"Play"}"#,
        #"{"do":"forward_click","on":"Play"}"#,
        #"{"do":"turn","dx":10,"dy":0}"#,
        #"{"do":"scroll","direction":"left"}"#,
        #"{"do":"drag","path":[[10,10],[20,20]]}"#,
        #"{"do":"drag","x":10,"y":10,"to_x":20,"to_y":20,"button":"middle"}"#,
    ] {
        let plan = try Plan.read("{\"do\":\"press\",\"keys\":\"enter\",\"then\":[\(entry)]}", sight: sight(["Play"]))
        #expect(plan.later.isEmpty, "\(entry)")
    }
}

// MARK: Guard

private func scene(_ texts: [String], typed: String = "", pointer: CGPoint? = nil) -> Guard.Scene {
    Guard.Scene(words: texts.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 460, y: 180 + 30 * $0.offset, width: 80, height: 20))
    }, size: picture, typed: typed, pointer: pointer)
}
private func verdict(_ json: String, _ scene: Guard.Scene, every: Bool = false) throws -> Guard.Verdict {
    Guard.check(try Step.read(json, sight: Sight(jpeg: Data(), size: scene.size, words: scene.words, thumb: [])), on: scene, everyStep: every)
}

@Test func newClicksAskLikeClicks() throws {
    let risky = scene(["Delete"])
    for act in ["click", "double_click", "triple_click", "back_click", "forward_click"] {
        let json = "{\"do\":\"\(act)\",\"x\":500,\"y\":190}"
        guard case .ask(let why) = try verdict(json, risky) else { Issue.record("\(act) went ahead"); continue }
        #expect(why == "This can delete something.")
        guard case .ask = try verdict(json, scene(["Buy now"])) else { Issue.record("\(act) bought"); continue }
        guard case .ask(let why) = try verdict(json, scene(["Play"]), every: true) else { Issue.record("\(act) skipped every step"); continue }
        #expect(why == "You asked me to check every step.")
    }
    guard case .never = try verdict(#"{"say":"Stop Sunshine","do":"back_click","x":500,"y":190}"#, scene(["Stop"])) else {
        Issue.record("back click on a vendor program was allowed"); return
    }
    // Back goes through the same rules as Alt+Left, which today asks nothing extra.
    #expect(try verdict(#"{"do":"back_click","x":500,"y":190}"#, scene(["Play"])) == verdict(#"{"do":"press","keys":"alt+left"}"#, scene(["Play"])))
    #expect(try verdict(#"{"do":"forward_click","x":500,"y":190}"#, scene(["Play"])) == .go)
}

@Test func longPressButtonsFollowClickRules() throws {
    guard case .ask(let why) = try verdict(#"{"do":"long_press","x":500,"y":190,"button":"right"}"#, scene(["Buy now"])) else {
        Issue.record("right long press did not ask"); return
    }
    #expect(why == "This can cost money.")
    guard case .ask = try verdict(#"{"do":"long_press","x":500,"y":190,"button":"middle"}"#, scene(["Buy now"])) else {
        Issue.record("middle long press did not ask"); return
    }
    guard case .never = try verdict(#"{"say":"Stop Sunshine","do":"long_press","x":500,"y":190,"button":"right"}"#, scene(["Stop"])) else {
        Issue.record("right long press on a vendor program was allowed"); return
    }
    #expect(try verdict(#"{"do":"long_press","x":500,"y":190,"button":"right"}"#, scene(["Play"])) == .go)
}

private func cornerScene(_ texts: [Word], pointer: CGPoint? = nil) -> Guard.Scene {
    Guard.Scene(words: texts, size: picture, pointer: pointer)
}

@Test func sweepIsJudgedLikeADragAtEveryTurn() throws {
    // Start on a risky word.
    guard case .ask(let start) = try verdict(#"{"do":"drag","path":[[500,190],[800,400]]}"#, scene(["Delete"])) else {
        Issue.record("sweep from Delete did not ask"); return
    }
    #expect(start == "This can delete something.")
    // A square turn onto a risky word.
    let corner = cornerScene([Word(id: 1, text: "Buy now", box: CGRect(x: 450, y: 240, width: 100, height: 20))])
    guard case .ask(let turn) = try verdict(#"{"do":"drag","path":[[100,100],[500,250],[900,250]]}"#, corner) else {
        Issue.record("sweep through Buy now did not ask"); return
    }
    #expect(turn == "This can cost money.")
    // End on the Recycle Bin.
    guard case .ask(let bin) = try verdict(#"{"do":"drag","path":[[100,100],[500,190]]}"#, scene(["Recycle Bin"])) else {
        Issue.record("sweep to the Recycle Bin did not ask"); return
    }
    #expect(bin == "This can delete something.")
    // Apollo into the Recycle Bin is never allowed.
    guard case .never = try verdict(#"{"do":"drag","path":[[500,190],[500,220]]}"#, scene(["Apollo", "Recycle Bin"])) else {
        Issue.record("sweep of Apollo to the Recycle Bin was allowed"); return
    }
    // A harmless sweep goes on.
    #expect(try verdict(#"{"do":"drag","path":[[100,100],[500,400]]}"#, scene(["Play"])) == .go)
}

@Test func keysOnADragNeverGetAroundAClickRule() throws {
    for keys in ["alt", "ctrl", "shift", "ctrl+shift"] {
        guard case .ask(let why) = try verdict("{\"do\":\"drag\",\"x\":500,\"y\":190,\"to_x\":800,\"to_y\":400,\"with\":\"\(keys)\"}", scene(["Delete"])) else {
            Issue.record("\(keys) drag from Delete did not ask"); return
        }
        #expect(why == "This can delete something.")
        guard case .ask = try verdict("{\"do\":\"drag\",\"x\":100,\"y\":100,\"path\":[[100,100],[500,190]],\"with\":\"\(keys)\"}", scene(["Buy now"])) else {
            Issue.record("\(keys) sweep to Buy now did not ask"); return
        }
    }
    guard case .never = try verdict(#"{"do":"drag","x":500,"y":190,"to_x":800,"to_y":400,"with":"ctrl+alt"}"#, scene(["Play"])) else {
        Issue.record("ctrl+alt drag was allowed"); return
    }
    guard case .never = try verdict(#"{"do":"drag","path":[[500,190],[800,400]],"with":"ctrl+alt"}"#, scene(["Play"])) else {
        Issue.record("ctrl+alt sweep was allowed"); return
    }
    #expect(try verdict(#"{"do":"drag","x":100,"y":100,"to_x":800,"to_y":400,"with":"ctrl"}"#, scene(["Play"])) == .go)
}

@Test func scrollWaysIsJudgedLikeScroll() throws {
    for json in [
        #"{"do":"scroll","x":500,"y":190,"direction":"left"}"#,
        #"{"do":"scroll","x":500,"y":190,"direction":"right"}"#,
        #"{"do":"scroll","x":500,"y":190,"direction":"down","with":"ctrl"}"#,
        #"{"do":"scroll","x":500,"y":190,"direction":"up","with":"shift"}"#,
    ] {
        #expect(try verdict(json, scene(["Delete"])) == .go, "\(json)")
        #expect(try verdict(json, scene(["Delete"]), every: true) == .go, "\(json)")
    }
}

@Test func turnIsJudgedLikeHoldingAKey() throws {
    guard case .never(let why) = try verdict(#"{"do":"turn","dx":10,"dy":0,"with":"ctrl+alt"}"#, scene(["Play"])) else {
        Issue.record("ctrl+alt turn was allowed"); return
    }
    #expect(why.contains("stream"))
    guard case .ask(let always) = try verdict(#"{"do":"turn","dx":10,"dy":0}"#, scene(["Play"]), every: true) else {
        Issue.record("turn skipped every step"); return
    }
    #expect(always == "You asked me to check every step.")
    guard case .ask = try verdict(#"{"do":"turn","dx":10,"dy":0,"risk":"Costs money"}"#, scene(["Play"])) else {
        Issue.record("turn with risk did not ask"); return
    }
    // A held button is judged by the words under the pointer's present place.
    let over = scene(["Buy now"], pointer: play)
    guard case .ask(let price) = try verdict(#"{"do":"turn","dx":10,"dy":0,"button":"left"}"#, over) else {
        Issue.record("turn with button over Buy now did not ask"); return
    }
    #expect(price == "This can cost money.")
    #expect(try verdict(#"{"do":"turn","dx":10,"dy":0}"#, over) == .go)
    // Without a known place nobody can tell what the button would press.
    guard case .ask = try verdict(#"{"do":"turn","dx":10,"dy":0,"button":"left"}"#, scene(["Play"])) else {
        Issue.record("a button at an unknown place did not ask"); return
    }
    #expect(try verdict(#"{"do":"turn","dx":10,"dy":0,"button":"right"}"#, scene(["Play"], pointer: play)) == .go)
}

// MARK: Paths, turns and her hands

@Test func sweepSpotsKeepStartTurnsAndEnd() {
    let a = CGPoint(x: 0.1, y: 0.1), b = CGPoint(x: 0.5, y: 0.1), c = CGPoint(x: 0.5, y: 0.5)
    let straight = Sweep(points: [a, b, CGPoint(x: 0.9, y: 0.1)])
    #expect(straight.spots == [a, CGPoint(x: 0.9, y: 0.1)])
    #expect(Sweep(points: [a, b, c]).spots == [a, b, c])
    let back = Sweep(points: [a, b, a])
    #expect(back.spots == [a, b, a])
    #expect(Sweep(points: [a]).spots == [a])
    #expect(Sweep(points: []).spots.isEmpty)
}

@Test func dragPathAlongKeepsEveryGivenPointAndSmallMoves() {
    let points = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.5)]
    let steps = DragPath.along(points)
    #expect(steps.last?.point == points[2])
    #expect(steps.filter(\.corner).map(\.point) == Array(points.dropFirst()))
    #expect(steps.count > 10)
    var previous = points[0]
    for step in steps {
        let dx = (step.point.x - previous.x) * 1920, dy = (step.point.y - previous.y) * 1080
        #expect(hypot(dx, dy) <= 10.5)
        previous = step.point
    }
    // A very long path still takes a bounded number of moves and keeps its end.
    var zigzag: [CGPoint] = []
    for i in 0..<200 { zigzag.append(CGPoint(x: i % 2 == 0 ? 0.01 : 0.99, y: Double(i) / 200)) }
    let many = DragPath.along(zigzag)
    #expect(many.count <= 610 && many.last?.point == zigzag[199])
    #expect(DragPath.along([CGPoint(x: 0.2, y: 0.2)]).isEmpty)
    #expect(DragPath.along([CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.2, y: 0.2)]).isEmpty)
}

@Test func turnStepsSumExactly() {
    for (dx, dy) in [(4000, 0), (0, -4000), (1, 1), (3, 4), (-123, 456), (1000, -1000), (200, -100), (17, 0), (-1, -1), (4000, 3999)] {
        let steps = MouseTurn(dx: dx, dy: dy).steps
        #expect(!steps.isEmpty)
        #expect(steps.count <= 100)
        #expect(steps.map(\.dx).reduce(0, +) == dx && steps.map(\.dy).reduce(0, +) == dy, "\(dx),\(dy)")
        #expect(steps.allSatisfy { $0.dx != 0 || $0.dy != 0 }, "\(dx),\(dy)")
        #expect(steps.allSatisfy { abs($0.dx) <= 41 && abs($0.dy) <= 41 }, "\(dx),\(dy)")
    }
    #expect(MouseTurn(dx: 4000, dy: 0).steps.count > 1)
    #expect(MouseTurn(dx: 1, dy: 0).steps.count == 1)
    #expect(MouseTurn(dx: 0, dy: 0).steps.isEmpty)
}

@Test func herHandSweepsAndNudges() {
    let a = CGPoint(x: 0.1, y: 0.2), b = CGPoint(x: 0.5, y: 0.2), c = CGPoint(x: 0.5, y: 0.6)
    #expect(HandMotion.sweepSigns([a, b, c]) == [.press(at: a), .move(to: b), .move(to: c), .release(at: c)])
    #expect(HandMotion.sweepSigns([]).isEmpty)
    let nudged = HandMotion.nudge(from: CGPoint(x: 0.5, y: 0.5), dx: 96, dy: 54)
    #expect(abs(nudged.x - 0.55) < 1e-9 && abs(nudged.y - 0.55) < 1e-9)
    let inside = HandMotion.nudge(from: CGPoint(x: 0.9, y: 0.1), dx: 4000, dy: -4000)
    #expect(inside.x <= 1 && inside.y >= 0 && inside.x > 0.9 && inside.y < 0.1)
    #expect(HandMotion.nudge(from: CGPoint(x: 0.5, y: 0.5), dx: 0, dy: 0) == CGPoint(x: 0.5, y: 0.5))
}

// MARK: The loop checks every spot of a sweep and the new clicks

@Test func targetsCoverSweepsAndNewClicks() throws {
    let sweep = try read(#"{"do":"drag","path":[[100,100],[300,100],[300,300],[500,300]]}"#)
    #expect(Pilot.targets(sweep.move) == [
        CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.3, y: 0.6), CGPoint(x: 0.5, y: 0.6),
    ])
    let straight = try read(#"{"do":"drag","path":[[100,100],[200,100],[300,100]]}"#)
    #expect(Pilot.targets(straight.move) == [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.3, y: 0.2)])
    for json in [
        #"{"do":"triple_click","x":500,"y":250}"#,
        #"{"do":"back_click","x":500,"y":250}"#,
        #"{"do":"forward_click","x":500,"y":250}"#,
        #"{"do":"long_press","x":500,"y":250,"button":"right"}"#,
    ] {
        #expect(Pilot.targets(try read(json).move) == [second], "\(json)")
    }
    let plain = try read(#"{"do":"drag","x":5,"y":5,"to_x":500,"to_y":250}"#)
    #expect(Pilot.targets(plain.move) == [first, second])
}

@Test func notesNameTheNewActions() throws {
    #expect(Notes.line(for: try read(#"{"say":"Back","do":"back_click","text":1}"#)) == "back_click \"Play\"")
    #expect(Notes.line(for: try read(#"{"say":"Forward","do":"forward_click","text":1}"#)) == "forward_click \"Play\"")
    #expect(Notes.line(for: try read(#"{"say":"Select","do":"triple_click","text":1}"#)) == "triple_click \"Play\"")
    #expect(Notes.line(for: try read(#"{"say":"Hold","do":"long_press","text":1,"button":"right"}"#)) == "long_press \"Play\"")
    #expect(Notes.line(for: try read(#"{"say":"Zoom","do":"scroll","direction":"down","with":"ctrl"}"#)) == "ctrl+scroll down 5")
    #expect(Notes.line(for: try read(#"{"say":"Look","do":"turn","dx":30,"dy":-20,"button":"right"}"#)) == "turn right 30,-20")
}

// MARK: The laptop does each new move

private final class MousePC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var acts: [String] = [], shade: CGFloat = 0
    var did: [String] { lock.withLock { acts } }
    private func act(_ text: String) { lock.withLock { acts.append(text); if !rests { shade = shade == 0 ? 1 : 0 } } }
    nonisolated(unsafe) var rests = false
    func look() async throws -> CGImage {
        let gray = lock.withLock { shade }
        let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: gray, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        return c.makeImage()!
    }
    func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        if button == .back { act("back_click") }
        else if button == .forward { act("forward_click") }
        else if count == 3 { act("triple_click") }
        else if hold > 0, button != .left { act("\(button.rawValue)_long_press \(hold)") }
        else { act(hold > 0 ? "long_press \(hold)" : button == .middle ? "middle" : "click") }
    }
    private var spot = PointerSpot(at: CGPoint(x: 0.5, y: 0.5), sure: false)
    func pointerSpot() async -> PointerSpot? { lock.withLock { spot } }
    func hover(_ p: CGPoint) async throws { lock.withLock { spot = PointerSpot(at: p, sure: true) }; act("hover") }
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws { act("drag") }
    func sweep(_ sweep: Sweep, with keys: [String]) async throws {
        act("sweep \(sweep.button.rawValue) \(sweep.points.count) \(keys.joined(separator: "+"))")
    }
    func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { act("scroll") }
    func scroll(at p: CGPoint, direction: ScrollDirection, notches: Int, with keys: [String]) async throws {
        act("scroll \(direction.rawValue) \(keys.joined(separator: "+"))")
    }
    func turn(_ turn: MouseTurn, with keys: [String]) async throws {
        lock.withLock { spot = PointerSpot(at: spot.at, sure: false) }
        act("turn \(turn.dx),\(turn.dy) \(turn.button?.rawValue ?? "none") \(keys.joined(separator: "+"))")
    }
    func type(_ text: String) async throws { act("type " + text) }
    func press(_ keys: KeyPress) async throws { act("press " + keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) async throws { act("hold " + keys.text) }
}

private final class MouseBrain: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]
    init(_ lines: [String]) { self.lines = lines }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        lock.withLock { Thought(text: lines.count > 1 ? lines.removeFirst() : lines[0], tokens: 1) }
    }
}

@Test func theLoopPerformsEachNewMove() async throws {
    let pc = MousePC()
    let brain = MouseBrain([
        #"{"do":"triple_click","x":50,"y":60}"#,
        #"{"do":"back_click","x":50,"y":60}"#,
        #"{"do":"forward_click","x":50,"y":60}"#,
        #"{"do":"long_press","x":50,"y":60,"button":"right","seconds":2}"#,
        #"{"do":"drag","x":10,"y":10,"to_x":100,"to_y":100,"button":"middle","with":"shift"}"#,
        #"{"do":"drag","path":[[10,10],[40,20],[80,60]],"with":"ctrl"}"#,
        #"{"do":"scroll","x":50,"y":60,"direction":"right","with":"ctrl","amount":2}"#,
        #"{"do":"turn","dx":60,"dy":-30,"seconds":0.1,"button":"right","with":"alt"}"#,
        #"{"do":"done","say":"Ready"}"#,
    ])
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = 12
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == [
        "triple_click", "back_click", "forward_click", "right_long_press 2.0",
        "sweep middle 2 shift", "sweep left 3 ctrl", "scroll right ctrl", "turn 60,-30 right alt",
    ])
}

@Test func aLeftTurnNeedsAKnownPlaceEachTime() async throws {
    let pc = MousePC(), left = #"{"do":"turn","dx":20,"dy":0,"seconds":0.1,"button":"left"}"#
    // The picture must rest, or the place under the pointer counts as moving.
    pc.rests = true
    let brain = MouseBrain([left, #"{"do":"hover","x":50,"y":60}"#, left, left, #"{"do":"done","say":"Ready"}"#])
    var limits = Pilot.Limits()
    limits.settle = 0
    limits.steps = 12
    let end = try await Pilot(pc: pc, brain: brain, limits: limits).run("test", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(end == .done("Ready"))
    #expect(pc.did == ["hover", "turn 20,0 left "])
}
