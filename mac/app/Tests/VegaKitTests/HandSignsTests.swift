import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import VegaKit

// MARK: Timing, path and key names

@Test func herPointerTakesLongerForFartherAims() {
    let steady = HandMotion.glideTime(from: CGPoint(x: 0.2, y: 0.3), to: CGPoint(x: 0.2, y: 0.3))
    let near = HandMotion.glideTime(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.53, y: 0.5))
    let far = HandMotion.glideTime(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.9, y: 0.8))
    #expect(HandMotion.shortestGlide == 0.18 && HandMotion.longestGlide == 0.35)
    #expect(steady == 0.18)
    #expect(near > 0.18 && near < 0.35)
    #expect(far > near && far <= 0.35)
    // Once the real pointer is there, the rest of her glide is cut short.
    #expect(HandMotion.hurry(0.3) == HandMotion.hurryTime)
    #expect(HandMotion.hurry(0.02) == 0.02)
}

@Test func herPointerEasesAlongASlightlyBowedPath() {
    #expect(HandMotion.ease(0) == 0 && HandMotion.ease(1) == 1 && HandMotion.ease(0.5) == 0.5)
    var last = -1.0
    for step in 0...40 {
        let now = HandMotion.ease(Double(step) / 40)
        #expect(now >= last)
        last = now
    }
    let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 1, y: 0)
    #expect(HandMotion.along(from: a, to: b, t: 0) == a)
    #expect(HandMotion.along(from: a, to: b, t: 1) == b)
    // Halfway in time is halfway along, bowed sideways by half the bend.
    let mid = HandMotion.along(from: a, to: b, t: 0.5)
    #expect(abs(mid.x - 0.5) < 1e-9 && abs(mid.y - HandMotion.bend / 2) < 1e-9)
    let tilted = HandMotion.along(from: CGPoint(x: 0.2, y: 0.1), to: CGPoint(x: 0.9, y: 0.7), t: 0.3)
    #expect(tilted.x > 0.2 && tilted.x < 0.9 && tilted.y > 0.1 && tilted.y < 0.7)
}

@Test func shortcutsAndSpecialKeysReadAsCaps() {
    func name(_ keys: String) -> String { HandSign.shortcutName(for: KeyPress(keys)!) }
    #expect(name("ctrl+s") == "Ctrl + S")
    #expect(name("ctrl+shift+esc") == "Ctrl + Shift + Esc")
    #expect(name("alt+f4") == "Alt + F4")
    #expect(name("enter") == "Enter")
    #expect(name("ctrl++") == "Ctrl + Plus")
    #expect(name("win") == "Win")
    #expect(HandSign.caps(of: "Ctrl + S") == ["Ctrl", "S"])
    #expect(HandSign.caps(of: "Enter") == ["Enter"])
    #expect(HandSign.caps(of: "Page Down") == ["Page Down"])
    #expect(HandSign.shortcutName(modifiers: ["ctrl", "shift"]) == "Ctrl + Shift")
}

@Test func theKeyboardKeepsTheLowestPartOfThePictureFree() {
    #expect(HandMotion.quietFoot == 0.22)
    #expect(abs(HandMotion.freeHeight(1000) - 780) < 0.001)
    #expect(abs(HandMotion.freeHeight(1080) - 842.4) < 0.001)
}

@Test func typingShowsOnlyHowManyCharacters() {
    let sign = HandSign.typing(count: 9)
    #expect(sign == .typing(count: 9))
    #expect(!String(describing: sign).contains("hunter2"))
    #expect(HandMotion.typingTime(count: 1) < HandMotion.typingTime(count: 20))
    #expect(HandMotion.typingTime(count: 500) <= 1.4)
}

@Test func aSinglePrintableKeyIsTypingNotALetter() {
    // A password can be typed key by key: a plain character never shows on a cap, with or without Shift.
    for text in ["a", "w", "5", "7", "!", "/", ".", "-", "+", "shift+a", "shift+1", "shift+7", "plus", "minus"] {
        let keys = KeyPress(text)!
        #expect(HandSign.keyStroke(keys) == .typing(count: 1))
    }
    // Named keys keep their names.
    #expect(HandSign.keyStroke(KeyPress("enter")!) == .shortcut("Enter"))
    #expect(HandSign.keyStroke(KeyPress("tab")!) == .shortcut("Tab"))
    #expect(HandSign.keyStroke(KeyPress("escape")!) == .shortcut("Esc"))
    #expect(HandSign.keyStroke(KeyPress("up")!) == .shortcut("Up"))
    #expect(HandSign.keyStroke(KeyPress("f4")!) == .shortcut("F4"))
    #expect(HandSign.keyStroke(KeyPress("space")!) == .shortcut("Space"))
    #expect(HandSign.keyStroke(KeyPress("delete")!) == .shortcut("Delete"))
    #expect(HandSign.keyStroke(KeyPress("backspace")!) == .shortcut("Backspace"))
    #expect(HandSign.keyStroke(KeyPress("shift+tab")!) == .shortcut("Shift + Tab"))
    // Real shortcuts keep their names.
    #expect(HandSign.keyStroke(KeyPress("ctrl+s")!) == .shortcut("Ctrl + S"))
    #expect(HandSign.keyStroke(KeyPress("ctrl+shift+a")!) == .shortcut("Ctrl + Shift + A"))
    #expect(HandSign.keyStroke(KeyPress("alt+f4")!) == .shortcut("Alt + F4"))
    #expect(HandSign.keyStroke(KeyPress("ctrl++")!) == .shortcut("Ctrl + Plus"))
    #expect(HandSign.keyStroke(KeyPress("win")!) == .shortcut("Win"))
}

// MARK: Signs from the line that sends the commands

@Suite(.serialized)
struct HandSignsFromTheLineTests {
    @Test func everyCommandCarriesItsSignAndTypedTextNeverDoes() async throws {
        let server = try SignStream(directory: StreamLine.socketPath(pid: getpid()))
        let line = try StreamLine(socket: server.path, peer: getpid())
        let pc = StreamLinePC(line: line)
        let signs = Collected()
        let reader = Task {
            for await sign in pc.handSigns { signs.add(sign) }
        }
        defer { reader.cancel() }
        try await pc.begin()

        let spot = CGPoint(x: 0.5, y: 0.25)
        try await pc.click(spot, button: .left, count: 1, hold: 0)
        #expect(await waitUntil { signs.all.count >= 3 })
        #expect(signs.all == [.move(to: spot), .press(at: spot), .release(at: spot)])

        let twice = CGPoint(x: 0.25, y: 0.75)
        try await pc.click(twice, button: .left, count: 2, hold: 0)
        #expect(await waitUntil { signs.all.count >= 6 })
        #expect(Array(signs.all.prefix(6).dropFirst(3)) == [.move(to: twice), .doublePress(at: twice), .release(at: twice)])

        let middle = CGPoint(x: 0.5, y: 0.5)
        try await pc.scroll(at: middle, down: true, notches: 1)
        #expect(await waitUntil { signs.all.count >= 8 })
        #expect(Array(signs.all.prefix(8).dropFirst(6)) == [.move(to: middle), .scroll(at: middle, direction: .down)])

        try await pc.press(KeyPress("ctrl+s")!)
        #expect(await waitUntil { signs.all.count >= 9 })
        #expect(signs.all[8] == .shortcut("Ctrl + S"))

        // Typing: only how many characters, never which, even for something that looks like a password.
        try await pc.type("hunter2\nok")
        #expect(await waitUntil { signs.all.count >= 12 })
        let typed = Array(signs.all.prefix(12).dropFirst(9))
        #expect(typed == [.typing(count: 7), .shortcut("Enter"), .typing(count: 2)])
        #expect(!String(describing: typed).contains("hunter2"))

        try await pc.end()
        #expect(await waitUntil { signs.all.last == .rest })

        // The commands themselves went out exactly as before: signs did not replace or reorder any.
        #expect(server.commands.first == "vega.begin")
        #expect(server.commands.dropFirst().prefix(3).allSatisfy { $0 == "vega.move" })
        #expect(server.commands.contains("vega.text"))
        #expect(server.commands.last == "vega.end")

        reader.cancel()
        await line.close()
        server.stop()
    }

    @Test func aDragPressesGlidesAndLetsGo() async throws {
        let server = try SignStream(directory: StreamLine.socketPath(pid: getpid()))
        let line = try StreamLine(socket: server.path, peer: getpid())
        let pc = StreamLinePC(line: line)
        let signs = Collected()
        let reader = Task {
            for await sign in pc.handSigns { signs.add(sign) }
        }
        defer { reader.cancel() }
        try await pc.begin()

        let from = CGPoint(x: 0.1, y: 0.2), to = CGPoint(x: 0.7, y: 0.6)
        try await pc.drag(from: from, to: to, hold: 0)
        #expect(await waitUntil { signs.all.count >= 4 })
        #expect(signs.all == [.move(to: from), .press(at: from), .move(to: to), .release(at: to)])

        reader.cancel()
        await line.close()
        server.stop()
    }

    @Test func aClickWithModifiersShowsTheirCaps() async throws {
        let server = try SignStream(directory: StreamLine.socketPath(pid: getpid()))
        let line = try StreamLine(socket: server.path, peer: getpid())
        let pc = StreamLinePC(line: line)
        let signs = Collected()
        let reader = Task {
            for await sign in pc.handSigns { signs.add(sign) }
        }
        defer { reader.cancel() }
        try await pc.begin()

        let spot = CGPoint(x: 0.4, y: 0.6)
        try await pc.click(spot, button: .left, count: 1, hold: 0, with: ["ctrl", "shift"])
        #expect(await waitUntil { signs.all.count >= 4 })
        #expect(signs.all == [.move(to: spot), .shortcut("Ctrl + Shift"), .press(at: spot), .release(at: spot)])

        reader.cancel()
        await line.close()
        server.stop()
    }

    @Test func aPasswordTypedKeyByKeyNeverShowsItsLetters() async throws {
        let server = try SignStream(directory: StreamLine.socketPath(pid: getpid()))
        let line = try StreamLine(socket: server.path, peer: getpid())
        let pc = StreamLinePC(line: line)
        let signs = Collected()
        let reader = Task {
            for await sign in pc.handSigns { signs.add(sign) }
        }
        defer { reader.cancel() }
        try await pc.begin()

        // Plain characters, upper case, digits and symbols: typing only, never a cap with the character.
        try await pc.press(KeyPress("a")!)
        try await pc.hold(KeyPress("w")!, seconds: 0.04)
        try await pc.press(KeyPress("shift+a")!)
        try await pc.press(KeyPress("7")!)
        try await pc.press(KeyPress("/")!)
        #expect(await waitUntil { signs.all.count >= 5 })
        #expect(Array(signs.all.prefix(5)) == Array(repeating: .typing(count: 1), count: 5))
        let shown = String(describing: signs.all.prefix(5))
        #expect(!shown.contains("shortcut"))
        #expect(!shown.contains("Ctrl") && !shown.contains("Shift"))

        // Named keys and real shortcuts still show their names.
        try await pc.press(KeyPress("enter")!)
        try await pc.press(KeyPress("ctrl+s")!)
        #expect(await waitUntil { signs.all.count >= 7 })
        #expect(Array(signs.all.prefix(7).suffix(2)) == [.shortcut("Enter"), .shortcut("Ctrl + S")])

        // The keys themselves still went to the PC.
        #expect(server.commands.contains("vega.key"))

        reader.cancel()
        await line.close()
        server.stop()
    }
}

// MARK: A tiny stream that only answers, on a socket of its own

private final class SignStream: @unchecked Sendable {
    let path: String
    private let listenFD: Int32
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var clientFD: Int32 = -1
    private var stopped = false
    private var asked: [[String: Any]] = []

    var commands: [String] { lock.withLock { asked.compactMap { $0["cmd"] as? String } } }

    init(directory: String) throws {
        path = directory + "-signs"
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PilotError.noStream }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(fd)
            throw PilotError.noStream
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.bind(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 2) == 0 else {
            Darwin.close(fd)
            unlink(path)
            throw PilotError.noStream
        }
        listenFD = fd
        Thread.detachNewThread { [self] in self.acceptLoop() }
    }

    deinit { stop() }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let client = clientFD
        clientFD = -1
        lock.unlock()
        if client >= 0 { Darwin.shutdown(client, SHUT_RDWR) }
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
        unlink(path)
    }

    private func acceptLoop() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        var one: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        lock.lock()
        if stopped {
            lock.unlock()
            Darwin.close(client)
            return
        }
        clientFD = client
        lock.unlock()
        var buffer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.recv(client, base, raw.count, 0)
            }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<newline])
                    buffer.removeFirst(newline + 1)
                    handle(line)
                }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        Darwin.close(client)
    }

    private func handle(_ line: Data) {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        lock.lock()
        asked.append(request)
        lock.unlock()
        var reply: [String: Any] = ["type": "vega.reply", "ok": true]
        if let id = request["id"] { reply["id"] = id }
        if request["cmd"] as? String == "vega.begin" {
            reply["width"] = 1920
            reply["height"] = 1080
        }
        guard let data = try? JSONSerialization.data(withJSONObject: reply) else { return }
        var out = data
        out.append(0x0A)
        write(out)
    }

    private func write(_ data: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        let fd: Int32 = lock.withLock { clientFD }
        guard fd >= 0 else { return }
        _ = data.withUnsafeBytes { raw -> Bool in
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
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [HandSign] = []
    func add(_ sign: HandSign) { lock.withLock { items.append(sign) } }
    var all: [HandSign] { lock.withLock { items } }
}

@discardableResult
private func waitUntil(timeout: Double = 5, _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
