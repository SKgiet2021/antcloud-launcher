import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import VegaKit

// MARK: - The order of the clicks, without any window

/// Which note the owner is on. A click on a later note skips those before it.
struct TeachOrder: Equatable, Sendable {
    let numbers: [Int]
    private(set) var passed: Set<Int> = []
    private(set) var clicked: [Int] = []

    init(numbers: [Int]) { self.numbers = numbers }

    var current: Int? { numbers.first { !passed.contains($0) } }
    var isDone: Bool { current == nil }

    /// What the owner did when the wait ends.
    var result: OwnerDid {
        if clicked == numbers { return .all }
        return clicked.isEmpty ? .nothing : .some(clicked)
    }

    /// A click on a note: a later one skips the earlier ones.
    @discardableResult
    mutating func click(on number: Int) -> Int? {
        guard let index = numbers.firstIndex(of: number), !passed.contains(number) else { return nil }
        for earlier in numbers[..<index] { passed.insert(earlier) }
        passed.insert(number)
        clicked.append(number)
        return number
    }

    /// Which note a click at this point of the Mac's screen hits. nil: no note is there.
    @discardableResult
    mutating func click(at point: CGPoint, area: CGRect, notes: [PlacedNote], margin: CGFloat = 12) -> Int? {
        var hit: Int?
        var hitIndex = Int.max
        for note in notes where !passed.contains(note.number) {
            let box = Self.screenBox(note.box, in: area).insetBy(dx: -margin, dy: -margin)
            guard box.contains(point), let index = numbers.firstIndex(of: note.number) else { continue }
            if index < hitIndex {
                hitIndex = index
                hit = note.number
            }
        }
        guard let hit else { return nil }
        return click(on: hit)
    }

    /// The box on the Mac's screen, from the spot on the PC's picture (0 to 1, from the top left).
    static func screenBox(_ box: CGRect, in area: CGRect) -> CGRect {
        CGRect(x: area.minX + box.minX * area.width, y: area.minY + box.minY * area.height,
               width: box.width * area.width, height: box.height * area.height)
    }
}

// MARK: - Colours and sizes

/// A note's colour as plain numbers, so laying out needs nothing from AppKit.
struct NoteColor: Sendable {
    let r: CGFloat, g: CGFloat, b: CGFloat
    func cg(_ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
}

/// Six colours that stand apart also for colour-blind eyes; the number and the words carry the meaning anyway.
enum TeachPalette {
    static let colors: [NoteColor] = [
        NoteColor(r: 0.34, g: 0.71, b: 0.91), // sky blue
        NoteColor(r: 0.90, g: 0.62, b: 0.00), // orange
        NoteColor(r: 0.00, g: 0.66, b: 0.47), // bluish green
        NoteColor(r: 0.84, g: 0.37, b: 0.17), // vermillion
        NoteColor(r: 0.80, g: 0.47, b: 0.71), // reddish purple
        NoteColor(r: 0.94, g: 0.84, b: 0.26), // yellow
    ]

    static func color(_ number: Int) -> NoteColor {
        colors[(max(1, number) - 1) % colors.count]
    }
}

struct TeachMetrics: Sendable {
    let size: CGSize
    let fontSize: CGFloat
    let line: CGFloat
    let circle: CGFloat
    let textWidth: CGFloat
    let padding: CGFloat
    let gap: CGFloat
}

/// Card sizes and where cards and arrows go: all in points from the picture's top left, y down.
enum TeachLayout {
    static let edge: CGFloat = 6
    static let arrowGap: CGFloat = 5
    static let cardGap: CGFloat = 8

    static func metrics(words: String, in size: CGSize) -> TeachMetrics {
        let font: CGFloat = size.width < 800 ? 11 : 13
        let line = ceil(font * 1.3)
        let maxHeight = max(18, size.height - 2 * edge)
        let height = min(max(30, line + 18), maxHeight)
        let circle = min(22, max(8, height - 10))
        let padding: CGFloat = 10
        let gap: CGFloat = 7
        let maxCard = max(24, min(size.width - 2 * edge, 360))
        let mostText = max(20, maxCard - (padding * 2 + circle + gap))
        // Measured, since Hindi or Chinese letters are wider than Latin ones.
        let natural = ceil((words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: font, weight: .semibold)]).width) + 2
        let textWidth = min(max(24, natural), mostText)
        let width = min(maxCard, padding * 2 + circle + gap + ceil(textWidth))
        return TeachMetrics(size: CGSize(width: width, height: height), fontSize: font, line: line, circle: circle,
                            textWidth: max(1, width - padding * 2 - circle - gap), padding: padding, gap: gap)
    }

    static func normalizedBox(_ note: PlacedNote, in size: CGSize) -> CGRect {
        let board = CGRect(origin: .zero, size: size)
        let raw = CGRect(x: note.box.minX * size.width, y: note.box.minY * size.height,
                         width: note.box.width * size.width, height: note.box.height * size.height)
        let clipped = raw.intersection(board)
        return clipped.isNull ? raw : clipped
    }

    static func clamp(_ rect: CGRect, into inside: CGRect) -> CGRect {
        let x = min(max(rect.minX, inside.minX), max(inside.minX, inside.maxX - rect.width))
        let y = min(max(rect.minY, inside.minY), max(inside.minY, inside.maxY - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    static func arrowPoints(card: CGRect, box: CGRect) -> (from: CGPoint, to: CGPoint) {
        let center = CGPoint(x: box.midX, y: box.midY)
        let cardCenter = CGPoint(x: card.midX, y: card.midY)
        let from = rayPoint(of: card, from: cardCenter, toward: center, exit: true)
        let grown = box.insetBy(dx: -arrowGap, dy: -arrowGap)
        let to: CGPoint
        if grown.contains(cardCenter) {
            to = nearestPointOnEdge(of: grown, to: cardCenter)
        } else {
            let hit = rayPoint(of: grown, from: cardCenter, toward: center, exit: false)
            to = hit == cardCenter ? nearestPointOnEdge(of: grown, to: cardCenter) : hit
        }
        return (from, to)
    }

    /// Where the ray from `origin` toward `target` leaves a rectangle (it starts inside) or enters it.
    static func rayPoint(of rect: CGRect, from origin: CGPoint, toward target: CGPoint, exit: Bool) -> CGPoint {
        let dx = target.x - origin.x, dy = target.y - origin.y
        guard abs(dx) > 0.0001 || abs(dy) > 0.0001 else { return origin }
        var tMin: CGFloat = -.infinity, tMax: CGFloat = .infinity
        let axes: [(o: CGFloat, d: CGFloat, lo: CGFloat, hi: CGFloat)] = [
            (origin.x, dx, rect.minX, rect.maxX),
            (origin.y, dy, rect.minY, rect.maxY),
        ]
        for axis in axes {
            if abs(axis.d) < 0.0001 {
                if axis.o < axis.lo || axis.o > axis.hi { return origin }
            } else {
                var t1 = (axis.lo - axis.o) / axis.d
                var t2 = (axis.hi - axis.o) / axis.d
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1)
                tMax = min(tMax, t2)
            }
        }
        guard tMin <= tMax else { return origin }
        let t = exit ? tMax : tMin
        guard t.isFinite, t > 0 else { return origin }
        return CGPoint(x: origin.x + dx * t, y: origin.y + dy * t)
    }

    static func nearestPointOnEdge(of rect: CGRect, to point: CGPoint) -> CGPoint {
        let x = min(max(point.x, rect.minX), rect.maxX)
        let y = min(max(point.y, rect.minY), rect.maxY)
        let left = abs(point.x - rect.minX), right = abs(rect.maxX - point.x)
        let top = abs(point.y - rect.minY), bottom = abs(rect.maxY - point.y)
        let best = min(left, right, top, bottom)
        if best == left { return CGPoint(x: rect.minX, y: y) }
        if best == right { return CGPoint(x: rect.maxX, y: y) }
        if best == top { return CGPoint(x: x, y: rect.minY) }
        return CGPoint(x: x, y: rect.maxY)
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        return both.isNull ? 0 : both.width * both.height
    }

    static func segment(_ a: CGPoint, _ b: CGPoint, hits rect: CGRect) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var tMin: CGFloat = 0, tMax: CGFloat = 1
        let axes: [(o: CGFloat, d: CGFloat, lo: CGFloat, hi: CGFloat)] = [
            (a.x, dx, rect.minX, rect.maxX),
            (a.y, dy, rect.minY, rect.maxY),
        ]
        for axis in axes {
            if abs(axis.d) < 0.0001 {
                if axis.o < axis.lo || axis.o > axis.hi { return false }
            } else {
                var t1 = (axis.lo - axis.o) / axis.d
                var t2 = (axis.hi - axis.o) / axis.d
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1)
                tMax = min(tMax, t2)
                if tMin > tMax { return false }
            }
        }
        return true
    }

    struct Candidate {
        let rect: CGRect
        let direction: Int
    }

    struct Score: Comparable {
        var overThing: CGFloat
        var overCard: CGFloat
        var arrowThing: Int
        var arrowCard: Int
        var direction: Int
        var distance: CGFloat

        static func < (a: Score, b: Score) -> Bool {
            if a.overThing != b.overThing { return a.overThing < b.overThing }
            if a.overCard != b.overCard { return a.overCard < b.overCard }
            if a.arrowThing != b.arrowThing { return a.arrowThing < b.arrowThing }
            if a.arrowCard != b.arrowCard { return a.arrowCard < b.arrowCard }
            if a.direction != b.direction { return a.direction < b.direction }
            return a.distance < b.distance
        }
    }

    /// Right, left, below, above, then further and further away, each lined up with the thing.
    static func candidates(size: CGSize, target: CGRect) -> [Candidate] {
        let w = size.width, h = size.height
        let gaps: [CGFloat] = [cardGap, 22, 40, 64, 94, 132, 180, 240, 310, 400]
        var list: [Candidate] = []
        for extra in gaps {
            let ys = [target.midY - h / 2, target.minY, target.maxY - h]
            let xs = [target.midX - w / 2, target.minX, target.maxX - w]
            for y in ys { list.append(Candidate(rect: CGRect(x: target.maxX + extra, y: y, width: w, height: h), direction: 0)) }
            for y in ys { list.append(Candidate(rect: CGRect(x: target.minX - extra - w, y: y, width: w, height: h), direction: 1)) }
            for x in xs { list.append(Candidate(rect: CGRect(x: x, y: target.maxY + extra, width: w, height: h), direction: 2)) }
            for x in xs { list.append(Candidate(rect: CGRect(x: x, y: target.minY - extra - h, width: w, height: h), direction: 3)) }
        }
        return list
    }

    static func score(card: CGRect, target: CGRect, boxes: [CGRect], placed: [CGRect], direction: Int) -> Score {
        let arrow = arrowPoints(card: card, box: target)
        let overThing = boxes.reduce(CGFloat(0)) { $0 + overlap(card, $1) }
        let padded = card.insetBy(dx: -3, dy: -3)
        let overCard = placed.reduce(CGFloat(0)) { $0 + overlap(padded, $1) }
        let arrowThing = boxes.filter { !$0.equalTo(target) && segment(arrow.from, arrow.to, hits: $0) }.count
        let arrowCard = placed.filter { segment(arrow.from, arrow.to, hits: $0.insetBy(dx: -2, dy: -2)) }.count
        let distance = hypot(card.midX - target.midX, card.midY - target.midY)
        return Score(overThing: overThing, overCard: overCard, arrowThing: arrowThing, arrowCard: arrowCard,
                     direction: direction, distance: distance)
    }
}

// MARK: - The teacher

/// Shows the notes over the stream and waits for the owner's clicks.
@MainActor final class TeachNotes: AgentTeacher {
    /// True while the notes are up: the owner's clicks and typing are wanted, not a reason to stop.
    private let onTeaching: @MainActor @Sendable (Bool) -> Void
    private var handToken = 0

    init(onTeaching: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        self.onTeaching = onTeaching
    }

    nonisolated func teach(_ notes: [PlacedNote], seconds: Double) async throws -> OwnerDid {
        try await teachHere(notes, seconds: seconds)
    }

    private func teachHere(_ notes: [PlacedNote], seconds: Double) async throws -> OwnerDid {
        let sorted = notes.sorted { $0.number < $1.number }
        guard !sorted.isEmpty else { return .nothing }
        guard Self.area() != nil else { return .hidden }
        let run = TeachRun(notes: sorted)
        let view = TeachNotesView()
        view.prepare(notes: sorted, order: run.order)
        handToken += 1
        let token = handToken
        onTeaching(true)
        defer {
            run.ended = true
            // A newer teach may already show its own notes.
            if handToken == token { Hands.shared.hideNotes() }
            // The old rule about the owner's hand comes back a moment after the last click.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.handToken == token else { return }
                self.onTeaching(false)
            }
        }
        Hands.shared.presentNotes(view)
        guard Self.area() != nil else { return .hidden }

        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak run] event in
            guard let run, let at = event.cgEvent?.location else { return }
            Task { @MainActor in run.send(.click(at)) }
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        watchHidden(run: run, token: token)

        var deadline = ContinuousClock.now + .seconds(seconds)
        while true {
            try Task.checkCancellation()
            guard !run.ended else { throw CancellationError() }
            let left = ContinuousClock.now.duration(to: deadline)
            if left <= .zero { return run.order.result }
            let generation = run.generation
            let timer = Task { @MainActor in
                try? await Task.sleep(for: left)
                if !Task.isCancelled, run.generation == generation, !run.ended { run.send(.timeout(generation)) }
            }
            let event = await withTaskCancellationHandler {
                await run.next()
            } onCancel: {
                Task { @MainActor in run.send(.cancelled) }
            }
            timer.cancel()
            switch event {
            case .cancelled:
                throw CancellationError()
            case .hidden:
                return .hidden
            case .timeout(let gen):
                guard gen == run.generation else { continue }
                return run.order.result
            case .click(let point):
                guard let area = Self.area() else { return .hidden }
                if let note = run.order.click(at: point, area: area, notes: sorted) {
                    run.generation += 1
                    deadline = ContinuousClock.now + .seconds(seconds)
                    view.clicked(note, order: run.order)
                    if run.order.isDone {
                        // Let the tick show for a moment before the notes go.
                        try? await Task.sleep(for: .milliseconds(400))
                        try Task.checkCancellation()
                        return run.order.result
                    }
                }
            }
        }
    }

    /// Ends the wait as .hidden when the stream window closes, hides or leaves the screen.
    private func watchHidden(run: TeachRun, token: Int) {
        let place = StreamPlace.shared
        withObservationTracking {
            _ = place.picture
            _ = place.frame
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.handToken == token, !run.ended else { return }
                if StreamPlace.shared.picture == nil {
                    run.send(.hidden)
                } else {
                    self.watchHidden(run: run, token: token)
                }
            }
        }
    }

    /// Where the PC's picture is on the Mac's screen, from the top left of the main display.
    static func area() -> CGRect? {
        guard let picture = StreamPlace.shared.picture, picture.width > 1, picture.height > 1 else { return nil }
        let height = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x: picture.minX, y: height - picture.maxY, width: picture.width, height: picture.height)
    }
}

/// The wait's mail box: clicks, a hidden stream, time up or cancellation all wake it.
@MainActor private final class TeachRun {
    enum Event: Sendable {
        case click(CGPoint)
        case hidden
        case timeout(Int)
        case cancelled
    }

    var order: TeachOrder
    let notes: [PlacedNote]
    var ended = false
    var generation = 0
    private var pending: [Event] = []
    private var waiter: CheckedContinuation<Event, Never>?

    init(notes: [PlacedNote]) {
        self.notes = notes
        self.order = TeachOrder(numbers: notes.map(\.number))
    }

    func send(_ event: Event) {
        guard !ended else { return }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: event)
        } else {
            pending.append(event)
        }
    }

    func next() async -> Event {
        if !pending.isEmpty { return pending.removeFirst() }
        return await withCheckedContinuation { waiter = $0 }
    }
}

// MARK: - The notes drawn over the picture

@MainActor final class TeachNotesView {
    private struct NoteLayers {
        let container: CALayer
        let outline: CAShapeLayer
        let arrow: CAShapeLayer
        let card: CALayer
        let numberText: CATextLayer
        let tick: CAShapeLayer
    }

    private var notes: [PlacedNote] = []
    private var order = TeachOrder(numbers: [])
    private var root: CALayer?
    private var holder: CALayer?
    private var size: CGSize = .zero
    private var scale: CGFloat = 2
    private var still = false
    private var built = false
    private var layers: [Int: NoteLayers] = [:]
    private var tickTasks: [Int: Task<Void, Never>] = [:]
    private var announced: Int?

    func prepare(notes: [PlacedNote], order: TeachOrder) {
        self.notes = notes
        self.order = order
        announced = nil
    }

    /// Points of the picture to AppKit's coordinates of the overlay (y up from the bottom left).
    private func appKit(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private func appKit(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x, y: size.height - point.y)
    }

    // MARK: Showing and hiding

    func stageChanged(root: CALayer, size: CGSize, scale: CGFloat, still: Bool) {
        guard size.width > 1, size.height > 1 else { return }
        if built, self.root === root, self.size == size { return }
        build(root: root, size: size, scale: scale, still: still)
    }

    private func build(root: CALayer, size: CGSize, scale: CGFloat, still: Bool) {
        removeLayers()
        self.root = root
        self.size = size
        self.scale = scale
        self.still = still
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let holder = CALayer()
        holder.bounds = CGRect(origin: .zero, size: size)
        holder.anchorPoint = .zero
        holder.position = .zero
        holder.contentsScale = scale
        TeachSilent.run { root.addSublayer(holder) }
        self.holder = holder
        let placements = TeachNotes.place(notes: notes, in: size)
        let current = order.current
        var visible = 0
        for (index, note) in notes.enumerated() where !order.passed.contains(note.number) {
            let layout = placements[index]
            let color = TeachPalette.color(note.number)
            let metrics = TeachLayout.metrics(words: note.words, in: size)
            let bright = note.number == current
            let fade = bright ? 1.0 : 0.55

            let container = CALayer()
            container.bounds = CGRect(origin: .zero, size: size)
            container.anchorPoint = .zero
            container.position = .zero
            container.opacity = Float(fade)
            container.contentsScale = scale

            let box = appKit(TeachLayout.normalizedBox(note, in: size), in: size)
            let outline = CAShapeLayer()
            outline.bounds = CGRect(origin: .zero, size: size)
            outline.anchorPoint = .zero
            outline.position = .zero
            outline.path = CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)
            outline.fillColor = color.cg(0.08)
            outline.strokeColor = color.cg(1)
            outline.lineWidth = contrast ? 5 : 3.2
            outline.lineJoin = .round
            outline.shadowColor = color.cg(1)
            outline.shadowRadius = 7
            outline.shadowOpacity = 0.55
            outline.shadowOffset = .zero
            outline.contentsScale = scale
            container.addSublayer(outline)

            let arrow = CAShapeLayer()
            arrow.bounds = CGRect(origin: .zero, size: size)
            arrow.anchorPoint = .zero
            arrow.position = .zero
            arrow.path = arrowPath(from: appKit(layout.arrow.from, in: size), to: appKit(layout.arrow.to, in: size), thick: contrast)
            arrow.fillColor = color.cg(1)
            arrow.strokeColor = color.cg(1)
            arrow.lineWidth = contrast ? 4.4 : 2.9
            arrow.lineCap = .round
            arrow.lineJoin = .round
            arrow.shadowColor = color.cg(1)
            arrow.shadowRadius = 5
            arrow.shadowOpacity = 0.6
            arrow.shadowOffset = .zero
            arrow.contentsScale = scale
            container.addSublayer(arrow)

            let cardRect = appKit(layout.card, in: size)
            let card = CALayer()
            card.bounds = CGRect(origin: .zero, size: cardRect.size)
            card.anchorPoint = .zero
            card.position = CGPoint(x: cardRect.minX, y: cardRect.minY)
            card.cornerRadius = min(10, metrics.size.height * 0.3)
            card.backgroundColor = CGColor(srgbRed: 0.055, green: 0.065, blue: 0.085, alpha: solid ? 1 : 0.9)
            card.borderColor = color.cg(1)
            card.borderWidth = contrast ? 2.4 : 1.2
            card.shadowColor = CGColor(gray: 0, alpha: 1)
            card.shadowOpacity = 0.35
            card.shadowRadius = 6
            card.shadowOffset = CGSize(width: 0, height: -2)
            card.contentsScale = scale
            container.addSublayer(card)

            let d = metrics.circle
            let circle = CALayer()
            circle.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            circle.position = CGPoint(x: metrics.padding + d / 2, y: metrics.size.height / 2)
            circle.cornerRadius = d / 2
            circle.backgroundColor = color.cg(1)
            circle.contentsScale = scale
            card.addSublayer(circle)

            let dark = CGColor(srgbRed: 0.03, green: 0.05, blue: 0.08, alpha: 1)
            let numberFont = NSFont.systemFont(ofSize: (d * 0.58).rounded(), weight: .heavy)
            let number = CATextLayer()
            number.string = "\(note.number)"
            number.font = numberFont
            number.fontSize = numberFont.pointSize
            number.foregroundColor = dark
            number.alignmentMode = .center
            number.isWrapped = false
            number.contentsScale = scale
            number.bounds = CGRect(x: 0, y: 0, width: d, height: ceil(numberFont.ascender - numberFont.descender + numberFont.leading))
            number.position = circle.position
            card.addSublayer(number)

            let font = NSFont.systemFont(ofSize: metrics.fontSize, weight: .semibold)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let words = CATextLayer()
            words.string = NSAttributedString(string: note.words, attributes: [
                .font: font,
                .foregroundColor: NSColor(white: 0.97, alpha: 1),
                .paragraphStyle: paragraph,
            ])
            words.isWrapped = false
            words.alignmentMode = .left
            words.contentsScale = scale
            words.bounds = CGRect(x: 0, y: 0, width: metrics.textWidth, height: metrics.line)
            words.position = CGPoint(x: metrics.padding + d + metrics.gap + metrics.textWidth / 2, y: metrics.size.height / 2)
            card.addSublayer(words)

            let tick = CAShapeLayer()
            tick.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            tick.anchorPoint = .zero
            tick.position = CGPoint(x: metrics.padding, y: metrics.size.height / 2 - d / 2)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: d * 0.26, y: d * 0.50))
            path.addLine(to: CGPoint(x: d * 0.44, y: d * 0.32))
            path.addLine(to: CGPoint(x: d * 0.78, y: d * 0.72))
            tick.path = path
            tick.fillColor = nil
            tick.strokeColor = dark
            tick.lineWidth = max(2, d * 0.13)
            tick.lineCap = .round
            tick.lineJoin = .round
            tick.isHidden = true
            tick.contentsScale = scale
            card.addSublayer(tick)

            TeachSilent.run { holder.addSublayer(container) }
            layers[note.number] = NoteLayers(container: container, outline: outline, arrow: arrow, card: card, numberText: number, tick: tick)

            // A short fade with a slight move, one after the other.
            let base = container.convertTime(CACurrentMediaTime(), from: nil)
            let delay = Double(visible) * 0.05
            visible += 1
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0.0
            appear.toValue = Float(fade)
            appear.duration = 0.2
            appear.beginTime = base + delay
            appear.fillMode = .backwards
            appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
            container.add(appear, forKey: "appear")
            if !still {
                let away = CGPoint(x: cardRect.midX - box.midX, y: -(cardRect.midY - box.midY))
                let length = hypot(away.x, away.y)
                let shift = length > 0.5 ? CGPoint(x: away.x / length * 6, y: away.y / length * 6) : CGPoint(x: 0, y: 6)
                let move = CABasicAnimation(keyPath: "transform.translation")
                move.fromValue = NSValue(point: shift)
                move.toValue = NSValue(point: .zero)
                move.duration = 0.2
                move.beginTime = base + delay
                move.fillMode = .backwards
                move.timingFunction = CAMediaTimingFunction(name: .easeOut)
                container.add(move, forKey: "appearMove")
            }
            if bright, !still {
                outline.add(pulseAnimation(), forKey: "pulse")
            }
        }
        built = true
        if let current { announce(current) }
    }

    private func arrowPath(from: CGPoint, to: CGPoint, thick: Bool) -> CGPath {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = hypot(dx, dy)
        let path = CGMutablePath()
        guard length > 0.5 else { return path }
        let ux = dx / length, uy = dy / length
        let head = thick ? 13.0 : 10.0
        let half = thick ? 7.0 : 5.2
        let neck = min(length, head * 0.75)
        path.move(to: from)
        path.addLine(to: CGPoint(x: to.x - ux * neck, y: to.y - uy * neck))
        let base = CGPoint(x: to.x - ux * head, y: to.y - uy * head)
        path.move(to: to)
        path.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
        path.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
        path.closeSubpath()
        return path
    }

    private func pulseAnimation() -> CABasicAnimation {
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.55
        pulse.toValue = 1.0
        pulse.duration = 1.15
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return pulse
    }

    // MARK: Clicks

    /// One note was clicked: it shows a tick for 0.4 s, then goes away and the next one becomes bright.
    func clicked(_ number: Int, order: TeachOrder) {
        self.order = order
        for skipped in order.passed where skipped != number {
            tickTasks.removeValue(forKey: skipped)?.cancel()
            if let item = layers.removeValue(forKey: skipped) {
                TeachSilent.run { item.container.removeFromSuperlayer() }
            }
        }
        guard let item = layers[number] else { return }
        TeachSilent.run {
            item.tick.isHidden = false
            item.numberText.opacity = 0
            item.outline.removeAnimation(forKey: "pulse")
        }
        tickTasks[number]?.cancel()
        let root = self.root
        tickTasks[number] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.root === root else { return }
            self.finishTick(number)
        }
    }

    private func finishTick(_ number: Int) {
        tickTasks.removeValue(forKey: number)
        if let item = layers.removeValue(forKey: number) {
            TeachSilent.run { item.container.removeFromSuperlayer() }
        }
        applyCurrent()
    }

    private func applyCurrent() {
        let current = order.current
        for (number, item) in layers {
            let bright = number == current
            TeachSilent.run {
                item.container.opacity = bright ? 1 : 0.55
                if bright, !still {
                    if item.outline.animation(forKey: "pulse") == nil {
                        item.outline.add(pulseAnimation(), forKey: "pulse")
                    }
                } else {
                    item.outline.removeAnimation(forKey: "pulse")
                }
            }
        }
        if let current { announce(current) }
    }

    private func announce(_ number: Int) {
        guard let note = notes.first(where: { $0.number == number }), announced != number else { return }
        announced = number
        let text = "Step \(number) of \(notes.count): \(note.words)"
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text])
    }

    // MARK: Taking the layers away

    /// The stage went away: drop the layers that lived in it.
    func layersGone() {
        removeLayers()
    }

    private func removeLayers() {
        for task in tickTasks.values { task.cancel() }
        tickTasks.removeAll()
        for item in layers.values {
            TeachSilent.run { item.container.removeFromSuperlayer() }
        }
        layers.removeAll()
        if let holder { TeachSilent.run { holder.removeFromSuperlayer() } }
        holder = nil
        root = nil
        built = false
    }
}

/// Layer changes with no implicit animations; every animation is added on purpose.
@MainActor enum TeachSilent {
    static func run(_ body: @MainActor () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

extension TeachNotes {
    typealias Placement = (card: CGRect, arrow: (from: CGPoint, to: CGPoint))

    /// Where each note's card and arrow go, in points from the picture's top left, y down.
    nonisolated static func place(notes: [PlacedNote], in size: CGSize) -> [Placement] {
        guard size.width > 1, size.height > 1 else {
            return notes.map { _ in (card: .zero, arrow: (from: .zero, to: .zero)) }
        }
        let board = CGRect(origin: .zero, size: size)
        let safe = min(TeachLayout.edge, size.width / 4, size.height / 4)
        let inside = board.insetBy(dx: safe, dy: safe)
        let boxes = notes.map { TeachLayout.normalizedBox($0, in: size) }
        var placed: [CGRect] = []
        var result: [Placement] = []
        for (index, note) in notes.enumerated() {
            let target = boxes[index]
            let wanted = TeachLayout.metrics(words: note.words, in: size).size
            let fit = CGSize(width: min(wanted.width, inside.width), height: min(wanted.height, inside.height))
            var bestRect = TeachLayout.clamp(CGRect(x: target.midX - fit.width / 2, y: target.midY - fit.height / 2,
                                                    width: fit.width, height: fit.height), into: inside)
            var bestScore: TeachLayout.Score?
            for candidate in TeachLayout.candidates(size: fit, target: target) {
                let card = TeachLayout.clamp(candidate.rect, into: inside)
                let score = TeachLayout.score(card: card, target: target, boxes: boxes, placed: placed, direction: candidate.direction)
                if let answer = bestScore, !(score < answer) { continue }
                bestScore = score
                bestRect = card
            }
            let arrow = TeachLayout.arrowPoints(card: bestRect, box: target)
            placed.append(bestRect)
            result.append((card: bestRect, arrow: arrow))
        }
        return result
    }
}
