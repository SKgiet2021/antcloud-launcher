import CoreFoundation
import CoreGraphics
import Foundation

/// The pacing numbers for drawing, all in one place. Seconds and pixels of the screenshot.
public enum DrawPace {
    /// Seconds between two moves along a stroke.
    public static let moveWait = 0.008
    /// Moves along a stroke are 6 to 12 pixels long where a segment allows it.
    public static let minStep: CGFloat = 6
    public static let maxStep: CGFloat = 12
    /// A short pause before the button goes down.
    public static let beforeDown = 0.06
    /// A short pause after the button goes down, before the first move.
    public static let pressWait = 0.06
    /// The end of a stroke has to reach the program before the button comes up.
    public static let beforeUp = 0.04
    /// A short pause after the button comes up.
    public static let afterUp = 0.06
    /// How long the button stays down for a dot click.
    public static let clickHold = 0.045
    /// A bucket click needs time to fill before the next click.
    public static let bucketWait = 0.06
    /// One draw may take at most this long; longer drawings must be split.
    public static let maxSeconds = 90.0
}

/// One step of drawing on the PC, with all pacing unfolded in order.
public enum DrawAction: Sendable, Equatable {
    /// Move the pointer to a stroke's start or a dot.
    case arrive(CGPoint)
    /// Her pointer glides to the end of the stroke (only a sign; the real moves follow).
    case glide(CGPoint)
    /// The left button goes down here.
    case down(CGPoint)
    /// Move the pointer with the button down.
    case move(CGPoint)
    /// Wait this many seconds.
    case wait(Double)
    /// The left button comes up here.
    case up(CGPoint)
}

/// A whole picture to draw in one action: strokes with the left button down and single clicks, in order.
/// Points are 0 to 1 across the picture. `size` is the screenshot size the model's pixels were measured in.
public struct Drawing: Sendable, Equatable {
    public enum Op: Sendable, Equatable {
        /// One stroke, from its first point to its last, with the left button held down.
        case stroke([CGPoint])
        /// One click, for example with the bucket tool.
        case dot(CGPoint)
    }

    public let ops: [Op]
    /// The drawing area, 0 to 1 across the picture.
    public let area: CGRect
    /// The size of the screenshot in pixels, kept for pacing moves by pixels.
    public let size: CGSize
    /// Estimated seconds to draw, from the pacing numbers.
    public let estimate: Double

    public init(ops: [Op], area: CGRect, size: CGSize) {
        self.ops = ops
        self.area = area
        self.size = size
        self.estimate = Self.estimate(ops: ops, size: size)
    }

    /// All strokes in order.
    public var strokes: [[CGPoint]] {
        ops.compactMap { op in
            if case .stroke(let points) = op { return points }
            return nil
        }
    }

    /// All dots in order.
    public var dots: [CGPoint] {
        ops.compactMap { op in
            if case .dot(let point) = op { return point }
            return nil
        }
    }

    /// Places to look at right before drawing: a window that came up over the canvas meanwhile shows at one of them.
    var watch: [CGPoint] {
        let all = ops.flatMap { op -> [CGPoint] in
            switch op {
            case .stroke(let points): [points.first, points.last].compactMap { $0 }
            case .dot(let point): [point]
            }
        }
        let every = max(1, all.count / 60)
        let area = (1...3).flatMap { y in (1...3).map { x in CGPoint(x: self.area.minX + self.area.width * CGFloat(x) / 4, y: self.area.minY + self.area.height * CGFloat(y) / 4) } }
        return area + stride(from: 0, to: all.count, by: every).map { all[$0] }
    }

    // MARK: Limits

    public static let mostParts = 300
    public static let mostPoints = 4000
    static let smoothSamples = 12
    static let ellipseSegments = 64

    // MARK: Geometry (pixel space)

    /// A rectangle's outline in one closed stroke: four corners and back to the start.
    static func rectOutline(_ rect: CGRect) -> [CGPoint] {
        let x = rect.minX, y = rect.minY, r = rect.maxX, b = rect.maxY
        return [CGPoint(x: x, y: y), CGPoint(x: r, y: y), CGPoint(x: r, y: b), CGPoint(x: x, y: b), CGPoint(x: x, y: y)]
    }

    /// An ellipse's outline in one closed stroke. Its first and last points are the same.
    static func ellipseOutline(cx: Double, cy: Double, rx: Double, ry: Double) -> [CGPoint] {
        var points: [CGPoint] = []
        points.reserveCapacity(ellipseSegments + 1)
        for i in 0..<ellipseSegments {
            let angle = 2 * Double.pi * Double(i) / Double(ellipseSegments)
            points.append(CGPoint(x: cx + rx * cos(angle), y: cy + ry * sin(angle)))
        }
        // Close where it began, exactly.
        points.append(points[0])
        return points
    }

    /// Every line of a grid, outer border too: vertical lines left to right, then horizontal lines top to bottom.
    /// Lines share their exact endpoints, so lines meet exactly.
    static func gridLines(_ rect: CGRect, columns: Int, rows: Int) -> [[CGPoint]] {
        let x = Double(rect.minX), y = Double(rect.minY), w = Double(rect.width), h = Double(rect.height)
        let right = x + w, bottom = y + h
        var lines: [[CGPoint]] = []
        lines.reserveCapacity(columns + rows + 2)
        for c in 0...columns {
            let lx: Double
            if c == 0 { lx = x } else if c == columns { lx = right } else { lx = x + w * Double(c) / Double(columns) }
            lines.append([CGPoint(x: lx, y: y), CGPoint(x: lx, y: bottom)])
        }
        for r in 0...rows {
            let ly: Double
            if r == 0 { ly = y } else if r == rows { ly = bottom } else { ly = y + h * Double(r) / Double(rows) }
            lines.append([CGPoint(x: x, y: ly), CGPoint(x: right, y: ly)])
        }
        return lines
    }

    /// The middle of every cell of a grid selected by "odd", "even" or "all".
    /// "even" holds the top left cell, so a cell is even when its column and row add up to an even number.
    static func cellMiddles(_ rect: CGRect, columns: Int, rows: Int, which: String) -> [CGPoint] {
        let x = Double(rect.minX), y = Double(rect.minY), w = Double(rect.width), h = Double(rect.height)
        var points: [CGPoint] = []
        for r in 0..<rows {
            for c in 0..<columns {
                let even = (r + c) % 2 == 0
                if which == "even" && !even { continue }
                if which == "odd" && even { continue }
                let mx = x + w * (Double(c) + 0.5) / Double(columns)
                let my = y + h * (Double(r) + 0.5) / Double(rows)
                points.append(CGPoint(x: mx, y: my))
            }
        }
        return points
    }

    /// A Catmull-Rom curve through every point, in the same pixel space.
    /// Every original point appears exactly in the result, in order.
    static func smoothPath(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var result: [CGPoint] = []
        result.reserveCapacity((points.count - 1) * smoothSamples + 1)
        for i in 0..<(points.count - 1) {
            let p0 = points[max(0, i - 1)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(points.count - 1, i + 2)]
            result.append(p1)
            for step in 1..<smoothSamples {
                let t = Double(step) / Double(smoothSamples)
                let t2 = t * t, t3 = t2 * t
                let x = 0.5 * (2 * Double(p1.x)
                    + (-Double(p0.x) + Double(p2.x)) * t
                    + (2 * Double(p0.x) - 5 * Double(p1.x) + 4 * Double(p2.x) - Double(p3.x)) * t2
                    + (-Double(p0.x) + 3 * Double(p1.x) - 3 * Double(p2.x) + Double(p3.x)) * t3)
                let y = 0.5 * (2 * Double(p1.y)
                    + (-Double(p0.y) + Double(p2.y)) * t
                    + (2 * Double(p0.y) - 5 * Double(p1.y) + 4 * Double(p2.y) - Double(p3.y)) * t2
                    + (-Double(p0.y) + 3 * Double(p1.y) - 3 * Double(p2.y) + Double(p3.y)) * t3)
                result.append(CGPoint(x: x, y: y))
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    // MARK: Pacing

    /// How many moves one straight piece takes: the fewest steps that keep each move at most 12 pixels.
    static func stepCount(distance: CGFloat) -> Int {
        guard distance > 0 else { return 0 }
        return max(1, Int(ceil(distance / DrawPace.maxStep)))
    }

    /// The points to move to after the button is down along one stroke, in the same normalized space.
    /// Every corner and the end are exact, and each piece is split into moves of 6 to 12 pixels where it is long enough.
    /// The first point is where the button went down, so it is left out.
    public static func moves(along stroke: [CGPoint], size: CGSize) -> [CGPoint] {
        guard stroke.count > 1 else { return [] }
        let w = max(1, size.width), h = max(1, size.height)
        var moves: [CGPoint] = []
        for i in 1..<stroke.count {
            let from = stroke[i - 1], to = stroke[i]
            let dx = (to.x - from.x) * w, dy = (to.y - from.y) * h
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance > 0 else { continue }
            let count = max(1, Int(ceil(distance / DrawPace.maxStep)))
            if count > 1 {
                for step in 1..<count {
                    let t = Double(step) / Double(count)
                    moves.append(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
                }
            }
            moves.append(to)
        }
        return moves
    }

    /// The whole drawing in order, with every move, button change and pause laid out.
    public var actions: [DrawAction] { Self.actions(for: ops, size: size) }

    static func actions(for ops: [Op], size: CGSize) -> [DrawAction] {
        var list: [DrawAction] = []
        for op in ops {
            switch op {
            case .stroke(let points):
                guard let start = points.first else { continue }
                let end = points.last ?? start
                let steps = moves(along: points, size: size)
                list.append(.arrive(start))
                list.append(.wait(DrawPace.beforeDown))
                list.append(.down(start))
                list.append(.wait(DrawPace.pressWait))
                if !steps.isEmpty {
                    list.append(.glide(end))
                    for (i, point) in steps.enumerated() {
                        list.append(.move(point))
                        if i < steps.count - 1 { list.append(.wait(DrawPace.moveWait)) }
                    }
                }
                list.append(.wait(DrawPace.beforeUp))
                list.append(.up(end))
                list.append(.wait(DrawPace.afterUp))
            case .dot(let point):
                list.append(.arrive(point))
                list.append(.wait(DrawPace.beforeDown))
                list.append(.down(point))
                list.append(.wait(DrawPace.clickHold))
                list.append(.up(point))
                list.append(.wait(DrawPace.bucketWait))
            }
        }
        return list
    }

    /// How many moves a stroke takes after the button goes down, without building them all.
    static func moveCount(for stroke: [CGPoint], size: CGSize) -> Int {
        guard stroke.count > 1 else { return 0 }
        let w = max(1, size.width), h = max(1, size.height)
        var count = 0
        for i in 1..<stroke.count {
            let dx = (stroke[i].x - stroke[i - 1].x) * w, dy = (stroke[i].y - stroke[i - 1].y) * h
            count += stepCount(distance: (dx * dx + dy * dy).squareRoot())
        }
        return count
    }

    static func estimate(ops: [Op], size: CGSize) -> Double {
        var total = 0.0
        for op in ops {
            switch op {
            case .stroke(let points):
                let moves = moveCount(for: points, size: size)
                total += DrawPace.beforeDown + DrawPace.pressWait + DrawPace.beforeUp + DrawPace.afterUp
                total += Double(max(0, moves - 1)) * DrawPace.moveWait
            case .dot:
                total += DrawPace.beforeDown + DrawPace.clickHold + DrawPace.bucketWait
            }
        }
        return total
    }

    // MARK: Reading the model's action

    /// Reads "area" and "parts" in pixels of the screenshot. Throws in words the model can act on,
    /// naming the part that is wrong. Nothing is drawn before this succeeds.
    static func read(area rawArea: Any?, parts rawParts: Any?, in size: CGSize) throws -> Drawing {
        let area = try readArea(rawArea, size: size)
        guard let list = rawParts as? [Any], !list.isEmpty else {
            throw PilotError.brain("\"draw\" needs \"parts\": a list of shapes to draw, like {\"line\":[x1,y1,x2,y2]}.")
        }
        guard list.count <= mostParts else {
            throw PilotError.brain("A draw can have at most \(mostParts) parts, but this one has \(list.count); split it into smaller draws.")
        }
        var pixelOps: [Op] = []
        var totalPoints = 0
        for (index, item) in list.enumerated() {
            let name = "Part \(index + 1)"
            guard let part = item as? [String: Any] else {
                throw PilotError.brain("\(name) must be an object like {\"line\":[x1,y1,x2,y2]}.")
            }
            let kind = try kind(of: part, name: name)
            let label = "\(name) (\(kind))"
            var ops: [Op] = []
            var pointCount = 0

            switch kind {
            case "line":
                let n = try numbers(part["line"], count: 4, shape: "[x1, y1, x2, y2]", label: label)
                let a = CGPoint(x: n[0], y: n[1]), b = CGPoint(x: n[2], y: n[3])
                try inside([a, b], area, label: label)
                ops = [.stroke([a, b])]
                pointCount = 2

            case "path":
                let given = try pointList(part["path"], minimum: 2, label: label)
                var smooth = false
                if let raw = part["smooth"], !(raw is NSNull) {
                    guard let value = boolean(raw) else {
                        throw PilotError.brain("\(label): \"smooth\" must be true or false.")
                    }
                    smooth = value
                }
                let expected = smooth && given.count > 2 ? (given.count - 1) * smoothSamples + 1 : given.count
                try ensureRoom(expected, total: totalPoints, label: label)
                let points = smooth ? Self.smoothPath(given) : given
                try inside(points, area, label: label)
                ops = [.stroke(points)]
                pointCount = points.count

            case "rect":
                let n = try numbers(part["rect"], count: 4, shape: "[x, y, w, h]", label: label)
                guard n[2] > 0, n[3] > 0 else { throw PilotError.brain("\(label) needs a width and height above 0.") }
                let outline = Self.rectOutline(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
                try inside(outline, area, label: label)
                ops = [.stroke(outline)]
                pointCount = outline.count

            case "ellipse":
                let n = try numbers(part["ellipse"], count: 4, shape: "[cx, cy, rx, ry]", label: label)
                guard n[2] > 0, n[3] > 0 else { throw PilotError.brain("\(label) needs radii above 0.") }
                let outline = Self.ellipseOutline(cx: n[0], cy: n[1], rx: n[2], ry: n[3])
                try inside(outline, area, label: label)
                ops = [.stroke(outline)]
                pointCount = outline.count

            case "grid":
                let n = try numbers(part["grid"], count: 6, shape: "[x, y, w, h, columns, rows]", label: label)
                guard n[2] > 0, n[3] > 0 else { throw PilotError.brain("\(label) needs a width and height above 0.") }
                let (columns, rows) = try gridSize(columns: n[4], rows: n[5], label: label)
                try ensureRoom((columns + rows + 2) * 2, total: totalPoints, label: label)
                let lines = Self.gridLines(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), columns: columns, rows: rows)
                for line in lines { try inside(line, area, label: label) }
                ops = lines.map { .stroke($0) }
                pointCount = lines.reduce(0) { $0 + $1.count }

            case "dots":
                let points = try pointList(part["dots"], minimum: 1, label: label)
                try ensureRoom(points.count, total: totalPoints, label: label)
                try inside(points, area, label: label)
                ops = points.map { .dot($0) }
                pointCount = points.count

            case "cells":
                let n = try numbers(part["cells"], count: 6, shape: "[x, y, w, h, columns, rows]", label: label)
                guard n[2] > 0, n[3] > 0 else { throw PilotError.brain("\(label) needs a width and height above 0.") }
                let (columns, rows) = try gridSize(columns: n[4], rows: n[5], label: label)
                guard let rawWhich = part["which"] as? String, ["odd", "even", "all"].contains(rawWhich.lowercased()) else {
                    throw PilotError.brain("\(label) needs \"which\": \"odd\", \"even\" or \"all\".")
                }
                let which = rawWhich.lowercased()
                let cells = columns * rows
                let even = (cells + 1) / 2
                let expected = which == "all" ? cells : which == "even" ? even : cells - even
                try ensureRoom(expected, total: totalPoints, label: label)
                let points = Self.cellMiddles(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), columns: columns, rows: rows, which: which)
                try inside(points, area, label: label)
                ops = points.map { .dot($0) }
                pointCount = points.count

            default:
                throw PilotError.brain("\(name) is not a known part.")
            }

            if !ops.isEmpty {
                try ensureRoom(pointCount, total: totalPoints, label: label)
                totalPoints += pointCount
                pixelOps += ops
            }
        }

        let w = max(1, size.width), h = max(1, size.height)
        func normalized(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / w, y: point.y / h) }
        let ops: [Op] = pixelOps.map { op in
            switch op {
            case .stroke(let points): .stroke(points.map(normalized))
            case .dot(let point): .dot(normalized(point))
            }
        }
        let normalizedArea = CGRect(x: area.minX / w, y: area.minY / h, width: area.width / w, height: area.height / h)
        let drawing = Drawing(ops: ops, area: normalizedArea, size: size)
        guard drawing.estimate <= DrawPace.maxSeconds else {
            throw PilotError.brain("This drawing would take about \(Int(ceil(drawing.estimate))) seconds, more than the \(Int(DrawPace.maxSeconds)) seconds one draw may take; split it into smaller draws.")
        }
        return drawing
    }

    // MARK: Reading helpers

    private static let kinds = ["line", "path", "rect", "ellipse", "grid", "dots", "cells"]

    private static func kind(of part: [String: Any], name: String) throws -> String {
        let found = kinds.filter { part[$0] != nil }
        if found.isEmpty {
            throw PilotError.brain("\(name) is not a known part. Use one of line, path, rect, ellipse, grid, dots or cells.")
        }
        if found.count > 1 {
            throw PilotError.brain("\(name) has more than one shape. Give it only one of line, path, rect, ellipse, grid, dots or cells.")
        }
        return found[0]
    }

    private static func readArea(_ raw: Any?, size: CGSize) throws -> CGRect {
        guard let list = raw as? [Any], list.count == 4 else {
            throw PilotError.brain("\"draw\" needs \"area\": [x, y, w, h], the empty canvas or drawing area in pixels.")
        }
        guard let x = finite(list[0]), let y = finite(list[1]), let w = finite(list[2]), let h = finite(list[3]) else {
            throw PilotError.brain("\"area\" must be [x, y, w, h], four finite numbers in pixels.")
        }
        guard w > 0, h > 0 else {
            throw PilotError.brain("\"area\" needs a width and height above 0.")
        }
        guard x >= 0, y >= 0, x + w <= size.width + 1e-7, y + h <= size.height + 1e-7 else {
            throw PilotError.brain("The drawing area [\(show(x)), \(show(y)), \(show(w)), \(show(h))] is outside the \(show(Double(size.width)))x\(show(Double(size.height))) screenshot. Keep the whole area inside the picture.")
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func numbers(_ raw: Any?, count: Int, shape: String, label: String) throws -> [Double] {
        guard let list = raw as? [Any], list.count == count else {
            throw PilotError.brain("\(label) needs \(shape).")
        }
        var result: [Double] = []
        result.reserveCapacity(count)
        for item in list {
            guard let value = finite(item) else {
                throw PilotError.brain("\(label) needs \(shape) with finite numbers only.")
            }
            result.append(value)
        }
        return result
    }

    private static func pointList(_ raw: Any?, minimum: Int, label: String) throws -> [CGPoint] {
        guard let list = raw as? [Any], list.count >= minimum else {
            throw PilotError.brain("\(label) needs a list of at least \(minimum) points, each [x, y].")
        }
        guard list.count <= mostPoints else {
            throw PilotError.brain("\(label) has more than \(mostPoints) points; split it into smaller draws.")
        }
        var points: [CGPoint] = []
        points.reserveCapacity(list.count)
        for item in list {
            guard let pair = item as? [Any], pair.count == 2, let x = finite(pair[0]), let y = finite(pair[1]) else {
                throw PilotError.brain("\(label) needs points as [x, y] with finite numbers.")
            }
            points.append(CGPoint(x: x, y: y))
        }
        return points
    }

    private static func gridSize(columns: Any?, rows: Any?, label: String) throws -> (Int, Int) {
        guard let c = finite(columns), let r = finite(rows), let cols = whole(c), let rws = whole(r),
              (1...64).contains(cols), (1...64).contains(rws) else {
            throw PilotError.brain("\(label): columns and rows must be whole numbers from 1 to 64.")
        }
        return (cols, rws)
    }

    private static func ensureRoom(_ count: Int, total: Int, label: String) throws {
        guard total + count <= mostPoints else {
            throw PilotError.brain("\(label) takes the drawing past \(mostPoints) points in all; split it into smaller draws.")
        }
    }

    private static func finite(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
            let d = number.doubleValue
            return d.isFinite ? d : nil
        }
        if let text = value as? String, let d = Double(text), d.isFinite { return d }
        return nil
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func whole(_ value: Double) -> Int? {
        guard value.isFinite, value == value.rounded(), abs(value) <= 1e9 else { return nil }
        return Int(value)
    }

    private static func inside(_ points: [CGPoint], _ area: CGRect, label: String) throws {
        let eps: CGFloat = 1e-7
        for point in points where point.x < area.minX - eps || point.x > area.maxX + eps || point.y < area.minY - eps || point.y > area.maxY + eps {
            throw PilotError.brain("\(label) has a point at \(show(Double(point.x))), \(show(Double(point.y))) outside the drawing area. Keep every point inside \"area\".")
        }
    }

    private static func show(_ value: Double) -> String {
        guard value.isFinite else { return value > 0 ? "huge" : value < 0 ? "-huge" : "0" }
        if value == value.rounded(), abs(value) < 1e12 { return String(Int(value)) }
        return String(format: "%.2f", value)
    }
}
