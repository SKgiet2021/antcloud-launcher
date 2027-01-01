import CoreGraphics
import Darwin
import Foundation
import ImageIO

/// The size of the stream behind a Vega connection.
public struct StreamLineSize: Sendable, Equatable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// One picture from the stream, already decoded from base64.
public struct StreamLinePicture: Sendable, Equatable {
    public let jpeg: Data
    public let width: Int
    public let height: Int
    /// Milliseconds since that frame arrived from the PC.
    public let age: Int

    public init(jpeg: Data, width: Int, height: Int, age: Int) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.age = age
    }
}

/// A Vega run over the stream's own local socket. No screen or accessibility
/// permission is involved: the stream process sends the picture and carries
/// out the input itself.
public actor StreamLine {
    /// Fires once when the person takes over during the run.
    public nonisolated let handEvents: AsyncStream<Void>
    /// What Vega's hands are doing, for the overlay. Fire and forget: yielding a sign never waits for anyone.
    public nonisolated let handSigns: AsyncStream<HandSign>
    private nonisolated let signContinuation: AsyncStream<HandSign>.Continuation

    private let connection: Connection
    private let timeout: TimeInterval
    private var nextId = 0
    private var active = false
    private var lastUse = ContinuousClock.now

    /// The stream ends a run after two quiet minutes, so that a lost Vega holds nothing down.
    /// While the person thinks about an answer that can pass: after half of it, begin again.
    public static let quiet: Duration = .seconds(60)
    var isFresh: Bool { active && lastUse.duration(to: .now) < Self.quiet }
    func pretendQuiet() { lastUse = .now - Self.quiet - .seconds(1) }

    /// Where a stream process with this PID listens. Same rule as the C#
    /// launcher: TMPDIR when set (as .NET and Qt read it), otherwise the
    /// system temporary directory.
    public nonisolated static func socketPath(pid: Int32) -> String {
        let environment = ProcessInfo.processInfo.environment["TMPDIR"]
        let base = environment.flatMap { $0.isEmpty ? nil : $0 } ?? NSTemporaryDirectory()
        let directory = base.hasSuffix("/") ? base : base + "/"
        return directory + "antcloud-ipc-\(pid)"
    }

    public init(pid: Int32, timeout: TimeInterval = 10) throws {
        try self.init(socket: Self.socketPath(pid: pid), peer: pid, timeout: timeout)
    }

    /// path: the socket to connect to; peer: the process that must be on the other end.
    /// Tests give their own path, so they never share the one the app's stream listens on.
    init(socket path: String, peer: Int32, timeout: TimeInterval = 10) throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.handEvents = stream
        // Newest wins: a slow overlay skips signs rather than holding back the commands or growing without end.
        let (signs, signContinuation) = AsyncStream<HandSign>.makeStream(bufferingPolicy: .bufferingNewest(128))
        self.handSigns = signs
        self.signContinuation = signContinuation
        self.timeout = timeout
        self.connection = try Connection(path: path, peer: peer, handContinuation: continuation)
    }

    deinit {
        signContinuation.finish()
        connection.close()
    }

    /// Tells the overlay what is about to go out to the stream. Synchronous and non-blocking.
    nonisolated func sign(_ event: HandSign) {
        signContinuation.yield(event)
    }

    /// True from a successful begin() until end() or closing.
    public var isActive: Bool { active }

    public func begin() async throws -> StreamLineSize {
        let reply = try ok(try await send("vega.begin"))
        active = true
        return StreamLineSize(width: reply.width ?? 0, height: reply.height ?? 0)
    }

    /// Runs in its own task: a cancelled run must still reach the stream, which then lets go of everything.
    public func end() async throws {
        defer { active = false }
        sign(.rest)
        _ = try await Task { try ok(try await send("vega.end")) }.value
    }

    public func look(maxWidth: Int = 1920, quality: Double = 0.9) async throws -> StreamLinePicture {
        let reply = try ok(try await send("vega.look", ["maxWidth": maxWidth, "quality": quality]))
        guard let jpeg = reply.jpeg else { throw PilotError.pc("The stream sent no picture.") }
        return StreamLinePicture(jpeg: jpeg, width: reply.width ?? 0, height: reply.height ?? 0, age: reply.age ?? 0)
    }

    public func move(x: Double, y: Double) async throws {
        _ = try ok(try await send("vega.move", ["x": x, "y": y]))
    }

    public func button(_ button: MouseButton, down: Bool) async throws {
        let reply = try await send("vega.button", ["button": button.rawValue, "down": down])
        if !reply.ok, button == .back || button == .forward, Self.older(reply.error) {
            throw PilotError.cant(Self.newer)
        }
        _ = try ok(reply)
    }

    /// amount is in 1/120 notches, positive is up.
    public func scroll(amount: Int) async throws {
        _ = try ok(try await send("vega.scroll", ["amount": amount]))
    }

    /// amount is in 1/120 notches, positive is right.
    public func hscroll(amount: Int) async throws {
        let reply = try await send("vega.hscroll", ["amount": amount])
        if !reply.ok, Self.older(reply.error) { throw PilotError.cant(Self.newer) }
        _ = try ok(reply)
    }

    /// Moves the pointer relative to where it is: dx and dy in pixels of the PC's mouse.
    public func turn(dx: Int, dy: Int) async throws {
        let reply = try await send("vega.turn", ["dx": dx, "dy": dy])
        if !reply.ok, Self.older(reply.error) { throw PilotError.cant(Self.newer) }
        _ = try ok(reply)
    }

    /// What a stream app from before these commands answers.
    private static func older(_ error: String?) -> Bool {
        guard let error else { return false }
        let lower = error.lowercased()
        return lower.contains("unknown command") || lower.contains("button must be")
    }
    static let newer = "Your PC needs a newer stream app for this. Update Antcloud and try again."

    public func key(vk: Int, down: Bool) async throws {
        _ = try ok(try await send("vega.key", ["vk": vk, "down": down]))
    }

    public func text(_ text: String) async throws {
        _ = try ok(try await send("vega.text", ["text": text]))
    }

    public func close() {
        active = false
        sign(.rest)
        signContinuation.finish()
        connection.close()
    }

    private func send(_ command: String, _ fields: [String: Any] = [:]) async throws -> Reply {
        try Task.checkCancellation()
        nextId += 1
        let id = "vega-\(nextId)"
        var body = fields
        body["cmd"] = command
        body["id"] = id
        let data = try JSONSerialization.data(withJSONObject: body, options: [])
        var line = data
        line.append(0x0A)
        do {
            let reply = try await connection.request(id: id, line: line, timeout: timeout)
            // The stream may have ended the run by itself. After any refusal the next step begins again.
            if reply.ok { lastUse = .now } else { active = false }
            return reply
        } catch {
            active = false
            throw error
        }
    }

    private func ok(_ reply: Reply) throws -> Reply {
        guard reply.ok else { throw PilotError.pc(reply.error ?? "The stream refused the request.") }
        return reply
    }
}

// MARK: - The wire

struct Reply: Sendable {
    let ok: Bool
    let error: String?
    let width: Int?
    let height: Int?
    let age: Int?
    let jpeg: Data?

    init(json: [String: Any]) {
        if let value = json["ok"] as? Bool {
            ok = value
        } else if let value = json["ok"] as? NSNumber {
            ok = value.boolValue
        } else {
            ok = false
        }
        error = json["error"] as? String
        width = Self.integer(json["width"])
        height = Self.integer(json["height"])
        age = Self.integer(json["age"])
        if let encoded = json["jpeg"] as? String {
            jpeg = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)
        } else {
            jpeg = nil
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        return nil
    }
}

/// One reply waiting for its answer. Thread-safe: the reader thread finishes
/// it while the calling task may cancel it at the same moment.
private final class Pending: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Reply, Error>?
    private var result: Result<Reply, Error>?

    var isFinished: Bool { lock.withLock { result != nil } }

    func install(_ continuation: CheckedContinuation<Reply, Error>) {
        let existing: Result<Reply, Error>? = lock.withLock {
            if let result = self.result { return result }
            self.continuation = continuation
            return nil
        }
        if let existing {
            continuation.resume(with: existing)
        }
    }

    func finish(_ result: Result<Reply, Error>) {
        let waiting: CheckedContinuation<Reply, Error>? = lock.withLock {
            guard self.result == nil else { return nil }
            self.result = result
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        waiting?.resume(with: result)
    }
}

/// The Unix socket itself: blocking writes, a reader thread for pieces and
/// very long lines, matching answers by id and ignoring everything unknown.
private final class Connection: @unchecked Sendable {
    private let fd: Int32
    private let handContinuation: AsyncStream<Void>.Continuation
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var pending: [String: Pending] = [:]
    private var closed = false

    init(path: String, peer: Int32, handContinuation: AsyncStream<Void>.Continuation) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PilotError.noStream }

        // Writing to a socket whose other end went away must not end this process.
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            Darwin.close(fd)
            throw PilotError.noStream
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.connect(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            throw PilotError.noStream
        }

        // Only the stream process named in the path may be on the other end.
        var actual: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &actual, &size) == 0, actual == peer else {
            Darwin.close(fd)
            throw PilotError.pc("That socket belongs to another process.")
        }

        self.fd = fd
        self.handContinuation = handContinuation
        Thread.detachNewThread { [self] in self.readLoop() }
    }

    deinit {
        Darwin.close(fd)
    }

    func request(id: String, line: Data, timeout: TimeInterval) async throws -> Reply {
        let pending = Pending()
        let timer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(timeout))
            } catch {
                return
            }
            self?.timeout(id: id, pending: pending)
        }
        defer { timer.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.install(continuation)
                self.send(id: id, line: line, pending: pending)
            }
        } onCancel: {
            self.cancel(id: id, pending: pending)
        }
    }

    func close() {
        close(error: PilotError.noStream)
    }

    private func send(id: String, line: Data, pending item: Pending) {
        lock.lock()
        if item.isFinished {
            lock.unlock()
            return
        }
        if closed {
            lock.unlock()
            item.finish(.failure(PilotError.noStream))
            return
        }
        pending[id] = item
        lock.unlock()

        if !write(line) {
            lock.lock()
            if pending[id] === item { pending.removeValue(forKey: id) }
            lock.unlock()
            item.finish(.failure(PilotError.noStream))
            close(error: PilotError.noStream)
        }
    }

    private func write(_ data: Data) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base + sent, raw.count - sent, 0)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private func cancel(id: String, pending item: Pending) {
        lock.lock()
        if pending[id] === item { pending.removeValue(forKey: id) }
        lock.unlock()
        item.finish(.failure(CancellationError()))
    }

    private func timeout(id: String, pending item: Pending) {
        lock.lock()
        if pending[id] === item { pending.removeValue(forKey: id) }
        lock.unlock()
        item.finish(.failure(PilotError.pc("The stream did not answer in time.")))
    }

    private func close(error: any Error) {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let waiting = Array(pending.values)
        pending.removeAll()
        lock.unlock()

        for item in waiting { item.finish(.failure(error)) }
        handContinuation.finish()
        _ = Darwin.shutdown(fd, SHUT_RDWR)
    }

    private func readLoop() {
        var buffer: [UInt8] = []
        var scanFrom = 0
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.recv(fd, base, raw.count, 0)
            }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                while scanFrom < buffer.count {
                    guard let newline = buffer[scanFrom...].firstIndex(of: 0x0A) else {
                        scanFrom = buffer.count
                        break
                    }
                    let line = Data(buffer[..<newline])
                    buffer.removeFirst(newline + 1)
                    scanFrom = 0
                    handle(line: line)
                }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        close(error: PilotError.noStream)
    }

    private func handle(line: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = root["type"] as? String else {
            return
        }
        if type == "vega.hand" {
            handContinuation.yield(())
            return
        }
        guard type == "vega.reply", let id = root["id"] as? String else { return }
        lock.lock()
        let item = pending.removeValue(forKey: id)
        lock.unlock()
        item?.finish(.success(Reply(json: root)))
    }
}

// MARK: - The PC on the other end

/// Keys by their place on a US keyboard, as the stream sends them to Windows.
enum StreamKeys {
    static let enter = 0x0D

    static let modifiers: [String: Int] = [
        "ctrl": 0xA2, "alt": 0xA4, "shift": 0xA0, "win": 0x5B,
    ]

    static let named: [String: Int] = [
        "enter": 0x0D, "escape": 0x1B, "tab": 0x09, "space": 0x20, "backspace": 0x08, "delete": 0x2E, "insert": 0x2D,
        "up": 0x26, "down": 0x28, "left": 0x25, "right": 0x27, "home": 0x24, "end": 0x23,
        "pageup": 0x21, "pagedown": 0x22, "win": 0x5B, "plus": 0xBB, "minus": 0xBD,
        "f1": 0x70, "f2": 0x71, "f3": 0x72, "f4": 0x73, "f5": 0x74, "f6": 0x75,
        "f7": 0x76, "f8": 0x77, "f9": 0x78, "f10": 0x79, "f11": 0x7A, "f12": 0x7B,
    ]

    static let plain: [Character: Int] = [
        "a": 0x41, "b": 0x42, "c": 0x43, "d": 0x44, "e": 0x45, "f": 0x46, "g": 0x47, "h": 0x48, "i": 0x49,
        "j": 0x4A, "k": 0x4B, "l": 0x4C, "m": 0x4D, "n": 0x4E, "o": 0x4F, "p": 0x50, "q": 0x51, "r": 0x52,
        "s": 0x53, "t": 0x54, "u": 0x55, "v": 0x56, "w": 0x57, "x": 0x58, "y": 0x59, "z": 0x5A,
        "0": 0x30, "1": 0x31, "2": 0x32, "3": 0x33, "4": 0x34, "5": 0x35, "6": 0x36, "7": 0x37, "8": 0x38, "9": 0x39,
        "-": 0xBD, "=": 0xBB, "[": 0xDB, "]": 0xDD, "\\": 0xDC, ";": 0xBA, "'": 0xDE,
        ",": 0xBC, ".": 0xBE, "/": 0xBF, "`": 0xC0, " ": 0x20, "\n": 0x0D, "\t": 0x09,
    ]

    static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    private static let order = ["ctrl", "alt", "shift", "win"]

    static func press(_ keys: KeyPress) throws -> (vk: Int, modifiers: [String]) {
        var vk: Int?
        var mods = keys.modifiers
        if let named = named[keys.key] {
            vk = named
        } else if keys.key.count == 1, let character = keys.key.first {
            if let plain = plain[character] {
                vk = plain
            } else if let base = shifted[character], let plain = plain[base] {
                vk = plain
                if !mods.contains("shift") { mods.append("shift") }
            }
        }
        guard let vk else { throw PilotError.cant("There is no key \(keys.key).") }
        return (vk, order.filter(mods.contains))
    }
}

/// Vega's PC, straight through a running stream. Works while the stream is
/// small, behind other windows or hidden.
public struct StreamLinePC: PC, Sendable {
    private let line: StreamLine
    private let state: State

    private actor State {
        let line: StreamLine
        var pointer = CGPoint(x: 0.5, y: 0.5)
        /// False until Vega put the pointer somewhere herself, and after a relative move.
        var sure = false
        /// The last real picture size the stream gave, for relative moves.
        var frameSize: StreamLineSize?

        init(line: StreamLine) { self.line = line }

        func begin() async throws {
            remember(try await line.begin())
        }

        func ensureBegun() async throws {
            if await line.isFresh { return }
            remember(try await line.begin())
        }

        private func remember(_ size: StreamLineSize) {
            if size.width > 0, size.height > 0 { frameSize = size }
        }

        func end() async throws {
            try await line.end()
        }

        func currentPointer() -> CGPoint { pointer }

        func currentSize() -> CGSize? {
            frameSize.map { CGSize(width: $0.width, height: $0.height) }
        }

        func setPointer(_ point: CGPoint, sure: Bool = true) { pointer = point; self.sure = sure }

        func spot() -> PointerSpot { PointerSpot(at: pointer, sure: sure) }
    }

    public init(line: StreamLine) {
        self.line = line
        self.state = State(line: line)
    }

    public init(pid: Int32, timeout: TimeInterval = 10) throws {
        let line = try StreamLine(pid: pid, timeout: timeout)
        self.line = line
        self.state = State(line: line)
    }

    public var handEvents: AsyncStream<Void> { line.handEvents }

    /// What Vega's hands are doing, for the overlay in the app. Fire and forget: yielding never waits.
    public var handSigns: AsyncStream<HandSign> { line.handSigns }

    private func sign(_ event: HandSign) { line.sign(event) }

    /// Starts the run now instead of on the first look or action.
    public func begin() async throws {
        try await state.begin()
    }

    /// Ends the run: the stream lets go of every button and key Vega holds.
    public func end() async throws {
        try await state.end()
    }

    // MARK: Looking

    public func look() async throws -> CGImage {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let picture = try await line.look()
        guard let source = CGImageSourceCreateWithData(picture.jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PilotError.pc("The stream sent no picture.")
        }
        return image
    }

    // MARK: Pointer

    public func hover(_ point: CGPoint) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        try await glide(to: Self.inside(point))
    }

    public func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        try await click(point, button: button, count: count, hold: hold, with: [])
    }

    public func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double, with keys: [String]) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let at = Self.inside(point)
        try await glide(to: at)

        // Whatever happens during the click, no button or modifier may stay down.
        var held: [Int] = []
        var down = false
        let total = max(1, count)
        do {
            let mods = keys.filter { StreamKeys.modifiers[$0] != nil }
            if !mods.isEmpty { sign(.shortcut(HandSign.shortcutName(modifiers: mods))) }
            for name in keys {
                guard let vk = StreamKeys.modifiers[name] else { continue }
                try Task.checkCancellation()
                held.append(vk)
                try await line.key(vk: vk, down: true)
                try await pause(9)
            }
            if !held.isEmpty { try await pause(40) }

            for n in 1...total {
                try Task.checkCancellation()
                if n == 1 { sign(total > 1 ? .doublePress(at: at) : .press(at: at)) }
                down = true
                try await line.button(button, down: true)
                if hold > 0 {
                    try await waitHolding(hold)
                } else {
                    try await pause(45)
                }
                if n == total { sign(.release(at: at)) }
                try await line.button(button, down: false)
                down = false
                if n < total { try await pause(70) }
            }

            while let vk = held.last {
                try Task.checkCancellation()
                try await pause(9)
                try await line.key(vk: vk, down: false)
                held.removeLast()
            }
        } catch {
            if down { sign(.release(at: at)) }
            await release(buttons: down ? [button] : [], keys: held)
            throw error
        }
    }

    public func drag(from point: CGPoint, to: CGPoint, hold: Double) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let a = Self.inside(point)
        try await glide(to: a)
        let end = Self.dragEnd(to)

        // DragPath works in screen pixels; use a 1080p-sized space so the
        // number of steps and the first few pixels feel the same.
        let scale = CGSize(width: 1920, height: 1080)
        let scaledA = CGPoint(x: a.x * scale.width, y: a.y * scale.height)
        let scaledB = CGPoint(x: end.at.x * scale.width, y: end.at.y * scale.height)
        let path = DragPath(from: scaledA, to: scaledB, rest: end.edge ? DragPath.edgeWait : DragPath.endWait)
        let points = path.points

        var down = false
        do {
            try Task.checkCancellation()
            down = true
            sign(.press(at: a))
            try await line.button(.left, down: true)
            if hold > 0 { try await waitHolding(hold) }
            try await waitHolding(DragPath.pressWait)
            for (index, point) in points.enumerated() {
                try Task.checkCancellation()
                let step = CGPoint(
                    x: min(1, max(0, point.x / scale.width)),
                    y: min(1, max(0, point.y / scale.height))
                )
                // One glide to the end for her: the PC's many small moves are seen as one drag.
                if index == 0 { sign(.move(to: end.at)) }
                try await line.move(x: Double(step.x), y: Double(step.y))
                await state.setPointer(step)
                if index < points.count - 1 { try await waitHolding(DragPath.moveWait) }
            }
            if end.edge {
                // A tiny move at the edge tells Windows the pointer is still there.
                try await waitHolding(DragPath.edgeWait / 4)
                let near = CGPoint(x: end.at.x, y: min(0.999, max(0.001, end.at.y + 2 / scale.height)))
                try await line.move(x: Double(near.x), y: Double(near.y))
                await state.setPointer(near)
                try await waitHolding(DragPath.edgeWait / 4)
                try await line.move(x: Double(end.at.x), y: Double(end.at.y))
                await state.setPointer(end.at)
                try await waitHolding(DragPath.edgeWait / 2)
            } else {
                try await waitHolding(DragPath.endWait)
            }
            try Task.checkCancellation()
            sign(.release(at: end.at))
            try await line.button(.left, down: false)
            down = false
        } catch {
            if down {
                // Back where it began before letting go: halfway, a file would drop elsewhere.
                await releaseDrag(to: a)
            }
            throw error
        }

        try await pause(end.edge ? 400 : 120)
        if end.edge {
            let away = CGPoint(x: end.at.x < 0.5 ? 0.15 : 0.85, y: end.at.y)
            try await glide(to: away)
        }
    }

    public func sweep(_ sweep: Sweep, with keys: [String]) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let raw = sweep.points.map(Self.inside)
        guard let first = raw.first, let last = raw.last else { return }
        try await glide(to: first)
        let path = DragPath.along(raw)
        var held: [Int] = []
        var down = false
        do {
            let mods = keys.filter { StreamKeys.modifiers[$0] != nil }
            if !mods.isEmpty { sign(.shortcut(HandSign.shortcutName(modifiers: mods))) }
            for name in keys {
                guard let vk = StreamKeys.modifiers[name] else { continue }
                try Task.checkCancellation()
                held.append(vk)
                try await line.key(vk: vk, down: true)
                try await pause(9)
            }
            if !held.isEmpty { try await pause(40) }
            try Task.checkCancellation()
            down = true
            sign(.press(at: first))
            try await line.button(sweep.button, down: true)
            if sweep.hold > 0 { try await waitHolding(sweep.hold) }
            try await waitHolding(DragPath.pressWait)
            for (index, step) in path.enumerated() {
                try Task.checkCancellation()
                if step.corner { sign(.move(to: step.point)) }
                try await line.move(x: Double(step.point.x), y: Double(step.point.y))
                await state.setPointer(step.point)
                if index < path.count - 1 { try await waitHolding(DragPath.moveWait) }
            }
            try await waitHolding(DragPath.endWait)
            try Task.checkCancellation()
            sign(.release(at: last))
            try await line.button(sweep.button, down: false)
            down = false
            while let vk = held.last {
                try Task.checkCancellation()
                try await pause(9)
                try await line.key(vk: vk, down: false)
                held.removeLast()
            }
        } catch {
            if down {
                // Back where it began before letting go, as a plain drag does, then the keys.
                await releaseDrag(to: first, button: sweep.button, keys: held)
            } else {
                await release(keys: held)
            }
            throw error
        }
        try await pause(120)
    }

    // MARK: Drawing

    public func draw(_ drawing: Drawing) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let line = self.line
        let state = self.state
        try await DrawRun.run(drawing.actions, perform: { action in
            switch action {
            case .arrive(let point):
                line.sign(.move(to: point))
                try await line.move(x: Double(point.x), y: Double(point.y))
                await state.setPointer(point)
            case .glide(let point):
                // One glide to the end for her: the PC's many small moves are seen as one stroke.
                line.sign(.move(to: point))
            case .down(let point):
                line.sign(.press(at: point))
                try await line.button(.left, down: true)
            case .move(let point):
                try await line.move(x: Double(point.x), y: Double(point.y))
                await state.setPointer(point)
            case .wait(let seconds):
                try await waitHolding(seconds)
            case .up(let point):
                line.sign(.release(at: point))
                try await line.button(.left, down: false)
            }
        }, recover: { point in
            line.sign(.move(to: point))
            line.sign(.release(at: point))
            try? await line.button(.left, down: false)
            await state.setPointer(point)
        })
    }

    public func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let at = Self.inside(point)
        try await glide(to: at)
        for _ in 0..<max(0, notches) {
            try Task.checkCancellation()
            sign(.scroll(at: at, direction: down ? .down : .up))
            try await line.scroll(amount: down ? -120 : 120)
            try await pause(40)
        }
    }

    public func scroll(at point: CGPoint, direction: ScrollDirection, notches: Int, with keys: [String]) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let at = Self.inside(point)
        try await glide(to: at)
        var held: [Int] = []
        do {
            let mods = keys.filter { StreamKeys.modifiers[$0] != nil }
            if !mods.isEmpty { sign(.shortcut(HandSign.shortcutName(modifiers: mods))) }
            for name in keys {
                guard let vk = StreamKeys.modifiers[name] else { continue }
                try Task.checkCancellation()
                held.append(vk)
                try await line.key(vk: vk, down: true)
                try await pause(9)
            }
            if !held.isEmpty { try await pause(40) }
            for _ in 0..<max(0, notches) {
                try Task.checkCancellation()
                switch direction {
                case .up:
                    sign(.scroll(at: at, direction: .up))
                    try await line.scroll(amount: 120)
                case .down:
                    sign(.scroll(at: at, direction: .down))
                    try await line.scroll(amount: -120)
                case .right:
                    sign(.scroll(at: at, direction: .right))
                    try await line.hscroll(amount: 120)
                case .left:
                    sign(.scroll(at: at, direction: .left))
                    try await line.hscroll(amount: -120)
                }
                try await pause(40)
            }
            while let vk = held.last {
                try Task.checkCancellation()
                try await pause(9)
                try await line.key(vk: vk, down: false)
                held.removeLast()
            }
        } catch {
            await release(keys: held)
            throw error
        }
    }

    public func pointerSpot() async -> PointerSpot? { await state.spot() }

    public func turn(_ turn: MouseTurn, with keys: [String]) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let steps = turn.steps
        guard !steps.isEmpty else { return }
        var held: [Int] = []
        var down = false
        let clock = ContinuousClock()
        do {
            let mods = keys.filter { StreamKeys.modifiers[$0] != nil }
            if !mods.isEmpty { sign(.shortcut(HandSign.shortcutName(modifiers: mods))) }
            for name in keys {
                guard let vk = StreamKeys.modifiers[name] else { continue }
                try Task.checkCancellation()
                held.append(vk)
                try await line.key(vk: vk, down: true)
                try await pause(9)
            }
            if !held.isEmpty { try await pause(40) }
            if let button = turn.button {
                try Task.checkCancellation()
                down = true
                try await line.button(button, down: true)
            }
            let from = await state.currentPointer()
            let nudge: CGPoint
            if let size = await state.currentSize() {
                nudge = HandMotion.nudge(from: from, dx: turn.dx, dy: turn.dy, size: size)
            } else {
                nudge = HandMotion.nudge(from: from, dx: turn.dx, dy: turn.dy)
            }
            sign(.move(to: nudge))
            await state.setPointer(nudge, sure: false)
            let begin = clock.now
            for (index, step) in steps.enumerated() {
                try Task.checkCancellation()
                try await line.turn(dx: step.dx, dy: step.dy)
                let due = begin + .seconds(turn.seconds * Double(index + 1) / Double(steps.count))
                let now = clock.now
                if due > now { try await Task.sleep(for: due - now) }
            }
            try Task.checkCancellation()
            if down, let button = turn.button {
                try await line.button(button, down: false)
                down = false
            }
            while let vk = held.last {
                try Task.checkCancellation()
                try await pause(9)
                try await line.key(vk: vk, down: false)
                held.removeLast()
            }
        } catch {
            await release(buttons: down ? [turn.button].compactMap { $0 } : [], keys: held)
            throw error
        }
    }

    // MARK: Keyboard and text

    public func type(_ text: String) async throws {
        try Task.checkCancellation()
        try await state.ensureBegun()
        let line = self.line
        try await Self.sendTypedLines(
            text,
            sendText: { try await line.text($0) },
            sendKey: { vk, down in try await line.key(vk: vk, down: down) },
            sign: { self.sign($0) }
        )
    }

    /// Sends each line as text, then Enter as a key press, with time around the key.
    static func sendTypedLines(
        _ text: String,
        sendText: @escaping @Sendable (String) async throws -> Void,
        sendKey: @escaping @Sendable (Int, Bool) async throws -> Void,
        sign: @escaping @Sendable (HandSign) -> Void
    ) async throws {
        try Task.checkCancellation()
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let parts = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            if !part.isEmpty {
                // Only the count leaves the line: what is typed may be a password.
                sign(.typing(count: part.count))
                try await sendText(part)
                if index < parts.count - 1 {
                    // Text reaches the PC as one key pair per letter on its own channel, and Enter
                    // on another, so the two can arrive in either order. Wait before Enter long
                    // enough for the letters to be typed, more for a longer line and a slower link.
                    try await pauseMs(Self.beforeEnterMs(count: part.count))
                } else {
                    try await pauseMs(min(30 + 2 * part.count, 300))
                }
            }
            if index < parts.count - 1 {
                try Task.checkCancellation()
                sign(.shortcut(HandSign.keyName("enter")))
                // Clearly pressed and let go, then wait until Enter was handled before more text.
                var down = false
                do {
                    try Task.checkCancellation()
                    down = true
                    try await sendKey(StreamKeys.enter, true)
                    try await pauseMs(30)
                    try await sendKey(StreamKeys.enter, false)
                    down = false
                    try await pauseMs(Self.afterEnterMs(count: part.count))
                } catch {
                    if down { await Task { try? await sendKey(StreamKeys.enter, false) }.value }
                    throw error
                }
            }
        }
    }

    /// The stream app does not report the stream's round trip time, so a fixed allowance covers it.
    private static let connectionGapMs = 30

    /// Time before Enter: at least common-c's 50 ms text pause, then the letters of the line.
    static func beforeEnterMs(count: Int) -> Int {
        min(500, 50 + connectionGapMs + 2 * count)
    }

    /// Time after Enter is released before the next text may be sent.
    static func afterEnterMs(count: Int) -> Int {
        min(250, 28 + connectionGapMs + count)
    }

    public func press(_ keys: KeyPress) async throws {
        let stroke = try StreamKeys.press(keys)
        try Task.checkCancellation()
        try await state.ensureBegun()
        try Task.checkCancellation()
        sign(.keyStroke(keys))
        try await tap(vk: stroke.vk, modifiers: stroke.modifiers.compactMap { StreamKeys.modifiers[$0] })
    }

    public func hold(_ keys: KeyPress, seconds: Double) async throws {
        let stroke = try StreamKeys.press(keys)
        try Task.checkCancellation()
        try await state.ensureBegun()
        sign(.keyStroke(keys))
        let modifierVks = stroke.modifiers.compactMap { StreamKeys.modifiers[$0] }

        var held: [Int] = []
        var main = false
        do {
            for vk in modifierVks {
                try Task.checkCancellation()
                held.append(vk)
                try await line.key(vk: vk, down: true)
                try await pause(9)
            }
            try Task.checkCancellation()
            main = true
            try await line.key(vk: stroke.vk, down: true)
            try await pause(9)
            try await waitHolding(seconds)
            try await line.key(vk: stroke.vk, down: false)
            main = false
            while let vk = held.last {
                try Task.checkCancellation()
                try await pause(9)
                try await line.key(vk: vk, down: false)
                held.removeLast()
            }
        } catch {
            var keys = held
            if main { keys.append(stroke.vk) }
            await release(keys: keys)
            throw error
        }
    }

    // MARK: Helpers

    private func glide(to target: CGPoint) async throws {
        try Task.checkCancellation()
        let start = await state.currentPointer()
        sign(.move(to: target))
        for step in 1...8 {
            try Task.checkCancellation()
            let t = 1 - pow(1 - Double(step) / 8, 2)
            let point = CGPoint(
                x: start.x + (target.x - start.x) * t,
                y: start.y + (target.y - start.y) * t
            )
            try await line.move(x: Double(point.x), y: Double(point.y))
            await state.setPointer(point)
            try await pause(12)
        }
        try await pause(80)
    }

    private func tap(vk: Int, modifiers: [Int], hold: Int = 9, after: Int = 9) async throws {
        var held: [Int] = []
        var main = false
        do {
            for modifier in modifiers {
                try Task.checkCancellation()
                held.append(modifier)
                try await line.key(vk: modifier, down: true)
                try await pause(9)
            }
            try Task.checkCancellation()
            main = true
            try await line.key(vk: vk, down: true)
            try await pause(hold)
            try await line.key(vk: vk, down: false)
            main = false
            while let modifier = held.last {
                try Task.checkCancellation()
                try await pause(9)
                try await line.key(vk: modifier, down: false)
                held.removeLast()
            }
            try await pause(after)
        } catch {
            var keys = held
            if main { keys.append(vk) }
            await release(keys: keys)
            throw error
        }
    }

    /// Releases in an independent task so cancellation of the caller cannot
    /// stop the button or key from going up.
    private func release(buttons: [MouseButton] = [], keys: [Int] = []) async {
        guard !buttons.isEmpty || !keys.isEmpty else { return }
        let line = self.line
        await Task {
            for button in buttons.reversed() { try? await line.button(button, down: false) }
            for vk in keys.reversed() { try? await line.key(vk: vk, down: false) }
        }.value
    }

    private func releaseDrag(to point: CGPoint, button: MouseButton = .left, keys: [Int] = []) async {
        let line = self.line
        let state = self.state
        await Task {
            sign(.move(to: point))
            sign(.release(at: point))
            try? await line.move(x: Double(point.x), y: Double(point.y))
            try? await line.button(button, down: false)
            await state.setPointer(point)
            for vk in keys.reversed() { try? await line.key(vk: vk, down: false) }
        }.value
    }

    private func pause(_ ms: Int) async throws {
        try await Self.pauseMs(ms)
    }

    private static func pauseMs(_ ms: Int) async throws {
        try Task.checkCancellation()
        if ms > 0 {
            try await Task.sleep(for: .milliseconds(ms))
        }
        try Task.checkCancellation()
    }

    private func waitHolding(_ seconds: Double) async throws {
        let clock = ContinuousClock(), end = clock.now + .seconds(max(0, seconds))
        while clock.now < end {
            try Task.checkCancellation()
            let left = clock.now.duration(to: end)
            try await Task.sleep(for: min(left, .milliseconds(20)))
        }
        try Task.checkCancellation()
    }

    private static let near: CGFloat = 0.003

    private static func inside(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(0.999, max(0.001, point.x)), y: min(0.999, max(0.001, point.y)))
    }

    private static func dragEnd(_ point: CGPoint) -> (at: CGPoint, edge: Bool) {
        let x = min(1, max(0, point.x))
        let edge = x <= near || x >= 1 - near
        var at = inside(point)
        if x <= near {
            at.x = 0
        } else if x >= 1 - near {
            at.x = 1
        }
        if at.x == 0 || at.x == 1 {
            // Not into a corner of the screen: those can be set to do things.
            at.y = min(0.99, max(0.01, at.y))
        }
        return (at, edge)
    }
}
