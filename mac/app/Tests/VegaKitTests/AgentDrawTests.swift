import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let drawScreen = CGSize(width: 1280, height: 720)

private func brainError(_ arguments: [String: String]) -> String {
    do {
        let call = try AgentDrawCall.read(arguments)
        Issue.record("accepted: \(call)")
        return ""
    } catch PilotError.brain(let why) {
        return why
    } catch {
        Issue.record("wrong error: \(error)")
        return ""
    }
}

private func drawJSON(_ arguments: [String: String]) throws -> (json: String, mark: Int?) {
    guard case .draw(let json, let mark) = try AgentDrawCall.read(arguments) else {
        Issue.record("not a draw")
        throw PilotError.brain("not a draw")
    }
    return (json, mark)
}

// MARK: - Reading

@Test func drawReadsPartsPullsInNearEdgesAndKeepsMark() throws {
    let parts = #"[{"line":[0,0,1000,1000]},{"ellipse":[500,500,100,100]},{"rect":[-20,10,520,520]}]"#
    let read = try drawJSON(["parts": parts, "mark": "12"])
    #expect(read.mark == 12)
    #expect(read.json == #"[{"line":[0,0,1000,1000]},{"ellipse":[500,500,100,100]},{"rect":[0,10,520,520]}]"#)
}

@Test func drawPullsInFivePercentAndRefusesMore() throws {
    let edge = try drawJSON(["parts": #"[{"line":[-50,0,1050,1000]}]"#])
    #expect(edge.json == #"[{"line":[0,0,1000,1000]}]"#)
    #expect(edge.mark == nil)

    let low = brainError(["parts": #"[{"line":[-51,0,500,500]}]"#])
    #expect(low.contains("Part 1 (line)"))
    #expect(low.contains("-51"))
    #expect(low.contains(#"{"line":[0,0,1000,1000]}"#))
    let high = brainError(["parts": #"[{"dots":[[100,1051]]}]"#])
    #expect(high.contains("Part 1 (dots)"))
    #expect(high.contains("1051"))
    #expect(high.contains(#"{"dots":"#))
}

@Test func drawReadsJSONInsideAStringAndInFences() throws {
    let inside = #""[{\"dots\":[[100,200]]}]""#
    let fromString = try drawJSON(["parts": inside])
    #expect(fromString.json == #"[{"dots":[[100,200]]}]"#)

    let fenced = "```json\n[{\"line\":[0,0,500,500]}]\n```"
    let fromFence = try drawJSON(["parts": fenced])
    #expect(fromFence.json == #"[{"line":[0,0,500,500]}]"#)

    let fencedString = #""```json\n[{\"rect\":[0,0,10,10]}]\n```""#
    let fromBoth = try drawJSON(["parts": fencedString])
    #expect(fromBoth.json == #"[{"rect":[0,0,10,10]}]"#)
}

@Test func drawReadsEveryShapeDrawingKnows() throws {
    let parts = #"""
    [{"line":[0,0,100,0]},
     {"path":[[0,0],[50,50],[100,0]],"smooth":true},
     {"rect":[10,10,50,50]},
     {"ellipse":[50,50,10,10]},
     {"grid":[0,0,100,100,2,3]},
     {"dots":[[10,10],[20,20]]},
     {"cells":[0,0,100,100,2,2],"which":"ODD"}]
    """#
    let read = try drawJSON(["parts": parts])
    let root = try #require(try JSONSerialization.jsonObject(with: Data(read.json.utf8)) as? [[String: Any]])
    #expect(root.count == 7)
    #expect(root[1]["smooth"] as? Bool == true)
    #expect(root[6]["which"] as? String == "odd")
}

@Test func drawRefusesBadPartsAndNamesThem() throws {
    #expect(brainError([:]).contains("draw needs parts"))
    #expect(brainError(["parts": "not json"]).contains("JSON"))
    #expect(brainError(["parts": "[]"]).contains("at least one"))
    #expect(brainError(["parts": "[5]"]).contains("Part 1"))

    let unknown = brainError(["parts": #"[{"star":[0,0]}]"#])
    #expect(unknown.contains("Part 1"))
    #expect(unknown.contains("known shape"))
    #expect(unknown.contains(#"{"line":[0,0,1000,1000]}"#))

    let two = brainError(["parts": #"[{"line":[0,0,10,10],"rect":[0,0,5,5]}]"#])
    #expect(two.contains("Part 1"))
    #expect(two.contains("more than one"))

    let shortLine = brainError(["parts": #"[{"line":[0,0,10]}]"#])
    #expect(shortLine.contains("Part 1 (line)"))
    #expect(shortLine.contains(#"{"line":[0,0,1000,1000]}"#))

    let words = brainError(["parts": #"[{"ellipse":[500,"wide",100,100]}]"#])
    #expect(words.contains("Part 1 (ellipse)"))
    #expect(words.contains(#"{"ellipse":[500,500,200,200]}"#))

    let flatRect = brainError(["parts": #"[{"rect":[100,100,0,200]}]"#])
    #expect(flatRect.contains("Part 1 (rect)"))
    #expect(flatRect.contains("above 0"))

    let shortPath = brainError(["parts": #"[{"path":[[0,0]]}]"#])
    #expect(shortPath.contains("Part 1 (path)"))
    let badSmooth = brainError(["parts": #"[{"path":[[0,0],[10,10]],"smooth":"yes"}]"#])
    #expect(badSmooth.contains("Part 1 (path)"))
    #expect(badSmooth.contains("smooth"))

    let badGrid = brainError(["parts": #"[{"grid":[0,0,100,100,0,4]}]"#])
    #expect(badGrid.contains("Part 1 (grid)"))
    #expect(badGrid.contains("1 to 64"))

    let badWhich = brainError(["parts": #"[{"cells":[0,0,100,100,2,2],"which":"some"}]"#])
    #expect(badWhich.contains("Part 1 (cells)"))
    #expect(badWhich.contains("which"))

    let badMark = brainError(["parts": #"[{"line":[0,0,10,10]}]"#, "mark": "0"])
    #expect(badMark.contains("mark"))
}

@Test func drawLimitIsDrawingsMostParts() throws {
    let one = #"{"line":[0,0,1000,1000]}"#
    let most = "[" + Array(repeating: one, count: Drawing.mostParts).joined(separator: ",") + "]"
    let read = try drawJSON(["parts": most])
    #expect(read.json.hasPrefix("[{"))
    let many = "[" + Array(repeating: one, count: Drawing.mostParts + 1).joined(separator: ",") + "]"
    let error = brainError(["parts": many])
    #expect(error.contains("\(Drawing.mostParts)"))
    #expect(error.contains("split"))
}

// MARK: - Fitting

@Test func fitUsesOneScaleOnAWideCanvas() throws {
    let wide = CGRect(x: 100, y: 100, width: 800, height: 400)
    #expect(AgentDrawCall.fit(CGPoint(x: 0, y: 0), in: wide) == CGPoint(x: 300, y: 100))
    #expect(AgentDrawCall.fit(CGPoint(x: 1000, y: 1000), in: wide) == CGPoint(x: 700, y: 500))
    #expect(AgentDrawCall.fit(CGPoint(x: 500, y: 500), in: wide) == CGPoint(x: 500, y: 300))

    let center = AgentDrawCall.fit(CGPoint(x: 500, y: 500), in: wide)
    let right = AgentDrawCall.fit(CGPoint(x: 600, y: 500), in: wide)
    let down = AgentDrawCall.fit(CGPoint(x: 500, y: 600), in: wide)
    #expect(abs((right.x - center.x) - (down.y - center.y)) < 1e-9)

    let placed = AgentDrawCall.inPixels([
        ["ellipse": [500, 500, 100, 100]],
        ["rect": [100, 100, 200, 200]],
    ], canvas: wide)
    let ellipse = try #require(placed[0]["ellipse"] as? [NSNumber])
    let rect = try #require(placed[1]["rect"] as? [NSNumber])
    let rx = ellipse[2].doubleValue, ry = ellipse[3].doubleValue
    let rw = rect[2].doubleValue, rh = rect[3].doubleValue
    #expect(abs(rx - ry) < 1e-9)
    #expect(abs(rx - 40) < 1e-9 && abs(ry - 40) < 1e-9)
    #expect(abs(rw - rh) < 1e-9)
    #expect(abs(rw - 80) < 1e-9)
}

@Test func fitUsesOneScaleOnATallCanvas() {
    let tall = CGRect(x: 100, y: 50, width: 400, height: 800)
    #expect(AgentDrawCall.fit(CGPoint(x: 0, y: 0), in: tall) == CGPoint(x: 100, y: 250))
    #expect(AgentDrawCall.fit(CGPoint(x: 1000, y: 1000), in: tall) == CGPoint(x: 500, y: 650))
    #expect(AgentDrawCall.fit(CGPoint(x: 500, y: 500), in: tall) == CGPoint(x: 300, y: 450))

    let center = AgentDrawCall.fit(CGPoint(x: 500, y: 500), in: tall)
    let right = AgentDrawCall.fit(CGPoint(x: 600, y: 500), in: tall)
    let down = AgentDrawCall.fit(CGPoint(x: 500, y: 600), in: tall)
    #expect(abs((right.x - center.x) - (down.y - center.y)) < 1e-9)
}

// MARK: - Finding the canvas

private func picture(width: Int = 1280, height: Int = 720, _ body: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    body(context)
    return context.makeImage()!
}

private func paintPicture(canvas: CGRect = CGRect(x: 120, y: 110, width: 1040, height: 560),
                          desk: CGFloat = 0.75, page: CGFloat = 1.0, toolbar: CGFloat = 0.88) -> CGImage {
    picture { ctx in
        ctx.setFillColor(gray: desk, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(gray: toolbar, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 70))
        ctx.setFillColor(gray: 0.25, alpha: 1)
        for i in 0..<8 {
            ctx.fill(CGRect(x: 20 + i * 60, y: 18, width: 40, height: 34))
        }
        ctx.setFillColor(gray: page, alpha: 1)
        ctx.fill(canvas)
    }
}

private func stripesPicture() -> CGImage {
    picture { ctx in
        ctx.setFillColor(gray: 0.4, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(gray: 0.65, alpha: 1)
        for i in stride(from: 0, to: 1280, by: 40) {
            ctx.fill(CGRect(x: CGFloat(i), y: 0, width: 20, height: 720))
        }
    }
}

private func makeView(title: String? = "Untitled - Paint", image: CGImage? = nil, controls: [Control] = [],
                      words: [String] = [], marks: [AgentMark] = [], jpeg: String = "a") -> AgentView {
    let list = words.enumerated().map {
        Word(id: $0.offset + 1, text: $0.element, box: CGRect(x: 80, y: 60 + 30 * CGFloat($0.offset), width: 10 * CGFloat($0.element.count), height: 16))
    }
    var sight = Sight(jpeg: Data(jpeg.utf8), size: drawScreen, words: list, thumb: [])
    if title != nil || !controls.isEmpty { sight.controls = ControlList(window: title ?? "", all: controls) }
    return AgentView(jpeg: Data(jpeg.utf8), marks: marks, window: title, sight: sight, windows: [], closeUp: nil, source: image)
}

@Test func canvasIsFoundInASyntheticPaintPicture() throws {
    let paint = paintPicture()
    let controls = [
        Control(id: 1, kind: "pane", name: "Canvas", box: CGRect(x: 120.0 / 1280, y: 110.0 / 720, width: 1040.0 / 1280, height: 560.0 / 720)),
        Control(id: 2, kind: "button", name: "Brush", box: CGRect(x: 0.02, y: 0.03, width: 0.04, height: 0.05)),
    ]
    let canvas = try #require(AgentDrawCall.canvas(in: makeView(image: paint, controls: controls), mark: nil))
    let raw = CGRect(x: 120.0 / 1280, y: 110.0 / 720, width: 1040.0 / 1280, height: 560.0 / 720)
    #expect(canvas.minX >= raw.minX && canvas.maxX <= raw.maxX)
    #expect(canvas.minY >= raw.minY && canvas.maxY <= raw.maxY)
    #expect(canvas.contains(CGPoint(x: 0.5, y: 0.5)))
    #expect(abs(canvas.width - (raw.width - 0.04)) < 0.02)
    #expect(abs(canvas.height - (raw.height - 0.04)) < 0.02)
}

@Test func aSmallWhiteSheetWinsOverTheGreyAroundIt() throws {
    let picture = paintPicture(canvas: CGRect(x: 120, y: 110, width: 400, height: 400))
    let area = try #require(AgentDrawCall.area(of: picture, controls: []))
    #expect(area.minX * 1280 >= 118 && area.maxX * 1280 <= 522)
    #expect(area.minY * 720 >= 108 && area.maxY * 720 <= 512)
}

@Test func canvasAvoidsPressedControlsInsideIt() throws {
    let paint = paintPicture()
    let button = CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1)
    let control = Control(id: 1, kind: "button", name: "Fill", box: button)
    let canvas = try #require(AgentDrawCall.canvas(in: makeView(image: paint, controls: [control]), mark: nil))
    #expect(!canvas.intersects(button))
    #expect(canvas.width >= 0.2 && canvas.height >= 0.2)
}

@Test func canvasIsFoundOnADarkPage() throws {
    let dark = paintPicture(canvas: CGRect(x: 140, y: 100, width: 1000, height: 560), desk: 0.1, page: 0.2, toolbar: 0.3)
    let canvas = try #require(AgentDrawCall.canvas(in: makeView(title: "Untitled - Krita", image: dark), mark: nil))
    #expect(canvas.contains(CGPoint(x: 0.5, y: 0.5)))
    #expect(canvas.minX >= 140.0 / 1280 && canvas.maxX <= 1140.0 / 1280)
    #expect(canvas.minY >= 100.0 / 720 && canvas.maxY <= 660.0 / 720)
}

@Test func noCanvasWhenNothingEvenIsLargeEnough() {
    #expect(AgentDrawCall.canvas(in: makeView(image: stripesPicture()), mark: nil) == nil)
    let busy = picture { ctx in
        ctx.setFillColor(gray: 0.4, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(gray: 0.65, alpha: 1)
        for i in stride(from: 0, to: 1280, by: 40) {
            ctx.fill(CGRect(x: CGFloat(i), y: 0, width: 20, height: 720))
        }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 600, y: 300, width: 120, height: 100))
    }
    #expect(AgentDrawCall.canvas(in: makeView(image: busy), mark: nil) == nil)
}

@Test func canvasIsNilInATextWindowOrSnip() {
    let paint = paintPicture()
    #expect(AgentDrawCall.canvas(in: makeView(title: "poem - Notepad", image: paint), mark: nil) == nil)
    #expect(AgentDrawCall.canvas(in: makeView(title: "Snipping Tool", image: paint), mark: nil) == nil)
    #expect(AgentDrawCall.canvas(in: makeView(title: nil, image: paint), mark: nil) == nil)
}

@Test func aLargeMarkIsTheCanvasWithAMargin() throws {
    let mark = AgentMark(number: 3, kind: "pane", name: "Canvas", box: CGRect(x: 0.2, y: 0.25, width: 0.5, height: 0.4))
    let canvas = try #require(AgentDrawCall.canvas(in: makeView(image: nil), mark: mark))
    #expect(abs(canvas.minX - 0.22) < 1e-9)
    #expect(abs(canvas.minY - 0.27) < 1e-9)
    #expect(abs(canvas.maxX - 0.68) < 1e-9)
    #expect(abs(canvas.maxY - 0.63) < 1e-9)
    #expect(AgentDrawCall.canvas(in: makeView(title: "poem - Notepad", image: nil), mark: mark) == nil)
}

@Test func aSmallMarkFallsBackToThePicture() throws {
    let mark = AgentMark(number: 3, kind: "pane", name: "Canvas", box: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1))
    let canvas = try #require(AgentDrawCall.canvas(in: makeView(image: paintPicture()), mark: mark))
    #expect(canvas.contains(CGPoint(x: 0.5, y: 0.5)))
    #expect(canvas.width > 0.6)
}

// MARK: - Drawing on the PC

private final class DrawPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _drawings: [Drawing] = []
    var drawings: [Drawing] { lock.withLock { _drawings } }
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
    func draw(_ drawing: Drawing) async throws { lock.withLock { _drawings.append(drawing) } }
}

private final class DrawViews: @unchecked Sendable {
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

private func fastTimings() -> AgentHand.Timings {
    var t = AgentHand.Timings()
    t.settleFirst = 0.001; t.settleAgain = 0.001; t.settleAll = 0.01; t.settlePoll = 0.002
    return t
}

private func makeDrawHand(pc: DrawPC, views: DrawViews) -> AgentHand {
    AgentHand(
        pc: pc, helper: nil,
        on: { _ in },
        approve: { _, _ in true },
        lookAt: { _, _ in views.next() },
        changed: { old, new in old.jpeg != new.jpeg || old.window != new.window || old.sight.words.map(\.text) != new.sight.words.map(\.text) },
        now: { Date() },
        timings: fastTimings()
    )
}

private func drawAct(_ parts: String, mark: Int? = nil) -> AgentStep {
    AgentStep(see: "", point: 1, act: .draw(parts, mark: mark))
}

private let threeShapes = #"[{"line":[0,0,1000,1000]},{"ellipse":[500,500,150,150]},{"rect":[300,300,200,200]}]"#

@Test func drawingInPaintCallsDrawWithPointsInsideTheCanvas() async throws {
    let image = paintPicture()
    let before = makeView(title: "Untitled - Paint", image: image, jpeg: "a")
    let after = makeView(title: "Untitled - Paint", image: image, jpeg: "b")
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([before, after, after]))
    let result = try await hand.perform(drawAct(threeShapes))
    #expect(result.end == .did)
    #expect(result.changed)
    #expect(result.say.hasPrefix("Drew 3 shapes."))

    let drawing = try #require(pc.drawings.first)
    #expect(pc.drawings.count == 1)
    let canvas = try #require(AgentDrawCall.canvas(in: before, mark: nil))
    for op in drawing.ops {
        let points: [CGPoint]
        switch op {
        case .stroke(let list): points = list
        case .dot(let point): points = [point]
        }
        for point in points {
            #expect(point.x >= canvas.minX - 1e-6 && point.x <= canvas.maxX + 1e-6)
            #expect(point.y >= canvas.minY - 1e-6 && point.y <= canvas.maxY + 1e-6)
        }
    }
    // An ellipse with equal radii and a rect with equal sides stay round and square on the 16:9 screen.
    let strokes = drawing.strokes
    #expect(strokes.count == 3)
    let ellipse = strokes[1]
    let ex = (ellipse.map(\.x).max()! - ellipse.map(\.x).min()!) * drawScreen.width
    let ey = (ellipse.map(\.y).max()! - ellipse.map(\.y).min()!) * drawScreen.height
    #expect(abs(ex - ey) < 0.01)
    let box = strokes[2]
    let bx = (box.map(\.x).max()! - box.map(\.x).min()!) * drawScreen.width
    let by = (box.map(\.y).max()! - box.map(\.y).min()!) * drawScreen.height
    #expect(abs(bx - by) < 0.01)
}

@Test func unchangedCanvasSaysThePencilHint() async throws {
    let image = paintPicture()
    let same = makeView(title: "Untitled - Paint", image: image, jpeg: "a")
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([same, same, same]))
    let result = try await hand.perform(drawAct(threeShapes))
    #expect(result.end == .did)
    #expect(!result.changed)
    #expect(result.say.hasPrefix("Drew 3 shapes."))
    #expect(result.say.contains("Drew it, but the canvas looks the same. Is a pencil or brush chosen?"))
}

@Test func wrongProgramIsRefusedAndNothingIsDrawn() async throws {
    let before = makeView(title: "poem - Notepad", image: paintPicture())
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([before]))
    let result = try await hand.perform(drawAct(threeShapes))
    #expect(result.end == .cant)
    #expect(result.say == "Open a drawing program like Paint first, then draw.")
    #expect(pc.drawings.isEmpty)
}

@Test func noCanvasIsSaidAndNothingIsDrawn() async throws {
    let before = makeView(title: "Untitled - Paint", image: stripesPicture())
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([before]))
    let result = try await hand.perform(drawAct(threeShapes))
    #expect(result.end == .cant)
    #expect(result.say.contains("empty canvas"))
    #expect(pc.drawings.isEmpty)
}

@Test func aDrawingTooLongIsSplit() async throws {
    let before = makeView(title: "Untitled - Paint", image: paintPicture())
    let line = #"{"line":[0,0,1000,1000]}"#
    let parts = "[" + Array(repeating: line, count: 300).joined(separator: ",") + "]"
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([before]))
    let result = try await hand.perform(drawAct(parts))
    #expect(result.end == .cant)
    #expect(result.say.contains("split it into smaller draws"))
    #expect(pc.drawings.isEmpty)
}

@Test func aWindowComingToTheFrontAfterDrawingIsSaid() async throws {
    let image = paintPicture()
    let before = makeView(title: "Untitled - Paint", image: image, jpeg: "a")
    let after = makeView(title: "Solitaire", image: image, jpeg: "b")
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([before, after, after]))
    let result = try await hand.perform(drawAct(threeShapes))
    #expect(result.end == .cant)
    #expect(result.say.contains("Drew 3 shapes."))
    #expect(result.say.contains("Solitaire is now in front. I stopped."))
    #expect(pc.drawings.count == 1)
}

@Test func aQuestionAppearingAfterDrawingIsSaid() async throws {
    let image = paintPicture()
    let before = makeView(title: "Untitled - Paint", image: image, jpeg: "a")
    let after = makeView(title: "Untitled - Paint", image: image, words: ["Save changes?"], jpeg: "b")
    let pc = DrawPC()
    let hand = makeDrawHand(pc: pc, views: DrawViews([before, after, after]))
    let result = try await hand.perform(drawAct(threeShapes))
    #expect(result.end == .cant)
    #expect(result.say.contains("Drew 3 shapes."))
    #expect(result.say.contains("The PC asks whether to save"))
}

@Test func moreIsAddedAtTheSamePlaceOfAPaintedCanvas() throws {
    func painted(shift: CGFloat) -> CGImage {
        picture { ctx in
            ctx.setFillColor(gray: 0.75, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 120 + shift, y: 110, width: 1040, height: 520))
            ctx.setFillColor(gray: 0.1, alpha: 1)
            ctx.fill(CGRect(x: 600 + shift, y: 130, width: 40, height: 480))
        }
    }
    let empty = makeView(image: paintPicture(canvas: CGRect(x: 120, y: 110, width: 1040, height: 520)))
    let area = try #require(AgentDrawCall.canvas(in: empty, mark: nil))
    let drawn = AgentDrawCall.Drawn(program: AgentDrawCall.programName(empty), area: area, picture: painted(shift: 0))
    #expect(drawn.still(in: makeView(image: painted(shift: 0))))
    #expect(!drawn.still(in: makeView(image: painted(shift: 60))))
    #expect(!drawn.still(in: makeView(title: "Untitled - Notepad", image: painted(shift: 0))))
}

@Test func onlyDrawingProgramsCount() {
    #expect(AgentDrawCall.isDrawingProgram(makeView(title: "Unbenannt - Paint")))
    #expect(AgentDrawCall.isDrawingProgram(makeView(title: "Excalidraw - Google Chrome")))
    #expect(!AgentDrawCall.isDrawingProgram(makeView(title: "How to paint a wall - Google Chrome")))
    #expect(!AgentDrawCall.isDrawingProgram(makeView(title: "paint.txt - Notepad")))
}
