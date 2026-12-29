import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let drawSize = CGSize(width: 1000, height: 500)
private func drawSight(_ words: [Word] = []) -> Sight { Sight(jpeg: Data(), size: drawSize, words: words, thumb: []) }

private func drawStep(_ parts: String, area: String = "[100,50,800,400]", say: String = "Draw") throws -> Step {
    let json = "{\"say\":\"\(say)\",\"do\":\"draw\",\"area\":\(area),\"parts\":\(parts)}"
    return try Step.read(json, sight: drawSight())
}

private func reading(_ parts: String, area: String = "[100,50,800,400]") throws -> Drawing {
    guard case .draw(let drawing) = try drawStep(parts, area: area).move else {
        Issue.record("not a draw")
        throw PilotError.brain("not a draw")
    }
    return drawing
}

private func brainError(_ json: String) throws -> String {
    do {
        _ = try Step.read(json, sight: drawSight())
        Issue.record("accepted: \(json)")
        return ""
    } catch PilotError.brain(let why) {
        return why
    } catch {
        Issue.record("wrong error: \(error)")
        return ""
    }
}

private func brainError(parts: String, area: String = "[100,50,800,400]") throws -> String {
    try brainError("{\"do\":\"draw\",\"area\":\(area),\"parts\":\(parts)}")
}

private func pixel(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * drawSize.width, y: p.y * drawSize.height) }
private func close(_ a: CGPoint, _ b: CGPoint, tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }
private func closePixel(_ p: CGPoint, _ want: CGPoint) -> Bool { close(pixel(p), want) }

// MARK: - Geometry

@Test func gridLinesAreExactAndMeetExactly() {
    let rect = CGRect(x: 10, y: 20, width: 333, height: 211)
    let lines = Drawing.gridLines(rect, columns: 7, rows: 5)
    #expect(lines.count == (7 + 1) + (5 + 1))
    let vertical = Array(lines.prefix(8)), horizontal = Array(lines.dropFirst(8))
    // Outer border corners are the very same points.
    #expect(vertical.first?.first == CGPoint(x: 10, y: 20))
    #expect(vertical.first?.last == CGPoint(x: 10, y: 231))
    #expect(vertical.last?.first == CGPoint(x: 343, y: 20))
    #expect(vertical.last?.last == CGPoint(x: 343, y: 231))
    #expect(horizontal.first?.first == CGPoint(x: 10, y: 20))
    #expect(horizontal.first?.last == CGPoint(x: 343, y: 20))
    #expect(horizontal.last?.first == CGPoint(x: 10, y: 231))
    #expect(horizontal.last?.last == CGPoint(x: 343, y: 231))
    // Every line ends exactly on the outer border lines, and inner lines are evenly spaced.
    for (i, line) in vertical.enumerated() {
        #expect(line.count == 2 && line[0].y == 20 && line[1].y == 231 && line[0].x == line[1].x)
        #expect(abs(line[0].x - (10 + 333 * Double(i) / 7)) < 1e-9)
    }
    for (i, line) in horizontal.enumerated() {
        #expect(line.count == 2 && line[0].x == 10 && line[1].x == 343 && line[0].y == line[1].y)
        #expect(abs(line[0].y - (20 + 211 * Double(i) / 5)) < 1e-9)
    }
    // The corners the strokes share are identical, and the outer border is included.
    #expect(vertical.first![0] == horizontal.first![0])
    #expect(vertical.last![1] == horizontal.last![1])
    #expect(vertical.count == 8 && horizontal.count == 6)
}

@Test func gridFromTheActionIsExactInTheScreenshot() throws {
    let drawing = try reading(#"[{"grid":[100,50,400,400,8,8]}]"#)
    #expect(drawing.ops.count == 18)
    let strokes = drawing.strokes
    #expect(strokes.count == 18)
    let vertical = strokes.prefix(9), horizontal = strokes.dropFirst(9)
    for (i, line) in vertical.enumerated() {
        let p = pixel(line[0])
        #expect(abs(p.x - (100 + 50 * Double(i))) < 1e-9 && abs(p.y - 50) < 1e-9)
        #expect(line[0].x == line[1].x && abs(pixel(line[1]).y - 450) < 1e-9)
    }
    for (i, line) in horizontal.enumerated() {
        let p = pixel(line[0])
        #expect(abs(p.y - (50 + 50 * Double(i))) < 1e-9 && abs(p.x - 100) < 1e-9)
        #expect(line[0].y == line[1].y && abs(pixel(line[1]).x - 500) < 1e-9)
    }
    // Shared corners are the same points, so lines meet exactly.
    #expect(vertical.first?.first == horizontal.first?.first)
    #expect(vertical.last?.last == horizontal.last?.last)
}

@Test func eightByEightCellsHave32EachWithExactMiddles() throws {
    for which in ["odd", "even"] {
        let drawing = try reading(#"[{"cells":[100,50,400,400,8,8],"which":"\#(which)"}]"#)
        #expect(drawing.ops.count == 32)
        #expect(drawing.dots.count == 32)
        #expect(drawing.strokes.isEmpty)
        var expected: [CGPoint] = []
        for r in 0..<8 {
            for c in 0..<8 where (r + c) % 2 == (which == "even" ? 0 : 1) {
                expected.append(CGPoint(x: 100 + 400 * (Double(c) + 0.5) / 8, y: 50 + 400 * (Double(r) + 0.5) / 8))
            }
        }
        #expect(expected.count == 32)
        for (dot, want) in zip(drawing.dots, expected) {
            let p = pixel(dot)
            #expect(abs(p.x - want.x) < 1e-9 && abs(p.y - want.y) < 1e-9)
        }
        let topLeft = CGPoint(x: 125, y: 75)
        let hasTopLeft = drawing.dots.contains { p in
            let q = pixel(p)
            return abs(q.x - topLeft.x) < 1e-9 && abs(q.y - topLeft.y) < 1e-9
        }
        #expect(hasTopLeft == (which == "even"))
    }
    let all = try reading(#"[{"cells":[100,50,400,400,8,8],"which":"all"}]"#)
    #expect(all.dots.count == 64)
}

@Test func ellipseClosesAndEveryPointIsOnIt() throws {
    let outline = Drawing.ellipseOutline(cx: 220, cy: 160, rx: 80, ry: 40)
    #expect(outline.count > 8)
    #expect(outline.first == outline.last)
    for p in outline {
        let dx = (p.x - 220) / 80, dy = (p.y - 160) / 40
        #expect(abs(dx * dx + dy * dy - 1) < 1e-9)
    }
    let drawing = try reading(#"[{"ellipse":[220,160,80,40]}]"#)
    #expect(drawing.strokes.count == 1)
    let stroke = drawing.strokes[0]
    #expect(stroke.first == stroke.last)
    #expect(drawing.ops == [.stroke(stroke)])
}

@Test func smoothPathGoesThroughAllItsPoints() throws {
    let points = [CGPoint(x: 100, y: 200), CGPoint(x: 200, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 400, y: 100)]
    let curve = Drawing.smoothPath(points)
    #expect(curve.count > points.count)
    var searchFrom = 0
    for point in points {
        guard let at = curve[searchFrom...].firstIndex(of: point) else {
            Issue.record("missing point \(point)")
            return
        }
        searchFrom = at + 1
    }
    let drawing = try reading(#"[{"path":[[100,200],[200,100],[300,200],[400,100]],"smooth":true}]"#)
    #expect(drawing.strokes.count == 1)
    let stroke = drawing.strokes[0]
    #expect(stroke.count == (points.count - 1) * Drawing.smoothSamples + 1)
    for point in points {
        #expect(stroke.contains(CGPoint(x: point.x / drawSize.width, y: point.y / drawSize.height)))
    }
    let straight = try reading(#"[{"path":[[100,200],[200,100],[300,200]],"smooth":false}]"#)
    #expect(straight.strokes.count == 1 && straight.strokes[0].count == 3)
    #expect(straight.strokes[0].map(pixel).reduce(true) { ok, p in ok && points.contains(p) })
}

@Test func partsKeepTheirOrderAndStrokesMatchTheirShape() throws {
    let drawing = try reading(#"[{"line":[150,100,250,100]},{"dots":[[300,200],[400,300]]},{"rect":[100,100,100,50]},{"ellipse":[500,200,50,30]},{"line":[600,100,650,150]}]"#)
    #expect(drawing.ops.count == 6)
    guard case .stroke(let line) = drawing.ops[0] else { Issue.record("first is not a line"); return }
    #expect(line.count == 2 && closePixel(line[0], CGPoint(x: 150, y: 100)) && closePixel(line[1], CGPoint(x: 250, y: 100)))
    guard case .dot(let firstDot) = drawing.ops[1], case .dot(let secondDot) = drawing.ops[2] else { Issue.record("dots out of order"); return }
    #expect(closePixel(firstDot, CGPoint(x: 300, y: 200)) && closePixel(secondDot, CGPoint(x: 400, y: 300)))
    guard case .stroke(let outline) = drawing.ops[3] else { Issue.record("no rect outline"); return }
    #expect(outline.count == 5 && outline.first == outline.last)
    #expect(closePixel(outline[0], CGPoint(x: 100, y: 100)) && closePixel(outline[1], CGPoint(x: 200, y: 100)))
    #expect(closePixel(outline[2], CGPoint(x: 200, y: 150)) && closePixel(outline[3], CGPoint(x: 100, y: 150)))
    guard case .stroke(let ring) = drawing.ops[4] else { Issue.record("no ellipse"); return }
    #expect(ring.first == ring.last)
    guard case .stroke(let last) = drawing.ops[5] else { Issue.record("last line missing"); return }
    #expect(closePixel(last[1], CGPoint(x: 650, y: 150)))
}

// MARK: - Pacing

@Test func pacedMovesAreSmallAndExactAtCornersAndEnd() throws {
    let drawing = try reading(#"[{"path":[[100,100],[300,100],[300,300]]}]"#)
    let actions = drawing.actions
    guard case .arrive(let start)? = actions.first,
          case .down(let downAt)? = actions.dropFirst(2).first,
          case .up(let upAt)? = actions.dropLast(1).last else {
        Issue.record("missing button actions")
        return
    }
    #expect(closePixel(start, CGPoint(x: 100, y: 100)))
    #expect(downAt == start)
    #expect(closePixel(upAt, CGPoint(x: 300, y: 300)))
    let moves = actions.compactMap { action -> CGPoint? in
        if case .move(let point) = action { return point }
        return nil
    }
    #expect(moves.count == 17 + 17)
    #expect(moves.last == upAt)
    let corner = CGPoint(x: 300, y: 100)
    #expect(moves.contains { p in
        let q = pixel(p)
        return abs(q.x - corner.x) < 1e-9 && abs(q.y - corner.y) < 1e-9
    })
    var previous = start
    for point in moves {
        let a = pixel(previous), b = pixel(point)
        let distance = hypot(b.x - a.x, b.y - a.y)
        #expect(distance >= DrawPace.minStep - 1e-6 && distance <= DrawPace.maxStep + 1e-6)
        previous = point
    }
    // Waits between the moves are all the same short pace.
    let waits = actions.compactMap { action -> Double? in
        if case .wait(let seconds) = action { return seconds }
        return nil
    }
    #expect(waits.filter { abs($0 - DrawPace.moveWait) < 1e-12 }.count == moves.count - 1)
    #expect(DrawPace.moveWait == 0.008 && DrawPace.minStep == 6 && DrawPace.maxStep == 12)
    #expect(DrawPace.bucketWait == 0.06 && DrawPace.maxSeconds == 90)
}

@Test func dotsAreClicksWithABucketWait() throws {
    let drawing = try reading(#"[{"dots":[[200,200],[400,300]]}]"#)
    let actions = drawing.actions
    #expect(actions == [
        .arrive(CGPoint(x: 0.2, y: 0.4)), .wait(DrawPace.beforeDown),
        .down(CGPoint(x: 0.2, y: 0.4)), .wait(DrawPace.clickHold), .up(CGPoint(x: 0.2, y: 0.4)), .wait(DrawPace.bucketWait),
        .arrive(CGPoint(x: 0.4, y: 0.6)), .wait(DrawPace.beforeDown),
        .down(CGPoint(x: 0.4, y: 0.6)), .wait(DrawPace.clickHold), .up(CGPoint(x: 0.4, y: 0.6)), .wait(DrawPace.bucketWait),
    ])
}

// MARK: - Refusals

@Test func aPointOutsideTheAreaIsRefusedNamingThePart() throws {
    let why = try brainError(parts: #"[{"line":[150,100,150,150]},{"ellipse":[200,150,150,40]}]"#, area: "[100,50,200,200]")
    #expect(why.contains("Part 2") && why.contains("ellipse") && why.contains("outside"))
    let grid = try brainError(parts: #"[{"grid":[100,50,300,300,4,4]}]"#, area: "[100,50,200,200]")
    #expect(grid.contains("Part 1") && grid.contains("grid") && grid.contains("outside"))
    let smooth = try brainError(parts: #"[{"path":[[150,150],[350,150],[150,150]],"smooth":true}]"#, area: "[100,50,200,200]")
    #expect(smooth.contains("Part 1") && smooth.contains("path") && smooth.contains("outside"))
    let corner = try brainError(parts: #"[{"dots":[[99,100]]}]"#)
    #expect(corner.contains("Part 1") && corner.contains("dots") && corner.contains("outside"))
    let area = try brainError(parts: #"[{"line":[150,100,250,100]}]"#, area: "[900,400,200,200]")
    #expect(area.contains("area") && area.contains("outside"))
}

@Test func limitsAreRefusedInWordsTheModelCanActOn() throws {
    let line = #"{"line":[110,60,120,70]}"#
    let many = Array(repeating: line, count: Drawing.mostParts + 1).joined(separator: ",")
    let parts = try brainError(parts: "[\(many)]")
    #expect(parts.contains("300") && parts.contains("split it"))

    let points = try brainError(parts: #"[{"cells":[100,50,400,400,64,64],"which":"all"}]"#)
    #expect(points.contains("4000") && points.contains("split it") && points.contains("Part 1"))

    let tooLong = try brainError(parts: #"[{"cells":[100,50,400,400,24,24],"which":"all"}]"#)
    #expect(tooLong.contains("90") && tooLong.contains("split it"))
    let fits = try reading(#"[{"cells":[100,50,400,400,23,23],"which":"all"}]"#)
    #expect(fits.dots.count == 23 * 23)
    #expect(fits.estimate <= DrawPace.maxSeconds)
}

@Test func badNumbersAndWrongShapesAreRefused() throws {
    let cases: [(String, String)] = [
        (#"{"do":"draw","parts":[{"line":[100,100,200,200]}]}"#, "area"),
        (#"{"do":"draw","area":[100,50,800,400]}"#, "parts"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[]}"#, "parts"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":"line"}"#, "parts"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[123]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"circle":[1,2,3]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":[100,100,200]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"path":[[100,100]]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"rect":[100,100,0,50]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"ellipse":[300,200,-5,5]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"grid":[100,50,400,400,0,8]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"grid":[100,50,400,400,8,65]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"grid":[100,50,400,400,8.5,8]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"cells":[100,50,400,400,8,8]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"cells":[100,50,400,400,8,8],"which":"up"}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"path":[[100,100],[200,100]],"smooth":"yes"}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":[100,100,200,100],"rect":[100,100,50,50]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":["NaN",100,200,100]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":[true,100,200,100]}]}"#, "Part 1"),
        (#"{"do":"draw","area":[100,50,800,400],"parts":[{"dots":[[50,100]]}]}"#, "outside"),
        (#"{"do":"draw","area":[100,50,-10,100],"parts":[{"line":[100,100,200,100]}]}"#, "area"),
    ]
    for (json, expected) in cases {
        let why = try brainError(json)
        #expect(!why.isEmpty && why.contains(expected), "\(json) gave \(why)")
    }
    let line = try brainError(parts: #"[{"line":[100,100,"NaN",100]}]"#)
    #expect(line.contains("Part 1") && line.contains("line") && line.contains("finite"))
    let path = try brainError(parts: #"[{"path":[[100,100],[200,100]],"smooth":"yes"}]"#)
    #expect(path.contains("Part 1") && path.contains("path") && path.contains("smooth"))
    let column = try brainError(parts: #"[{"grid":[100,50,400,400,8,65]}]"#)
    #expect(column.contains("Part 1") && column.contains("grid") && column.contains("1 to 64"))
}

// MARK: - Guard

@Test func guardAsksForRiskyTextUnderAStrokeEndAndUnderADot() throws {
    let endWord = Word(id: 1, text: "Delete", box: CGRect(x: 760, y: 190, width: 80, height: 20))
    let endSight = drawSight([endWord])
    let endStep = try Step.read(#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":[150,200,800,200]}]}"#, sight: endSight)
    let endScene = Guard.Scene(words: [endWord], size: drawSize)
    #expect(Guard.check(endStep, on: endScene) == .ask("This can delete something."))

    let dotWord = Word(id: 1, text: "Buy now", box: CGRect(x: 470, y: 290, width: 60, height: 20))
    let dotSight = drawSight([dotWord])
    let dotStep = try Step.read(#"{"do":"draw","area":[100,50,800,400],"parts":[{"dots":[[500,300]]}]}"#, sight: dotSight)
    let dotScene = Guard.Scene(words: [dotWord], size: drawSize)
    #expect(Guard.check(dotStep, on: dotScene) == .ask("This can cost money."))

    let cornerWord = Word(id: 1, text: "Delete", box: CGRect(x: 90, y: 40, width: 80, height: 20))
    let cornerSight = drawSight([cornerWord])
    let cornerStep = try Step.read(#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":[200,200,300,200]}]}"#, sight: cornerSight)
    #expect(Guard.check(cornerStep, on: Guard.Scene(words: [cornerWord], size: drawSize)) == .ask("This can delete something."))

    let ordinary = try Step.read(#"{"do":"draw","area":[100,50,800,400],"parts":[{"line":[200,200,300,200]}]}"#, sight: drawSight())
    #expect(Guard.check(ordinary, on: Guard.Scene(size: drawSize)) == .go)
}

@Test func guardStillForbidsVendorWindowsDuringADraw() throws {
    let vendorWord = Word(id: 1, text: "Apollo", box: CGRect(x: 460, y: 290, width: 80, height: 20))
    let sight = drawSight([vendorWord])
    let step = try Step.read(#"{"do":"draw","area":[100,50,800,400],"parts":[{"dots":[[500,300]]}]}"#, sight: sight)
    guard case .never = Guard.check(step, on: Guard.Scene(words: [vendorWord], size: drawSize)) else {
        Issue.record("vendor window allowed")
        return
    }
    let stop = try Step.read(#"{"say":"Stop Sunshine","do":"draw","area":[100,50,800,400],"parts":[{"line":[200,200,300,200]}]}"#, sight: drawSight())
    guard case .never = Guard.check(stop, on: Guard.Scene(size: drawSize)) else {
        Issue.record("vendor window allowed by words")
        return
    }
}

@Test func drawIsNotAllowedInThenLists() throws {
    #expect(Later(["do": "draw", "area": [100, 50, 800, 400], "parts": [["line": [100, 100, 200, 200]]]]) == nil)
    let raw = #"{"do":"click","x":100,"y":100,"then":[{"do":"draw","area":[100,50,800,400],"parts":[{"line":[100,100,200,200]}]},{"do":"press","keys":"tab"}]}"#
    let plan = try Plan.read(raw, sight: drawSight())
    guard case .click(let point, .left, count: 1, on: "") = plan.first.move else { Issue.record("not a click"); return }
    #expect(close(point, CGPoint(x: 0.1, y: 0.2)))
    #expect(plan.later.isEmpty)
}

// MARK: - Button release and default PC

private final class DrawLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    private var lastMove: CGPoint?
    func add(_ event: String) { lock.withLock { events.append(event) } }
    func moved(_ point: CGPoint) { lock.withLock { lastMove = point } }
    var all: [String] { lock.withLock { events } }
    var movedTo: CGPoint? { lock.withLock { lastMove } }
}

@Test func drawingReleasesTheButtonOnCancelInTheMiddle() async throws {
    let drawing = try reading(#"[{"line":[100,100,900,100]}]"#)
    let log = DrawLog()
    let task = Task {
        try await DrawRun.run(drawing.actions, perform: { action in
            switch action {
            case .arrive(let p): log.add("arrive \(p.x),\(p.y)")
            case .glide: log.add("glide")
            case .down: log.add("down")
            case .move(let p):
                log.add("move")
                log.moved(p)
                if log.all.filter({ $0 == "move" }).count == 3 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            case .wait:
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(1))
            case .up: log.add("up")
            }
        }, recover: { point in
            log.add("recover")
            log.moved(point)
        })
    }
    do {
        try await task.value
        Issue.record("the drawing finished although it was cancelled")
    } catch {}
    let events = log.all
    #expect(events.contains("down"))
    #expect(!events.contains("up"))
    #expect(events.filter { $0 == "recover" }.count == 1)
    let thirdMove = drawing.actions.compactMap { action -> CGPoint? in
        if case .move(let p) = action { return p }
        return nil
    }[2]
    #expect(log.movedTo == thirdMove)
}

@Test func drawingReleasesTheButtonOnError() async throws {
    let drawing = try reading(#"[{"dots":[[200,200],[400,300]]}]"#)
    let log = DrawLog()
    struct Boom: Error {}
    do {
        try await DrawRun.run(drawing.actions, perform: { action in
            switch action {
            case .arrive: log.add("arrive")
            case .down: log.add("down")
            case .up: log.add("up")
            case .wait:
                if log.all.contains("down") { throw Boom() }
            case .glide, .move: break
            }
        }, recover: { point in
            log.add("recover \(point.x),\(point.y)")
        })
        Issue.record("the drawing finished although it failed")
    } catch is Boom {}
    #expect(log.all == ["arrive", "down", "recover 0.2,0.4"])
}

private final class RecordingPC: PC, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    var events: [String] { lock.withLock { _events } }
    func look() async throws -> CGImage {
        let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return c.makeImage()!
    }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        lock.withLock { _events.append("click \(point.x),\(point.y)") }
    }
    func hover(_ point: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint, hold: Double) async throws {
        lock.withLock { _events.append("drag \(from.x),\(from.y) -> \(to.x),\(to.y)") }
    }
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

@Test func aPlainPCDrawsWithDragsAndClicksInOrder() async throws {
    let drawing = try reading(#"[{"line":[100,100,300,100]},{"dots":[[200,200],[300,300]]}]"#)
    let pc = RecordingPC()
    try await pc.draw(drawing)
    let events = pc.events
    #expect(events.count == 3)
    #expect(events[0].hasPrefix("drag 0.1,0.2 -> 0.3,0.2"))
    #expect(events[1].hasPrefix("click 0.2,0.4"))
    #expect(events[2].hasPrefix("click 0.3,0.6"))
}

@Test func aWindowOverTheCanvasIsNoticedBeforeDrawing() throws {
    let board: [Any] = [["cells": [100, 100, 400, 400, 8, 8], "which": "all"]]
    let drawing = try Drawing.read(area: [100, 100, 400, 400], parts: board, in: CGSize(width: 1280, height: 720))
    #expect(drawing.watch.count <= 80)
    // Something 150 by 150 anywhere on the board covers at least one of the places.
    for x in stride(from: 100.0, through: 350, by: 25) {
        for y in stride(from: 100.0, through: 350, by: 25) {
            let window = CGRect(x: x / 1280, y: y / 720, width: 150 / 1280, height: 150 / 720)
            #expect(drawing.watch.contains { window.contains($0) })
        }
    }
}
