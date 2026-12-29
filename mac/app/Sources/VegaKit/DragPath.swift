import CoreGraphics
import Foundation
import os

/// Where a point of the PC's picture is on the Mac's screen. area: the stream window's view.
public enum Spot {
    /// Next to an edge means the edge: 5 of 1920 pixels.
    private static let near = 0.003

    /// For clicks and moves: a little inside, away from the window's rim and from the Mac's menu bar and Dock.
    public static func inside(_ point: CGPoint, of area: CGRect) -> CGPoint {
        CGPoint(x: area.minX + min(0.999, max(0.001, point.x)) * area.width, y: area.minY + min(0.999, max(0.001, point.y)) * area.height)
    }

    /// For the end of a drag. Windows fits a window into half of its screen only when the pointer is on the very first
    /// or last pixel, and `inside` stops one or two before it. So next to the left or right edge it goes all the way.
    public static func end(_ point: CGPoint, of area: CGRect) -> (at: CGPoint, edge: Bool) {
        let picture = Self.picture(in: area), x = area.minX + min(1, max(0, point.x)) * area.width, reach = picture.width * near
        var at = inside(point, of: area)
        // The stream window counts whole points, so half a point inside is the first or the last one.
        if let left = [picture.minX, area.minX].first(where: { abs(x - $0) <= reach }) { at.x = left + 0.5 }
        if let right = [picture.maxX, area.maxX].first(where: { abs(x - $0) <= reach }) { at.x = right - 0.5 }
        // Not into a corner of the Mac's screen: those can be set to do things.
        if at.x < area.minX + 1 || at.x > area.maxX - 1 { at.y = min(area.maxY - 8, max(area.minY + 8, at.y)) }
        return (at, x <= picture.minX + reach || x >= picture.maxX - reach)
    }

    /// Whether the stream fills the display it is on, so that no title bar belongs to its window. Full screen may leave
    /// out the strip beside the camera. A zoomed window is as big, but has the menu bar above it; and when the window
    /// itself says whether it is full screen (`fullScreen`), trust that instead of its size alone.
    public static func fills(_ window: CGRect, _ display: CGRect, menuBar: @autoclosure () -> Bool, fullScreen: Bool? = nil) -> Bool {
        if let fullScreen { return fullScreen && abs(display.width - window.width) < 2 }
        return abs(display.width - window.width) < 2 && (window.height > display.height - 2 || window.height > display.height - 60 && !menuBar())
    }

    /// Whether the Mac put the title bar of this window into a window of its own, as wide as the first one and at its
    /// top. It does so only in full screen, where the bar stays out of sight (alpha 0) until the pointer goes to the top.
    /// The menu bar alone cannot tell: while Vega's bar takes the keys, the Mac lists one over a full-screen stream too.
    public static func barApart(from window: CGRect, of owner: Int, in windows: [LayeredWindow]) -> Bool {
        windows.contains {
            $0.owner == owner && $0.layer == 0 && $0.bounds.height > 0 && $0.bounds.height < 60
                && abs($0.bounds.width - window.width) < 2 && abs($0.bounds.minX - window.minX) < 2 && abs($0.bounds.minY - window.minY) < 2
        }
    }

    /// Where the pointer goes after a drag to an edge. A Dock on that side of the Mac opens there and would take the next click.
    public static func away(from at: CGPoint, of area: CGRect) -> CGPoint {
        CGPoint(x: at.x < area.midX ? area.minX + area.width * 0.15 : area.maxX - area.width * 0.15, y: at.y)
    }

    /// The PC's 16 to 9 picture in the view, worked out as the stream window does it. A view of another shape has black bars.
    static func picture(in area: CGRect) -> CGRect {
        let width = (area.height * 16 / 9).rounded(.up), height = (area.width * 9 / 16).rounded(.up)
        if height > area.height { return CGRect(x: area.minX + ((area.width - width) / 2).rounded(.down), y: area.minY, width: width, height: area.height) }
        return CGRect(x: area.minX, y: area.minY + ((area.height - height) / 2).rounded(.down), width: area.width, height: height)
    }
}

/// Where the pointer was at Vega's own clicks, moves and keys in the last moment. Times are seconds since the Mac started, as events carry them.
public final class Trail: Sendable {
    private let places = OSAllocatedUnfairLock(initialState: [(at: CGPoint, when: Double)]())
    public init() {}

    public func add(_ at: CGPoint, now: Double) {
        places.withLock { all in
            all.append((at, now))
            all.removeAll { now - $0.when > 2 }
        }
    }

    public func around(_ time: Double) -> [CGPoint] { places.withLock { all in all.filter { abs($0.when - time) <= 0.5 }.map(\.at) } }
}

/// Tells the owner's hand on the mouse from everything else that moves it. Gets only events that are not Vega's own.
public struct Hand: Sendable {
    private let start: Double
    private var since = -Double.infinity, moved = 0.0, scrolled = 0.0
    private var last: CGPoint?, lastTime = -Double.infinity
    private var settling = true, vegaMoved = false

    public init(start: Double) { self.start = start }

    /// by: how far the event says the mouse went. own: where Vega put the pointer around that time.
    public mutating func moves(to at: CGPoint, by: Double, own: [CGPoint], now: Double) -> Bool {
        defer { last = at; lastTime = now }
        if !own.isEmpty { vegaMoved = true }
        // The hand that just pressed return or Go ahead comes to rest first. It has a second,
        // or up to three while it never stopped moving, but only until Vega uses the mouse or the keyboard.
        if now < start + 1, !vegaMoved { return false }
        if settling, now < start + 3, now - lastTime < 0.3, !vegaMoved { return false }
        settling = false
        tick(now)
        // macOS can roll a touch of the mouse and a jump of Vega's into one event. Only the way from where
        // Vega put the pointer is the hand's.
        let way = own.isEmpty ? by : (own + [last].compactMap { $0 }).reduce(by) { min($0, hypot($1.x - at.x, $1.y - at.y)) }
        // A nudged table is not a hand: 60 points within a second is.
        moved += way
        return moved > 60
    }

    /// notch: from a wheel with clicks, where a single one is meant. rolling: runs on after the fingers left the pad.
    /// Fingers that only rest on a pad or a Magic Mouse send scrolls too, of no or a few points.
    public mutating func scrolls(by: Double, notch: Bool, rolling: Bool, now: Double) -> Bool {
        guard !rolling, by > 0 else { return false }
        tick(now)
        scrolled += by
        return notch || scrolled > 10
    }

    private mutating func tick(_ now: Double) {
        if now - since > 1 { since = now; moved = 0; scrolled = 0 }
    }
}

/// The path a drag takes, and the button held along it. It posts through closures, so it can be
/// tried without a screen. Stopped on the way, it goes back and lets go where it began: halfway, a file
/// would drop into whatever happens to be below.
public struct DragPath: Sendable {
    public enum Event: Sendable, Equatable { case down, move, up }

    public static let firstStep: CGFloat = 4
    public static let moves = 24...40
    public static let pressWait = 0.06, moveWait = 0.012, endWait = 0.15
    /// At the edge of the screen Windows first shows a preview of the half, and only then fits the window into it. Over a stream that takes most of a second.
    public static let edgeWait = 1.2

    public let from: CGPoint, to: CGPoint
    /// Seconds at the end before the button is let go.
    public let rest: Double
    public init(from: CGPoint, to: CGPoint, rest: Double = endWait) { self.from = from; self.to = to; self.rest = rest }

    public var points: [CGPoint] { Self.points(from: from, to: to) }

    /// One move along a path through several points: corner is true at each point the path was given.
    public struct Step: Sendable, Equatable {
        public let point: CGPoint
        public let corner: Bool
        public init(point: CGPoint, corner: Bool) { self.point = point; self.corner = corner }
    }

    /// Small moves along a path through these points, 0 to 1 across the picture. Every given point is kept
    /// exactly, and longer pieces are split into moves of about 10 pixels in a picture of `size`.
    public static func along(_ points: [CGPoint], size: CGSize = CGSize(width: 1920, height: 1080), most: Int = 600) -> [Step] {
        guard points.count > 1 else { return [] }
        let w = max(1, size.width), h = max(1, size.height)
        var lengths: [CGFloat] = []
        var total: CGFloat = 0
        for i in 1..<points.count {
            let dx = (points[i].x - points[i - 1].x) * w, dy = (points[i].y - points[i - 1].y) * h
            let distance = (dx * dx + dy * dy).squareRoot()
            lengths.append(distance)
            total += distance
        }
        guard total > 0 else { return [] }
        let step = max(10, total / CGFloat(max(1, most - points.count)))
        var steps: [Step] = []
        for i in 1..<points.count {
            let from = points[i - 1], to = points[i], distance = lengths[i - 1]
            guard distance > 0 else {
                // A path that ends where it stood still lets go there.
                if i == points.count - 1 { steps.append(Step(point: to, corner: true)) }
                continue
            }
            let count = max(1, Int(ceil(distance / step)))
            if count > 1 {
                for s in 1..<count {
                    let t = CGFloat(s) / CGFloat(count)
                    steps.append(Step(point: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), corner: false))
                }
            }
            steps.append(Step(point: to, corner: true))
        }
        return steps
    }

    /// The small moves after the press: a first few pixels, then 24 to 40 with a slow start and a slow end.
    public static func points(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        let distance = sqrt(dx * dx + dy * dy)
        guard distance > 0 else { return [] }
        let count = min(moves.upperBound, max(moves.lowerBound, Int(distance / 10)))
        let first = min(firstStep / distance, 1)
        var all = [CGPoint(x: a.x + dx * first, y: a.y + dy * first)]
        for i in 1..<count {
            let t = Double(i) / Double(count - 1)
            let eased = t * t * (3 - 2 * t)
            let share = first + (1 - first) * eased
            all.append(CGPoint(x: a.x + dx * share, y: a.y + dy * share))
        }
        return all
    }

    /// hold: seconds to keep the button down before the first move.
    public func run(hold: Double = 0, sleep: @escaping @Sendable (Double) async throws -> Void, post: @escaping @Sendable (Event, CGPoint) -> Void) async throws {
        try Task.checkCancellation()
        post(.down, from)
        do {
            if hold > 0 { try await sleep(hold) }
            try await sleep(Self.pressWait)
            let path = points
            for (i, point) in path.enumerated() {
                post(.move, point)
                if i < path.count - 1 { try await sleep(Self.moveWait) }
            }
            // A pointer that only stands still sends nothing: a tiny move at the edge tells Windows that it is still there.
            if rest >= Self.edgeWait {
                try await sleep(rest / 4)
                post(.move, CGPoint(x: to.x, y: to.y + 2))
                try await sleep(rest / 4)
                post(.move, to)
                try await sleep(rest / 2)
            } else {
                try await sleep(rest)
            }
            try Task.checkCancellation()
        } catch {
            post(.move, from)
            post(.up, from)
            throw error
        }
        post(.up, to)
    }
}

public extension Sweep {
    var start: CGPoint? { points.first }
    var end: CGPoint? { points.last }

    /// The start, every point where the path changes direction, and the end.
    var spots: [CGPoint] {
        var clean: [CGPoint] = []
        for point in points where clean.last != point { clean.append(point) }
        guard let first = clean.first, let last = clean.last else { return [] }
        guard clean.count > 2 else { return clean }
        var result: [CGPoint] = [first]
        for i in 1..<(clean.count - 1) {
            let a = clean[i - 1], b = clean[i], c = clean[i + 1]
            let x1 = b.x - a.x, y1 = b.y - a.y, x2 = c.x - b.x, y2 = c.y - b.y
            let l1 = hypot(x1, y1), l2 = hypot(x2, y2)
            guard l1 > 0, l2 > 0 else { continue }
            let cross = x1 * y2 - y1 * x2
            let dot = x1 * x2 + y1 * y2
            if abs(cross) > 1e-3 * l1 * l2 || dot < 0 { result.append(b) }
        }
        result.append(last)
        return result
    }
}

/// One small relative move of a turn.
public struct TurnStep: Sendable, Equatable {
    public let dx: Int
    public let dy: Int
    public init(dx: Int, dy: Int) { self.dx = dx; self.dy = dy }
}

public extension MouseTurn {
    /// Small relative moves whose sum is exactly dx and dy, each at most about 40 pixels on either axis.
    var steps: [TurnStep] {
        guard dx != 0 || dy != 0 else { return [] }
        let length = hypot(Double(dx), Double(dy))
        let count = max(1, min(100, min(Int(ceil(length / 40)), max(abs(dx), abs(dy)))))
        var steps: [TurnStep] = []
        steps.reserveCapacity(count)
        var lastX = 0, lastY = 0
        for i in 1...count {
            let x = Int((Double(dx) * Double(i) / Double(count)).rounded())
            let y = Int((Double(dy) * Double(i) / Double(count)).rounded())
            steps.append(TurnStep(dx: x - lastX, dy: y - lastY))
            lastX = x
            lastY = y
        }
        return steps
    }
}

/// Runs the paced actions of a drawing and always lets the left button go if something fails or the task is
/// cancelled, in an independent task so cancellation cannot keep it down.
public enum DrawRun {
    public static func run(
        _ actions: [DrawAction],
        perform: @escaping @Sendable (DrawAction) async throws -> Void,
        recover: @escaping @Sendable (CGPoint) async -> Void
    ) async throws {
        var down = false
        var current = CGPoint.zero
        do {
            for action in actions {
                try Task.checkCancellation()
                switch action {
                case .down(let point):
                    down = true
                    current = point
                    try await perform(action)
                case .up:
                    try await perform(action)
                    down = false
                case .arrive(let point), .move(let point):
                    try await perform(action)
                    current = point
                case .glide, .wait:
                    try await perform(action)
                }
            }
        } catch {
            if down { await Task { await recover(current) }.value }
            throw error
        }
    }
}
