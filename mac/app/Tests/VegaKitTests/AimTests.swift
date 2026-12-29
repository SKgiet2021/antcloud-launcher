import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let sight = Sight(jpeg: Data(), size: CGSize(width: 1280, height: 720), words: [
    Word(id: 1, text: "Night light", box: CGRect(x: 500, y: 217, width: 80, height: 20)),
    Word(id: 2, text: "HDR", box: CGRect(x: 500, y: 280, width: 40, height: 20)),
    Word(id: 3, text: "Delete", box: CGRect(x: 940, y: 400, width: 60, height: 20)),
], thumb: [])

private func picture() -> CGImage {
    let context = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
    return context.makeImage()!
}

/// Says the same thing every time and remembers what it was asked.
private actor Same: Brain {
    let answer: String, delay: Double
    private(set) var asked: [String] = []
    init(_ answer: String, delay: Double = 0) { self.answer = answer; self.delay = delay }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) async throws -> Thought {
        asked.append(text)
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        return Thought(text: answer, tokens: 7)
    }
}

private func close(_ a: CGPoint?, _ x: Double, _ y: Double) -> Bool { a.map { abs($0.x - x) < 0.0001 && abs($0.y - y) < 0.0001 } ?? false }

@Test func enlargedPartStaysOnTheScreen() {
    #expect(Aim.frame(around: CGPoint(x: 0.5, y: 0.5)) == CGRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25))
    #expect(Aim.frame(around: CGPoint(x: 0, y: 0.99)) == CGRect(x: 0, y: 0.75, width: 0.25, height: 0.25))
    #expect(Aim.frame(around: CGPoint(x: 1, y: 0)) == CGRect(x: 0.75, y: 0, width: 0.25, height: 0.25))
}

@Test func placeInThePartBecomesAPlaceOnTheScreen() {
    let frame = CGRect(x: 0.5, y: 0.75, width: 0.25, height: 0.25)
    #expect(close(Aim.read(#"{"x": 500, "y": 200}"#, in: frame), 0.625, 0.8))
    for bad in [#"{"missing": true}"#, #"{"x": 500}"#, #"{"x": 1000, "y": 3}"#, #"{"x": -1, "y": 3}"#, "there", ""] { #expect(Aim.read(bad, in: frame) == nil) }
}

@Test func rowNameIsGivenOnlyWhenItIsCutOff() throws {
    let guess = CGPoint(x: 959.0 / 1280, y: 288.0 / 720), frame = Aim.frame(around: guess)
    let row = try #require(Aim.row("the switch at the right of HDR", near: guess, on: sight, in: frame))
    #expect(row.0 == "HDR" && (485...520).contains(row.1))
    #expect(Aim.row("the switch at the right of Night light", near: guess, on: sight, in: frame) == nil)
    #expect(Aim.row("the speaker icon", near: guess, on: sight, in: frame) == nil)
    let beside = CGPoint(x: 0.45, y: 0.4)
    #expect(Aim.row("the switch at the right of HDR", near: beside, on: sight, in: Aim.frame(around: beside)) == nil)
}

@Test func columnHeadingIsGivenOnlyWhenItIsCutOff() async throws {
    let table = Sight(jpeg: Data(), size: CGSize(width: 1280, height: 720), words: [
        Word(id: 1, text: "Week 36", box: CGRect(x: 795, y: 185, width: 60, height: 20)),
        Word(id: 2, text: "Nina", box: CGRect(x: 260, y: 420, width: 40, height: 20)),
        Word(id: 3, text: "Week 37", box: CGRect(x: 885, y: 185, width: 60, height: 20)),
    ], thumb: [])
    let guess = CGPoint(x: 825.0 / 1280, y: 432.0 / 720), frame = Aim.frame(around: guess)
    let column = try #require(Aim.column("the box of Nina for week 36", near: guess, on: table, in: frame))
    #expect(column.name == "Week 36" && column.above)
    #expect(column.x == 500)
    #expect(Aim.column("the box of Nina", near: guess, on: table, in: frame) == nil)
    let inside = CGPoint(x: 0.644, y: 0.28)
    #expect(Aim.column("Week 36", near: inside, on: table, in: Aim.frame(around: inside)) == nil)
    let brain = Same(#"{"x": 500, "y": 500}"#)
    _ = await Aim(brain: brain).find("the box of Nina for week 36", near: guess, on: table, in: picture())
    let asked = await brain.asked
    #expect(asked.first?.contains("The heading \"Week 36\"") == true)
    #expect(asked.first?.contains("at x 500") == true)
}

@Test func onlyPlacesByXAndYAreGuesses() throws {
    #expect(try Step.read(#"{"do":"click","x":959,"y":290,"target":"the HDR switch","say":"Turn on HDR"}"#, sight: sight).target == "the HDR switch")
    #expect(try Step.read(#"{"do":"click","x":959,"y":290,"say":"Turn on HDR"}"#, sight: sight).target == "Turn on HDR")
    #expect(try Step.read(#"{"do":"click","text":2,"target":"HDR","say":"Turn on HDR"}"#, sight: sight).target == nil)
    #expect(try Step.read(#"{"do":"long_press","x":959,"y":290,"target":"the HDR switch","say":"Hold it"}"#, sight: sight).target == "the HDR switch")
    #expect(try Step.read(#"{"do":"hover","x":959,"y":290,"say":"Look"}"#, sight: sight).target == "Look")
    #expect(try Step.read(#"{"do":"middle_click","x":959,"y":290,"say":"Open"}"#, sight: sight).target == "Open")
    #expect(try Step.read(#"{"do":"middle_click","text":2,"target":"HDR","say":"Open"}"#, sight: sight).target == nil)
}

@Test func lateOrUselessAnswerLeavesTheGuess() async {
    let guess = CGPoint(x: 0.5, y: 0.5)
    var slow = Aim(brain: Same(#"{"x":1,"y":1}"#, delay: 5)); slow.patience = 0.05
    #expect(await slow.find("a switch", near: guess, on: sight, in: picture()).point == nil)
    let none = await Aim(brain: Same(#"{"missing":true}"#)).find("a switch", near: guess, on: sight, in: picture())
    #expect(none.point == nil && none.tokens == 7)
}

/// The rules look at the spot that is really clicked, not at the first guess.
@Test func rulesCountForTheExactSpot() throws {
    let step = try Step.read(#"{"do":"click","x":959,"y":290,"say":"Go on"}"#, sight: sight)
    let scene = Guard.Scene(words: sight.words, size: sight.size)
    #expect(Guard.check(step, on: scene) == .go)
    let aimed = step.aimed(at: CGPoint(x: 970.0 / 1280, y: 410.0 / 720), on: sight)
    guard case .click(_, .left, 1, "Delete") = aimed.move else { Issue.record("\(aimed.move)"); return }
    guard case .ask = Guard.check(aimed, on: scene) else { Issue.record("not asked"); return }
}

@Test func aimedKeepsLongPressAndHover() throws {
    let spot = CGPoint(x: 970.0 / 1280, y: 410.0 / 720)
    let long = try Step.read(#"{"do":"long_press","x":959,"y":290,"seconds":2,"say":"Hold"}"#, sight: sight).aimed(at: spot, on: sight)
    guard case .longPress(_, let seconds, "Delete") = long.move else { Issue.record("\(long.move)"); return }
    #expect(seconds == 2)
    let hover = try Step.read(#"{"do":"hover","x":959,"y":290,"say":"Look"}"#, sight: sight).aimed(at: spot, on: sight)
    guard case .hover(_, "Delete") = hover.move else { Issue.record("\(hover.move)"); return }
}

private actor Desk: PC {
    private(set) var clicks: [CGPoint] = []
    private(set) var buttons: [MouseButton] = []
    private(set) var holds: [Double] = []
    private(set) var hovers: [CGPoint] = []
    private(set) var keys: [String] = []
    private(set) var held: [String] = []
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
    func look() -> CGImage { image }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) {
        clicks.append(point); buttons.append(button); holds.append(hold)
    }
    func hover(_ point: CGPoint) { hovers.append(point) }
    func drag(from: CGPoint, to: CGPoint, hold: Double) {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) {}
    func type(_ text: String) {}
    func press(_ keys: KeyPress) { self.keys.append(keys.text) }
    func hold(_ keys: KeyPress, seconds: Double) { held.append(keys.text) }
}

/// First the step, then the answer for the enlarged part.
private actor Two: Brain {
    private var answers: [String]
    init(_ answers: [String]) { self.answers = answers }
    func think(system: String, text: String, jpeg: Data?, careful: Bool) -> Thought { Thought(text: answers.isEmpty ? #"{"do":"done","say":"ok"}"# : answers.removeFirst(), tokens: 1) }
}

@Test func clickGoesToTheExactSpot() async throws {
    var limits = Pilot.Limits(); limits.steps = 1; limits.settle = 0
    let desk = Desk(picture())
    _ = try await Pilot(pc: desk, brain: Two([#"{"do":"click","x":640,"y":360,"target":"the gear","say":"Open it"}"#, #"{"x":750,"y":500}"#]), limits: limits)
        .run("open it", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    let clicks = await desk.clicks
    #expect(clicks.count == 1 && close(clicks.first, 0.5625, 0.5))
}

@Test func longPressHoverAndMiddleClickGoToTheExactSpot() async throws {
    var limits = Pilot.Limits(); limits.steps = 1; limits.settle = 0
    func run(_ step: String) async throws -> Desk {
        let desk = Desk(picture())
        _ = try await Pilot(pc: desk, brain: Two([step, #"{"x":750,"y":500}"#]), limits: limits)
            .run("do it", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
        return desk
    }
    let long = try await run(#"{"do":"long_press","x":640,"y":360,"seconds":2,"target":"the gear","say":"Hold it"}"#)
    let clicks = await long.clicks, holds = await long.holds
    #expect(clicks.count == 1 && close(clicks.first, 0.5625, 0.5) && holds.first == 2)
    let hover = try await run(#"{"do":"hover","x":640,"y":360,"target":"the gear","say":"Point"}"#)
    let hovers = await hover.hovers
    #expect(close(hovers.first, 0.5625, 0.5))
    let middle = try await run(#"{"do":"middle_click","x":640,"y":360,"target":"the gear","say":"Open"}"#)
    let buttons = await middle.buttons, middleClicks = await middle.clicks
    #expect(buttons.first == .middle && middleClicks.count == 1 && close(middleClicks.first, 0.5625, 0.5))
}

/// A click on a slider's knob shows nothing, and the arrow keys planned after it still have to come.
@Test func arrowKeysFollowAClickThatShowsNothing() async throws {
    var limits = Pilot.Limits(); limits.steps = 3; limits.settle = 0
    let desk = Desk(picture())
    _ = try await Pilot(pc: desk, brain: Two([#"{"do":"click","x":640,"y":360,"target":"the knob","say":"Knob","then":[{"do":"press","keys":"left"},{"do":"press","keys":"left"}]}"#, #"{"x":500,"y":500}"#]), limits: limits)
        .run("a bit lower", on: { _ in }, approve: { _, _ in true }, answer: { _ in nil })
    #expect(await desk.keys.first == "left")
}

/// A dark screen with a switch at 640, 360, on or off, and the mouse pointer on it if wanted.
private func screen(on: Bool, pointer: Bool = false) -> CGImage {
    let context = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let pill = CGPath(roundedRect: CGRect(x: 927, y: 525, width: 66, height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil)
    context.addPath(pill)
    if on { context.setFillColor(gray: 0.6, alpha: 1); context.fillPath() } else { context.setStrokeColor(gray: 1, alpha: 1); context.setLineWidth(3); context.strokePath() }
    if pointer { context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 960, y: 520, width: 11, height: 19)) }
    return context.makeImage()!
}

@Test func aSwitchedSwitchIsSeen() {
    let spot = CGPoint(x: 0.5, y: 0.5)
    #expect(Eyes.change(Eyes.thumb(screen(on: false)), Eyes.thumb(screen(on: true))) < 0.002)
    #expect(Eyes.changed(screen(on: false), screen(on: true, pointer: true), at: spot))
    #expect(!Eyes.changed(screen(on: false), screen(on: false, pointer: true), at: spot))
    #expect(!Eyes.changed(screen(on: true), screen(on: true), at: spot))
    #expect(!Eyes.changed(screen(on: false), screen(on: true), at: CGPoint(x: 0.999, y: 0.001)))
}

@Test func theModelHearsWhatChangedBesideTheSwitch() {
    func words(_ state: String) -> [Word] { [Word(id: 1, text: state, box: CGRect(x: 670, y: 350, width: 20, height: 20)), Word(id: 2, text: "Night light", box: CGRect(x: 620, y: 320, width: 80, height: 20))] }
    func sight(_ state: String) -> Sight { Sight(jpeg: Data(), size: CGSize(width: 1280, height: 720), words: words(state), thumb: []) }
    let spot = CGPoint(x: 0.5, y: 0.5)
    #expect(Pilot.news(at: spot, from: words("Off"), to: sight("On")) == " (at that spot it said \"Off\" before and says \"On\" now)")
    #expect(Pilot.news(at: spot, from: words("Off"), to: sight("Off")) == nil)
    #expect(Pilot.news(at: CGPoint(x: 0.1, y: 0.1), from: words("Off"), to: sight("On")) == nil)
}
