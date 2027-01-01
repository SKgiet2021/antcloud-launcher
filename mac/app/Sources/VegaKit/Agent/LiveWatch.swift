import CoreGraphics
import Foundation

/// One full look of the screen, ready to go to the voice silently: the numbered picture and its list.
public struct LiveLook: Sendable, Equatable {
    /// The numbered picture of the whole screen now.
    public let jpeg: Data
    /// The numbered list for that picture.
    public let list: String
    /// A small window in front asks something or offers harmless buttons.
    public let dialog: Bool
    /// The title of the window in front, when the PC says.
    public let window: String
    /// The words read off the picture, for a watch wish.
    public let words: [String]
    /// A password, code or card field is on the screen: the picture must not go out.
    public let secret: Bool

    public init(jpeg: Data, list: String, dialog: Bool = false, window: String = "", words: [String] = [], secret: Bool = false) {
        self.jpeg = jpeg
        self.list = list
        self.dialog = dialog
        self.window = window
        self.words = words
        self.secret = secret
    }
}

public extension AgentView {
    /// A small grey copy of the clean picture this view was read from.
    var liveGrey: [UInt8]? { source.flatMap(LiveWatchCore.grey) }
}

/// What the app gives the live watcher: small peeks of the newest stream picture, full looks, and how to end a wait.
public struct LiveSources {
    /// A small grey peek of the newest stream picture with its age, or nil when there is none.
    public var peek: @MainActor () async -> LiveWatchCore.Sample?
    /// One full look: the numbered picture and its list, taken without the voice asking.
    public var look: @MainActor () async -> LiveLook?
    /// The stream window is on the screen right now.
    public var visible: @MainActor () -> Bool
    /// Ends a running act "wait" at once, so that its answer brings a fresh look.
    public var wakeWait: @MainActor () -> Void
    /// A small grey copy of the screen in the newest numbered picture, to know whether it changed since.
    public var shown: @MainActor () -> [UInt8]?

    public init(
        peek: @escaping @MainActor () async -> LiveWatchCore.Sample?,
        look: @escaping @MainActor () async -> LiveLook?,
        visible: @escaping @MainActor () -> Bool,
        wakeWait: @escaping @MainActor () -> Void = {},
        shown: @escaping @MainActor () -> [UInt8]? = { nil }
    ) {
        self.shown = shown
        self.peek = peek
        self.look = look
        self.visible = visible
        self.wakeWait = wakeWait
    }
}

/// The pure part of live watching: it decides from small grey peeks alone what changed clearly and then stood still.
/// It never reads text and never talks to anything.
public struct LiveWatchCore: Sendable {
    public struct Sample: Sendable, Equatable {
        /// A small grey copy of the screen, `width` by `height` bytes.
        public var grey: [UInt8]
        /// How old the stream's picture was when it was peeked.
        public var age: Duration
        public init(grey: [UInt8], age: Duration = .zero) {
            self.grey = grey
            self.age = age
        }
    }

    public enum Kind: Sendable, Equatable {
        /// A large changed block that then stood still: a new window, dialog or menu area.
        case window
        /// Long movement, then still: a page that finished loading.
        case loaded
        /// The screen changed clearly and then stood still.
        case changed
    }

    public struct Change: Sendable, Equatable {
        public let kind: Kind
        /// Where the change is, 0 to 1 across and down the picture.
        public let area: CGRect
        public init(kind: Kind, area: CGRect) { self.kind = kind; self.area = area }
    }

    public enum Decision: Sendable, Equatable {
        case none
        /// Most of the screen is lively (a film, a game): watching rests and tells nobody.
        case rest
        /// Something changed clearly and stood still: take one full look and send it.
        case matters(Change)
    }

    /// The size of the grey peeks, the same as AgentPeek, in 16 to 9.
    public static let width = 480
    public static let height = 270
    static let blockSide = 15
    static let cols = width / blockSide
    static let rows = height / blockSide
    static let blocks = cols * rows

    /// How long the screen must stand still after a clear change before it matters.
    public static let stillTime: Duration = .milliseconds(600)
    /// How long a lively area must be still before changes there count again.
    public static let livelyStillTime: Duration = .seconds(3)
    /// Movement that goes on this long in one area makes it lively.
    public static let livelyAfter: Duration = .milliseconds(800)
    /// Long movement before stillness makes it a page that finished loading.
    public static let loadedAfter: Duration = .milliseconds(800)
    /// A picture older than this is no look at the screen now.
    public static let maxAge: Duration = .seconds(2)
    /// While the screen moved this recently, peeks come fast.
    public static let movedWindow: Duration = .seconds(10)
    public static let fastPeek: Duration = .milliseconds(250)
    public static let calmPeek: Duration = .seconds(1)

    static let noise = 22
    static let movingShare = 0.6
    /// Surviving changed cells in one block before the block counts as changed.
    static let blockMinCells = 8
    /// A changed area of at least this share that stands still looks like a new window, dialog or menu.
    static let windowShare = 0.04
    /// A change over more than this share is the whole screen, not a window on it.
    static let wholeShare = 0.85
    /// A changed area this filled in its box is one block, not scattered pieces.
    static let compactShare = 0.35

    private var previous: [UInt8]?
    private var known: [UInt8]?
    private var settled: [UInt8]?
    private var lastChangeAt: [ContinuousClock.Instant?] = Array(repeating: nil, count: LiveWatchCore.blocks)
    private var streakStart: [ContinuousClock.Instant?] = Array(repeating: nil, count: LiveWatchCore.blocks)
    private var wasChanging: [Bool] = Array(repeating: false, count: LiveWatchCore.blocks)
    private var lively: [Bool] = Array(repeating: false, count: LiveWatchCore.blocks)
    private var livelyStillSince: [ContinuousClock.Instant?] = Array(repeating: nil, count: LiveWatchCore.blocks)
    private var movedAt: ContinuousClock.Instant?
    private var movingSince: ContinuousClock.Instant?
    private var lastMoveAt: ContinuousClock.Instant?
    private var changingLastPeek = false
    private var lastSeenAt: ContinuousClock.Instant?

    public init() {}

    /// A small grey copy of a screen picture, for comparing without reading any text.
    public static func grey(of image: CGImage) -> [UInt8]? {
        let w = width, h = height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? pixels : nil
    }

    /// The screen she already has: the last picture sent to her by anyone (answer, speech or live picture).
    public mutating func knows(_ grey: [UInt8]?) {
        guard let grey, grey.count == Self.width * Self.height else { return }
        known = grey
        // An answer may show a window that opened and closed between peeks.
        settled = grey
    }

    /// Whether the newest peek shows clearly something else than `grey`, leaving out places that always move.
    public func differs(from grey: [UInt8]) -> Bool {
        guard let previous, grey.count == previous.count else { return false }
        let changed = Self.changedBlocks(grey, previous)
        return (0..<Self.blocks).count(where: { changed[$0] && !lively[$0] }) >= 3
    }

    func needsPicture(_ sample: Sample) -> Bool {
        guard let known else { return true }
        return Self.changedBlocks(known, sample.grey).contains(true)
    }

    /// Forgets the movement of this talk's peeks. What she knows stays.
    public mutating func reset() {
        previous = nil
        settled = nil
        lastChangeAt = Array(repeating: nil, count: Self.blocks)
        streakStart = Array(repeating: nil, count: Self.blocks)
        wasChanging = Array(repeating: false, count: Self.blocks)
        lively = Array(repeating: false, count: Self.blocks)
        livelyStillSince = Array(repeating: nil, count: Self.blocks)
        movedAt = nil
        movingSince = nil
        lastMoveAt = nil
        changingLastPeek = false
        lastSeenAt = nil
    }

    /// The wait until the next peek: fast while the screen has moved in the last ten seconds, calm otherwise.
    public var peekInterval: Duration {
        if let moved = movedAt, let seen = lastSeenAt, seen - moved <= Self.movedWindow { return Self.fastPeek }
        return Self.calmPeek
    }

    /// Whether most of the screen is lively right now.
    public var resting: Bool {
        Double(lively.count(where: { $0 })) / Double(Self.blocks) >= Self.movingShare
    }

    public mutating func see(_ sample: Sample, at time: ContinuousClock.Instant) -> Decision {
        guard sample.grey.count == Self.width * Self.height, sample.age <= Self.maxAge else { return .none }
        let grey = sample.grey
        lastSeenAt = time
        guard let prev = previous else {
            previous = grey
            if settled == nil { settled = grey }
            return .none
        }
        previous = grey

        let changed = Self.changedBlocks(prev, grey)
        var anyChange = false
        for b in 0..<Self.blocks {
            if changed[b] {
                anyChange = true
                lastChangeAt[b] = time
                if !wasChanging[b] { streakStart[b] = time }
                wasChanging[b] = true
                if lively[b] {
                    livelyStillSince[b] = nil
                } else if let start = streakStart[b], time - start >= Self.livelyAfter {
                    lively[b] = true
                    livelyStillSince[b] = nil
                }
            } else {
                wasChanging[b] = false
                streakStart[b] = nil
                if lively[b] {
                    if let since = livelyStillSince[b] {
                        if time - since >= Self.livelyStillTime {
                            lively[b] = false
                            livelyStillSince[b] = nil
                        }
                    } else {
                        livelyStillSince[b] = time
                    }
                }
            }
        }

        if anyChange {
            movedAt = time
            if !changingLastPeek { movingSince = time }
            lastMoveAt = time
            changingLastPeek = true
        } else {
            changingLastPeek = false
        }

        if resting { return .rest }

        // What differs from the screen she already has, and from the screen we already decided about.
        var diff: [Bool]
        if let known {
            diff = Self.changedBlocks(known, grey)
            if let settled {
                let sinceSettled = Self.changedBlocks(settled, grey)
                for b in 0..<Self.blocks where !sinceSettled[b] { diff[b] = false }
            }
        } else if let settled {
            diff = Self.changedBlocks(settled, grey)
        } else {
            diff = Array(repeating: false, count: Self.blocks)
        }

        var count = 0
        var minX = Self.cols, maxX = -1, minY = Self.rows, maxY = -1
        for b in 0..<Self.blocks where diff[b] && !lively[b] {
            // A block that changed within the still time has not stood still yet.
            if let at = lastChangeAt[b], time - at < Self.stillTime { continue }
            count += 1
            let c = b % Self.cols, r = b / Self.cols
            if c < minX { minX = c }
            if c > maxX { maxX = c }
            if r < minY { minY = r }
            if r > maxY { maxY = r }
        }
        guard count > 0 else { return .none }

        let share = Double(count) / Double(Self.blocks)
        let boxBlocks = (maxX - minX + 1) * (maxY - minY + 1)
        let compact = Double(count) / Double(max(1, boxBlocks)) >= Self.compactShare
        let episode = movingSince.flatMap { start in lastMoveAt.map { $0 - start } } ?? .zero
        let kind: Kind
        if episode >= Self.loadedAfter {
            kind = .loaded
        } else if share >= Self.windowShare, share <= Self.wholeShare, compact {
            kind = .window
        } else {
            kind = .changed
        }
        let cell = CGFloat(Self.blockSide)
        let area = CGRect(x: CGFloat(minX) * cell / CGFloat(Self.width),
                          y: CGFloat(minY) * cell / CGFloat(Self.height),
                          width: CGFloat(maxX - minX + 1) * cell / CGFloat(Self.width),
                          height: CGFloat(maxY - minY + 1) * cell / CGFloat(Self.height))
        settled = grey
        movingSince = nil
        lastMoveAt = nil
        return .matters(Change(kind: kind, area: area))
    }

    // MARK: Comparing peeks

    /// Which blocks differ clearly between two peeks, without the clock, a caret, the pointer or tiny noise.
    static func changedBlocks(_ a: [UInt8], _ b: [UInt8]) -> [Bool] {
        var out = [Bool](repeating: false, count: blocks)
        let w = width, h = height, n = w * h
        guard a.count == n, b.count == n else { return out }
        var mask = [UInt8](repeating: 0, count: n)
        var raw = 0
        let clockX = Int(CGFloat(w) * 0.85), clockY = Int(CGFloat(h) * 0.94)
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                mask.withUnsafeMutableBufferPointer { pm in
                    let p = pa.baseAddress!, q = pb.baseAddress!, m = pm.baseAddress!
                    var y = 0
                    while y < h {
                        let row = y * w
                        let limit = y < clockY ? w : clockX
                        var x = 0
                        while x < limit {
                            let d = Int(p[row + x]) - Int(q[row + x])
                            if d > noise || d < -noise { m[row + x] = 1; raw += 1 }
                            x += 1
                        }
                        y += 1
                    }
                }
            }
        }
        guard raw > 0 else { return out }
        if Double(raw) / Double(n) >= movingShare {
            return [Bool](repeating: true, count: blocks)
        }

        // Drop carets, the pointer and stray single cells: they are no change of the screen.
        var stack: [Int32] = []
        stack.reserveCapacity(256)
        var group: [Int32] = []
        group.reserveCapacity(256)
        var counts = [Int](repeating: 0, count: blocks)
        mask.withUnsafeMutableBufferPointer { pm in
            let m = pm.baseAddress!
            var start = 0
            while start < n {
                if m[start] == 1 {
                    m[start] = 2
                    group.removeAll(keepingCapacity: true)
                    stack.removeAll(keepingCapacity: true)
                    stack.append(Int32(start))
                    var minX = w, maxX = -1, minY = h, maxY = -1
                    while let raw1 = stack.popLast() {
                        let i = Int(raw1)
                        let y = i / w, x = i - y * w
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                        group.append(raw1)
                        var ny = y - 1
                        while ny <= y + 1 {
                            if ny >= 0, ny < h {
                                let row = ny * w
                                var nx = x - 1
                                while nx <= x + 1 {
                                    if nx >= 0, nx < w, nx != x || ny != y {
                                        let next = row + nx
                                        if m[next] == 1 {
                                            m[next] = 2
                                            stack.append(Int32(next))
                                        }
                                    }
                                    nx += 1
                                }
                            }
                            ny += 1
                        }
                    }
                    let bw = maxX - minX + 1, bh = maxY - minY + 1
                    let area = group.count
                    let tiny = area <= 2
                    let caret = bw <= 2 && bh >= 2 && bh <= 10 && area <= 20 && bh >= bw
                    let pointer = bw >= 2 && bh >= 2 && bw <= 6 && bh <= 8 && area <= 40 && bh * 3 >= bw * 4
                    if tiny || caret || pointer {
                        for i in group { m[Int(i)] = 0 }
                    } else {
                        for raw1 in group {
                            let i = Int(raw1)
                            let y = i / w, x = i - y * w
                            counts[(y / blockSide) * cols + (x / blockSide)] += 1
                        }
                    }
                }
                start += 1
            }
        }
        for b in 0..<blocks where counts[b] >= blockMinCells { out[b] = true }
        return out
    }
}

/// Whether words read off the screen show that a watch wish came true. The same reading as Watcher uses.
public enum WatchWords {
    public static func meets(_ wish: WatchWish, words: [String]) -> Bool {
        guard !wish.gone else { return false }
        return contains(tokens(wish.words), in: words)
    }

    public static func tokens(_ text: String) -> [String] {
        let folded = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        var out: [String] = [], current = ""
        let characters = Array(folded)
        for (index, character) in characters.enumerated() {
            if character == "'" || character == "’" || character == "‘" || character == "`" { continue }
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if character == "." || character == ",",
                      !current.isEmpty, current.allSatisfy(\.isNumber),
                      index + 1 < characters.count, characters[index + 1].isNumber {
                current.append(character)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    public static func contains(_ wanted: [String], in lines: [String]) -> Bool {
        guard !wanted.isEmpty else { return false }
        let seen = lines.flatMap(tokens)
        guard seen.count >= wanted.count else { return false }
        for start in 0...(seen.count - wanted.count) {
            var all = true
            for offset in wanted.indices where !sameWord(wanted[offset], seen[start + offset]) {
                all = false
                break
            }
            if all { return true }
        }
        return false
    }

    static func sameWord(_ wanted: String, _ seen: String) -> Bool {
        if wanted == seen { return true }
        if wanted.contains(where: \.isNumber) || seen.contains(where: \.isNumber) { return false }
        guard wanted.count >= 5, abs(wanted.count - seen.count) <= 1 else { return false }
        return editDistance(wanted, seen) <= 1
    }

    static func editDistance(_ left: String, _ right: String) -> Int {
        let a = Array(left), b = Array(right)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost))
            }
            previous = current
        }
        return previous[b.count]
    }
}

/// What the talk tells the watcher about itself, so that it never looks or sends at the wrong time.
public struct LiveWatchGates: Sendable, Equatable {
    /// The talk is listening and the stream window is on the screen.
    public var talkOpen: Bool
    /// Neither the owner nor Vega is speaking.
    public var quiet: Bool
    public var muted: Bool
    /// The owner's turn on the PC, or a secret field on the screen.
    public var ownerTurn: Bool
    /// An approval or a question waits for the owner.
    public var approvalOpen: Bool
    /// A tool call waits for its answer, or she is still answering the one she just got.
    public var answerOpen: Bool
    /// How long ago her own step ran, nil when none ran yet.
    public var sinceStep: Duration?

    public init(talkOpen: Bool = true, quiet: Bool = true, muted: Bool = false, ownerTurn: Bool = false,
                approvalOpen: Bool = false, answerOpen: Bool = false, sinceStep: Duration? = nil) {
        self.talkOpen = talkOpen; self.quiet = quiet; self.muted = muted; self.ownerTurn = ownerTurn
        self.approvalOpen = approvalOpen; self.answerOpen = answerOpen; self.sinceStep = sinceStep
    }

    /// Whether the silent screen picture may go out now: it would cut her off while she speaks, thinks over the
    /// owner's words, or a tool answer is open.
    public var allowsSilentPicture: Bool {
        guard talkOpen, quiet, !muted, !ownerTurn, !approvalOpen, !answerOpen else { return false }
        if let sinceStep, sinceStep < LiveWatch.stepQuiet { return false }
        return true
    }
}

/// What the watcher needs to know of the voice's job.
public struct LiveDeskState: Sendable, Equatable {
    /// A step runs or she waits for a tool answer: no live picture goes out now.
    public var busy: Bool
    /// An act "wait" is running: a change answers it at once.
    public var waitActive: Bool
    public init(busy: Bool = false, waitActive: Bool = false) {
        self.busy = busy; self.waitActive = waitActive
    }
}

/// How much has gone to the voice in the last minute, so that live pictures leave room for speech and answers.
public struct LiveWatchBudget: Sendable {
    public static let pictureTokens = 1_100
    public static let audioPerSecond = 32
    public static let liveGap: Duration = .seconds(2)
    public static let picturesPerMinute = 12
    public static let window: Duration = .seconds(60)
    public static let livePauseAbove = 45_000

    private struct Entry: Sendable {
        let at: ContinuousClock.Instant
        let tokens: Int
        let picture: Bool
    }

    private var entries: [Entry] = []
    private var lastLive: ContinuousClock.Instant?
    private var talkOpenedAt: ContinuousClock.Instant?

    public init() {}

    public mutating func talkOpened(at time: ContinuousClock.Instant) {
        if talkOpenedAt == nil { talkOpenedAt = time }
    }

    public mutating func talkClosed() {
        talkOpenedAt = nil
        entries.removeAll()
        lastLive = nil
    }

    private mutating func prune(at time: ContinuousClock.Instant) {
        entries.removeAll { time - $0.at >= Self.window }
        if let last = lastLive, time - last >= Self.window { lastLive = nil }
    }

    /// Counts tokens that went to the voice: pictures, lists or answers.
    public mutating func record(at time: ContinuousClock.Instant, tokens: Int, picture: Bool, live: Bool = false) {
        prune(at: time)
        entries.append(Entry(at: time, tokens: max(0, tokens), picture: picture))
        if live { lastLive = time }
    }

    /// The audio of the open microphone in the last minute: 32 tokens a second.
    public func audioTokens(at time: ContinuousClock.Instant) -> Int {
        guard let start = talkOpenedAt, time > start else { return 0 }
        let difference = time - start
        let seconds = Double(difference.components.seconds) + Double(difference.components.attoseconds) / 1e18
        return Int((min(60.0, seconds) * Double(Self.audioPerSecond)).rounded())
    }

    public mutating func tokens(at time: ContinuousClock.Instant) -> Int {
        prune(at: time)
        return entries.reduce(0) { $0 + $1.tokens } + audioTokens(at: time)
    }

    public mutating func pictures(at time: ContinuousClock.Instant) -> Int {
        prune(at: time)
        return entries.count(where: { $0.picture })
    }

    /// Whether one more live picture may go out now: two seconds after the last, within twelve pictures a minute
    /// together with speech and answer pictures, and only while the last minute stays at or under 45,000 tokens.
    public mutating func allowLive(at time: ContinuousClock.Instant) -> Bool {
        prune(at: time)
        if let last = lastLive, time - last < Self.liveGap { return false }
        if pictures(at: time) >= Self.picturesPerMinute { return false }
        if tokens(at: time) > Self.livePauseAbove { return false }
        return true
    }
}

/// Watches the stream with small grey peeks and, when something that matters changed and stood still, takes one
/// full look and sends it to the voice silently. It talks to her only when she is on a job, or meets a watch wish.
@MainActor public final class LiveWatch {
    /// How long after her own step the screen still counts as its echo.
    public nonisolated static let stepQuiet: Duration = .milliseconds(1500)
    /// At most this many words to her per job without a step of hers in between.
    public static let nudgeMost = 3

    public enum Clock {
        public typealias Now = @MainActor () -> ContinuousClock.Instant
        public typealias Sleep = @MainActor (Duration) async throws -> Void
    }

    public private(set) var core = LiveWatchCore()
    public private(set) var budget = LiveWatchBudget()
    public private(set) var pending: LiveWatchCore.Change?
    public private(set) var pendingLook: LiveLook?
    /// How many live pictures were sent in this talk.
    public private(set) var sentLive = 0
    /// How many words to her were sent in this talk.
    public private(set) var nudges = 0

    private let clock: Clock.Now
    private let sleep: Clock.Sleep
    private let gates: @MainActor () -> LiveWatchGates
    private let peek: @MainActor () async -> LiveWatchCore.Sample?
    private let look: @MainActor () async -> LiveLook?
    private let send: @MainActor (Data, String) -> Void
    private let nudge: @MainActor (String) -> Void
    private let watchNow: @MainActor ([String]) -> Bool
    private let desk: @MainActor () -> LiveDeskState
    private let wakeWait: @MainActor () -> Bool
    private let deskNudge: @MainActor (LiveLook) -> String?
    private let changedSince: @MainActor () -> Void

    /// After a look that gave nothing (a password field, the stream in use): when to try again, and how often it was.
    private var lookAgainAt: ContinuousClock.Instant?
    private var emptyLooks = 0
    public static let emptyLooksMost = 3

    private var lastGrey: [UInt8]?
    private var lookedAt: ContinuousClock.Instant?
    private var knowNextPeek = false
    private var refreshing = false
    private var prepared: (look: LiveLook, grey: [UInt8], at: ContinuousClock.Instant)?
    /// A new connection or a newer picture makes any look still on its way stale.
    private(set) var revision = 0

    public init(
        clock: @escaping Clock.Now = { .now },
        sleep: @escaping Clock.Sleep = { try await Task.sleep(for: $0) },
        gates: @escaping @MainActor () -> LiveWatchGates,
        peek: @escaping @MainActor () async -> LiveWatchCore.Sample?,
        look: @escaping @MainActor () async -> LiveLook?,
        send: @escaping @MainActor (Data, String) -> Void,
        nudge: @escaping @MainActor (String) -> Void,
        watchNow: @escaping @MainActor ([String]) -> Bool = { _ in false },
        desk: @escaping @MainActor () -> LiveDeskState = { LiveDeskState() },
        wakeWait: @escaping @MainActor () -> Bool = { false },
        deskNudge: @escaping @MainActor (LiveLook) -> String? = { _ in nil },
        changedSince: @escaping @MainActor () -> Void = {}
    ) {
        self.clock = clock
        self.sleep = sleep
        self.gates = gates
        self.peek = peek
        self.look = look
        self.send = send
        self.nudge = nudge
        self.watchNow = watchNow
        self.desk = desk
        self.wakeWait = wakeWait
        self.deskNudge = deskNudge
        self.changedSince = changedSince
    }

    /// Peeks and looks until the talk ends.
    public func run() async {
        while !Task.isCancelled {
            await tick()
            do {
                try await sleep(core.peekInterval)
            } catch {
                return
            }
        }
    }

    /// Check even a held look against the screen now.
    public func tick() async {
        guard gates().talkOpen, !refreshing else { return }
        let before = revision
        guard let sample = await peek(), revision == before, !refreshing, gates().talkOpen,
              sample.age <= LiveWatchCore.maxAge, sample.grey.count == LiveWatchCore.width * LiveWatchCore.height else { return }
        if pendingLook != nil, core.differs(from: sample.grey) || lookedAt.map({ clock() - $0 >= LiveWatchCore.maxAge }) == true {
            pendingLook = nil
        }
        lastGrey = sample.grey
        if knowNextPeek {
            core.knows(sample.grey)
            knowNextPeek = false
        }
        let decision = core.see(sample, at: clock())
        if case .matters(let change) = decision {
            pending = change
            emptyLooks = 0
            lookAgainAt = nil
        }
        if pending != nil {
            await deliver()
        }
    }

    /// Read the numbers while the owner speaks. Recheck the screen at the first pause.
    func refresh(opening: Bool, allowed: @MainActor () -> Bool, speaking: @MainActor () -> Bool,
                 shown: @MainActor () -> [UInt8]?) async -> LiveLook? {
        let before = revision
        func canLook() -> Bool {
            !Task.isCancelled && revision == before && allowed() && !desk().busy && maySendPicture()
                && budget.tokens(at: clock()) <= LiveWatchBudget.livePauseAbove
        }
        guard !refreshing, canLook() else { return nil }
        refreshing = true
        defer { if revision == before { refreshing = false } }
        let previous = prepared
        prepared = nil
        var grey: [UInt8]?
        var ready: LiveLook?
        if !opening {
            guard let sample = await peek(), sample.age <= LiveWatchCore.maxAge,
                  sample.grey.count == LiveWatchCore.width * LiveWatchCore.height,
                  canLook(), core.needsPicture(sample) else { return nil }
            grey = sample.grey
            if let previous, clock() - previous.at < LiveWatchCore.maxAge,
               !LiveWatchCore.changedBlocks(previous.grey, sample.grey).contains(true) {
                ready = previous.look
            }
        }
        let start = clock()
        if ready == nil {
            ready = await look()
            guard canLook() else { return nil }
            grey = shown() ?? grey
        }
        guard let taken = ready, !taken.secret, !taken.jpeg.isEmpty else { return nil }
        if !opening, speaking(), let grey {
            prepared = (taken, grey, start)
            return nil
        }
        pictureSent(grey)
        record(taken)
        return taken
    }

    /// A numbered picture reached her.
    public func pictureSent(_ sent: [UInt8]? = nil) {
        refreshing = false
        prepared = nil
        revision += 1
        if let sent, pending != nil, core.differs(from: sent) {
            // The screen changed after that picture was taken: she still has to get the new one.
            core.knows(sent)
            pendingLook = nil
            return
        }
        pending = nil
        pendingLook = nil
        if let grey = sent ?? lastGrey {
            core.knows(grey)
            knowNextPeek = false
        } else {
            knowNextPeek = true
        }
    }

    /// Counts what went to the voice, for the minute budget.
    public func noteTokens(_ tokens: Int, picture: Bool) {
        budget.record(at: clock(), tokens: tokens, picture: picture)
    }

    /// Whether one more picture of any kind (a speech picture) fits in the twelve a minute together with live ones.
    public func maySendPicture() -> Bool {
        budget.pictures(at: clock()) < LiveWatchBudget.picturesPerMinute
    }

    public func talkOpened() {
        budget.talkOpened(at: clock())
    }

    public func talkClosed() {
        budget.talkClosed()
        reset()
    }

    /// A reconnect starts the peeks afresh; what she knows stays.
    public func reset() {
        refreshing = false
        prepared = nil
        revision += 1
        core.reset()
        lastGrey = nil
        knowNextPeek = false
        pending = nil
        pendingLook = nil
    }

    private func record(_ taken: LiveLook) {
        sentLive += 1
        budget.record(at: clock(), tokens: LiveWatchBudget.pictureTokens + taken.list.count / 4, picture: true, live: true)
    }

    private func deliver() async {
        let now = gates()
        guard now.talkOpen, now.quiet, !now.muted, !now.ownerTurn, !now.approvalOpen else { return }
        let state = desk()
        if state.waitActive {
            // An act "wait" ends now: its own answer brings the fresh picture.
            if wakeWait() {
                pending = nil
                pendingLook = nil
            }
            return
        }
        guard !now.answerOpen else { return }
        if let since = now.sinceStep, since < Self.stepQuiet { return }
        if state.busy {
            // Her step's answer will bring its own picture. The change stays noted in case it came after that picture.
            changedSince()
            pendingLook = nil
            return
        }
        if pendingLook == nil {
            guard pending != nil else { return }
            let start = clock()
            if let again = lookAgainAt, start < again { return }
            guard budget.allowLive(at: start) else { return }
            let before = revision
            let result = await look()
            guard revision == before else { return }
            guard let taken = result, !taken.secret else {
                emptyLooks += 1
                lookAgainAt = clock() + .seconds(2 * emptyLooks)
                if emptyLooks >= Self.emptyLooksMost { pending = nil }
                return
            }
            pendingLook = taken
            lookedAt = start
        }
        guard let taken = pendingLook else { return }
        // The gates may have closed while the look ran: keep the newest look and send when quiet.
        let after = gates()
        guard after.talkOpen, after.quiet, !after.muted, !after.ownerTurn, !after.approvalOpen, !after.answerOpen else { return }
        if let since = after.sinceStep, since < Self.stepQuiet { return }
        if desk().busy {
            pendingLook = nil
            changedSince()
            return
        }
        let at = clock()
        guard budget.allowLive(at: at) else { return }
        pending = nil
        pendingLook = nil
        prepared = nil
        record(taken)
        if let grey = lastGrey {
            core.knows(grey)
        } else {
            knowNextPeek = true
        }
        send(taken.jpeg, taken.list)
        // A watch wish may be met by what this look read: then the owner is told at once instead of at the next turn.
        if watchNow(taken.words) { return }
        if let text = deskNudge(taken) {
            nudges += 1
            nudge(text)
        }
    }
}
