import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
@testable import VegaKit

// MARK: - A fake stream process on a Unix socket

private final class FakeServer: @unchecked Sendable {
    typealias Handler = @Sendable ([String: Any], FakeServer) -> [String: Any]?

    static let standard: Handler = { request, _ in
        switch request["cmd"] as? String {
        case "vega.begin":
            return ["ok": true, "width": 1920, "height": 1080]
        case "vega.look":
            return [
                "ok": true,
                "jpeg": Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString(),
                "width": 1920, "height": 1080, "age": 25,
            ]
        default:
            return ["ok": true]
        }
    }

    let path: String
    let chunkSize: Int
    private let handler: Handler
    private let listenFD: Int32
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var clientFD: Int32 = -1
    private var stopped = false
    private var received: [[String: Any]] = []
    private var receivedAt: [TimeInterval] = []

    var requests: [[String: Any]] { lock.withLock { received } }
    var times: [TimeInterval] { lock.withLock { receivedAt } }
    var commands: [String] { requests.compactMap { $0["cmd"] as? String } }

    init(pid: Int32, chunkSize: Int = 4096, handler: @escaping Handler = FakeServer.standard) throws {
        path = StreamLine.socketPath(pid: pid)
        self.chunkSize = chunkSize
        self.handler = handler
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
        guard bound == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            unlink(path)
            throw PilotError.noStream
        }
        listenFD = fd
        Thread.detachNewThread { [self] in self.acceptLoop() }
    }

    deinit {
        stop()
    }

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

    /// The server disappears as if the stream process had quit.
    func hangUp() {
        lock.lock()
        let client = clientFD
        lock.unlock()
        if client >= 0 { Darwin.shutdown(client, SHUT_RDWR) }
    }

    func sendRaw(_ text: String) {
        write(Data(text.utf8))
    }

    func sendLine(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        var line = data
        line.append(0x0A)
        write(line)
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
        defer {
            lock.lock()
            if clientFD == client { clientFD = -1 }
            lock.unlock()
            Darwin.close(client)
        }

        sendRaw("{\"type\":\"hello\",\"pid\":1}\n")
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
    }

    private func handle(line: Data) {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        lock.lock()
        received.append(request)
        receivedAt.append(Date().timeIntervalSinceReferenceDate)
        lock.unlock()
        guard let reply = handler(request, self) else { return }
        var out = reply
        if out["type"] == nil { out["type"] = "vega.reply" }
        if out["id"] == nil, let id = request["id"] { out["id"] = id }
        sendLine(out)
    }

    private func write(_ data: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        let fd: Int32 = lock.withLock { clientFD }
        guard fd >= 0 else { return }
        let size = chunkSize > 0 ? chunkSize : max(1, data.count)
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + size)
            let part = data[offset..<end]
            let ok = part.withUnsafeBytes { raw -> Bool in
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
            if !ok { return }
            offset = end
        }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set(_ on: Bool = true) { lock.withLock { flag = on } }
}

private final class PointBox: @unchecked Sendable {
    private let lock = NSLock()
    private var point: CGPoint?
    var value: CGPoint? { lock.withLock { point } }
    func set(_ point: CGPoint) { lock.withLock { self.point = point } }
}

@discardableResult
private func waitUntil(timeout: Double = 3, _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

private func number(_ value: Any?) -> Int? {
    (value as? NSNumber)?.intValue
}

private func double(_ value: Any?) -> Double? {
    (value as? NSNumber)?.doubleValue
}

private func flag(_ value: Any?) -> Bool? {
    if let value = value as? Bool { return value }
    return (value as? NSNumber)?.boolValue
}

// MARK: - Tests

@Suite(.serialized)
struct StreamLineTests {
    @Test func beginAndEnd() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let size = try await line.begin()
        #expect(size == StreamLineSize(width: 1920, height: 1080))
        #expect(await line.isActive)
        try await line.end()
        #expect(await !line.isActive)
        #expect(server.commands == ["vega.begin", "vega.end"])
        await line.close()
        server.stop()
    }

    @Test func lookSendsABigPictureInSmallPieces() async throws {
        let payload = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0 % 251) })
        let server = try FakeServer(pid: getpid(), chunkSize: 4096) { request, server in
            if request["cmd"] as? String == "vega.look" {
                // Unknown messages and another request's answer must be ignored.
                server.sendRaw("{\"type\":\"state\",\"state\":\"Streaming\"}\n")
                server.sendRaw("{\"type\":\"vega.reply\",\"id\":\"someone-else\",\"ok\":true}\n")
                return [
                    "ok": true, "jpeg": payload.base64EncodedString(),
                    "width": 1280, "height": 720, "age": 37,
                ]
            }
            return ["ok": true]
        }
        let line = try StreamLine(pid: getpid())
        _ = try await line.begin()
        let picture = try await line.look(maxWidth: 1280, quality: 0.8)
        #expect(picture.jpeg == payload)
        #expect(picture.width == 1280 && picture.height == 720 && picture.age == 37)
        let look = server.requests.last
        #expect(number(look?["maxWidth"]) == 1280)
        #expect(double(look?["quality"]) == 0.8)
        await line.close()
        server.stop()
    }

    @Test func lookDecodesToAnImageOnThePC() async throws {
        let jpeg = try makeJPEG(width: 4, height: 3)
        let server = try FakeServer(pid: getpid()) { request, _ in
            if request["cmd"] as? String == "vega.look" {
                return ["ok": true, "jpeg": jpeg.base64EncodedString(), "width": 4, "height": 3, "age": 1]
            }
            return request["cmd"] as? String == "vega.begin"
                ? ["ok": true, "width": 1920, "height": 1080]
                : ["ok": true]
        }
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        let image = try await pc.look()
        #expect(image.width == 4 && image.height == 3)
        #expect(server.commands == ["vega.begin", "vega.look"])
        await line.close()
        server.stop()
    }

    @Test func beginsAgainAfterALongPause() async throws {
        let server = try FakeServer(pid: getpid()) { request, _ in
            request["cmd"] as? String == "vega.begin" ? ["ok": true, "width": 1920, "height": 1080] : ["ok": true]
        }
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 1)
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 1)
        #expect(server.commands.filter { $0 == "vega.begin" }.count == 1)
        // The person thought about an answer for longer than the stream waits.
        await line.pretendQuiet()
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 1)
        #expect(server.commands.filter { $0 == "vega.begin" }.count == 2)
        await line.close()
        server.stop()
    }

    @Test func beginsAgainAfterTheStreamEndedTheRunItself() async throws {
        let over = Flag()
        let server = try FakeServer(pid: getpid()) { request, _ in
            if request["cmd"] as? String == "vega.begin" { return ["ok": true, "width": 1920, "height": 1080] }
            return over.value ? ["ok": false, "error": "No Vega run is active."] : ["ok": true]
        }
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 1)
        over.set()
        await #expect(throws: PilotError.self) {
            try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 1)
        }
        over.set(false)
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 1)
        #expect(server.commands.filter { $0 == "vega.begin" }.count == 2)
        await line.close()
        server.stop()
    }

    @Test func aCancelledRunStillEndsAtTheStream() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let run = Task {
            try? await Task.sleep(for: .seconds(30))
            try await pc.end()
        }
        run.cancel()
        try await run.value
        #expect(server.commands.last == "vega.end")
        #expect(await line.isActive == false)
        await line.close()
        server.stop()
    }

    @Test func wrongPeerPidIsRefused() throws {
        let fakePid = getpid() + 4242
        let server = try FakeServer(pid: fakePid)
        defer { server.stop() }
        #expect(throws: PilotError.self) {
            _ = try StreamLine(pid: fakePid)
        }
    }

    @Test func aSilentServerTimesOut() async throws {
        let server = try FakeServer(pid: getpid()) { _, _ in nil }
        let line = try StreamLine(pid: getpid(), timeout: 0.25)
        let clock = ContinuousClock(), start = clock.now
        do {
            _ = try await line.begin()
            Issue.record("begin answered")
        } catch let error as PilotError {
            guard case .pc(let why) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(why.contains("time"))
        }
        #expect(start.duration(to: clock.now) < .seconds(2))
        await line.close()
        server.stop()
    }

    @Test func thePersonTakingOverIsReported() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        _ = try await line.begin()
        let seen = Flag()
        let consumer = Task {
            var iterator = line.handEvents.makeAsyncIterator()
            if await iterator.next() != nil { seen.set() }
        }
        server.sendRaw("{\"type\":\"vega.hand\"}\n")
        #expect(await waitUntil { seen.value })
        consumer.cancel()
        await line.close()
        server.stop()
    }

    @Test func clickAndDragGiveOrderedCommands() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        let clickStart = server.requests.count
        try await pc.click(CGPoint(x: 0.5, y: 0.25), button: .left, count: 2, hold: 0, with: ["shift"])
        let click = Array(server.requests[clickStart...])
        let glide = click.prefix { $0["cmd"] as? String == "vega.move" }
        #expect(glide.count == 8)
        #expect(abs((double(glide.last?["x"]) ?? -1) - 0.5) < 0.001)
        #expect(abs((double(glide.last?["y"]) ?? -1) - 0.25) < 0.001)
        let rest = Array(click.dropFirst(8))
        #expect(rest.map { $0["cmd"] as? String } == [
            "vega.key", "vega.button", "vega.button", "vega.button", "vega.button", "vega.key",
        ])
        #expect(number(rest[0]["vk"]) == 0xA0 && flag(rest[0]["down"]) == true)
        #expect(rest[1]["button"] as? String == "left" && flag(rest[1]["down"]) == true)
        #expect(rest[2]["button"] as? String == "left" && flag(rest[2]["down"]) == false)
        #expect(rest[3]["button"] as? String == "left" && flag(rest[3]["down"]) == true)
        #expect(rest[4]["button"] as? String == "left" && flag(rest[4]["down"]) == false)
        #expect(number(rest[5]["vk"]) == 0xA0 && flag(rest[5]["down"]) == false)

        let dragStart = server.requests.count
        try await pc.drag(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.5, y: 0.5), hold: 0)
        let drag = Array(server.requests[dragStart...])
        let dragGlide = drag.prefix { $0["cmd"] as? String == "vega.move" }
        #expect(dragGlide.count == 8)
        let dragRest = Array(drag.dropFirst(8))
        #expect(dragRest.first?["cmd"] as? String == "vega.button")
        #expect(dragRest.first?["button"] as? String == "left" && flag(dragRest.first?["down"]) == true)
        #expect(dragRest.last?["cmd"] as? String == "vega.button")
        #expect(dragRest.last?["button"] as? String == "left" && flag(dragRest.last?["down"]) == false)
        let path = dragRest.dropFirst().dropLast()
        #expect((24...40).contains(path.count))
        #expect(path.allSatisfy { $0["cmd"] as? String == "vega.move" })
        #expect(abs((double(path.last?["x"]) ?? -1) - 0.5) < 0.001)
        #expect(abs((double(path.last?["y"]) ?? -1) - 0.5) < 0.001)

        let scrollStart = server.requests.count
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: true, notches: 2)
        let scroll = Array(server.requests[scrollStart...].dropFirst(8))
        #expect(scroll.map { $0["cmd"] as? String } == ["vega.scroll", "vega.scroll"])
        #expect(scroll.allSatisfy { number($0["amount"]) == -120 })

        let upStart = server.requests.count
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), down: false, notches: 1)
        let up = Array(server.requests[upStart...].dropFirst(8))
        #expect(up.count == 1 && number(up[0]["amount"]) == 120)

        await line.close()
        server.stop()
    }

    @Test func keysUseWindowsVirtualKeysAndTextEndsLinesWithEnter() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        var start = server.requests.count
        try await pc.press(KeyPress("ctrl+s")!)
        var made = Array(server.requests[start...])
        #expect(made.map { $0["cmd"] as? String } == ["vega.key", "vega.key", "vega.key", "vega.key"])
        #expect(made.compactMap { number($0["vk"]) } == [0xA2, 0x53, 0x53, 0xA2])
        #expect(made.compactMap { flag($0["down"]) } == [true, true, false, false])

        start = server.requests.count
        try await pc.press(KeyPress("/")!)
        made = Array(server.requests[start...])
        #expect(made.compactMap { number($0["vk"]) } == [0xBF, 0xBF])
        #expect(made.allSatisfy { $0["cmd"] as? String == "vega.key" })

        start = server.requests.count
        try await pc.press(KeyPress("-")!)
        made = Array(server.requests[start...])
        #expect(made.compactMap { number($0["vk"]) } == [0xBD, 0xBD])

        start = server.requests.count
        try await pc.hold(KeyPress("shift+a")!, seconds: 0.04)
        made = Array(server.requests[start...])
        #expect(made.map { $0["cmd"] as? String } == ["vega.key", "vega.key", "vega.key", "vega.key"])
        #expect(made.compactMap { number($0["vk"]) } == [0xA0, 0x41, 0x41, 0xA0])
        #expect(made.compactMap { flag($0["down"]) } == [true, true, false, false])

        start = server.requests.count
        try await pc.type("hi\nthere")
        made = Array(server.requests[start...])
        #expect(made.map { $0["cmd"] as? String } == ["vega.text", "vega.key", "vega.key", "vega.text"])
        #expect(made[0]["text"] as? String == "hi")
        #expect(number(made[1]["vk"]) == 0x0D && flag(made[1]["down"]) == true)
        #expect(number(made[2]["vk"]) == 0x0D && flag(made[2]["down"]) == false)
        #expect(made[3]["text"] as? String == "there")

        start = server.requests.count
        try await pc.type("a\r\nb")
        made = Array(server.requests[start...])
        #expect(made.map { $0["cmd"] as? String } == ["vega.text", "vega.key", "vega.key", "vega.text"])
        #expect(made[0]["text"] as? String == "a" && made[3]["text"] as? String == "b")

        // The Enter in typed lines is held for 30 ms and the next line waits 60 ms after it.
        let times = Array(server.times[start...])
        #expect(times.count == made.count)
        if times.count == made.count, made.count == 4 {
            #expect(times[2] - times[1] >= 0.026)
            #expect(times[3] - times[2] >= 0.056)
        }

        await line.close()
        server.stop()
    }

    @Test func typingPausesStayShortAndKeepTheWholeText() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        let paragraph = String(repeating: "word ", count: 120)
        let start = server.requests.count
        try await pc.type("a\n\(paragraph)\nb")
        let made = Array(server.requests[start...])
        #expect(made.map { $0["cmd"] as? String } == ["vega.text", "vega.key", "vega.key", "vega.text", "vega.key", "vega.key", "vega.text"])
        #expect(made[0]["text"] as? String == "a")
        #expect(made[3]["text"] as? String == paragraph)
        #expect(made[6]["text"] as? String == "b")
        let times = Array(server.times[start...])
        if times.count == 7 {
            // At least 40 ms between a short line and its Enter, 30 ms Enter hold, 60 ms after.
            #expect(times[1] - times[0] >= 0.036)
            #expect(times[2] - times[1] >= 0.026)
            #expect(times[3] - times[2] >= 0.056)
            // A long line waits up to 500 ms before the Enter.
            #expect(times[4] - times[3] >= 0.45)
            #expect(times[5] - times[4] >= 0.026)
            #expect(times[6] - times[5] >= 0.056)
        }

        let longStart = server.requests.count
        try await pc.type(paragraph)
        let long = Array(server.requests[longStart...])
        #expect(long.count == 1)
        #expect(long.first?["cmd"] as? String == "vega.text")
        #expect(long.first?["text"] as? String == paragraph)

        await line.close()
        server.stop()
    }

    @Test func cancellingAHoldReleasesItsKeys() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let task = Task { try await pc.hold(KeyPress("ctrl+shift+w")!, seconds: 5) }
        let down = await waitUntil {
            server.requests.contains {
                $0["cmd"] as? String == "vega.key" && number($0["vk"]) == 0x57 && flag($0["down"]) == true
            }
        }
        #expect(down)
        task.cancel()
        do {
            try await task.value
            Issue.record("the hold finished")
        } catch {}
        let releases = server.requests.compactMap { request -> Int? in
            guard request["cmd"] as? String == "vega.key", flag(request["down"]) == false else { return nil }
            return number(request["vk"])
        }
        #expect(releases == [0x57, 0xA0, 0xA2])
        await line.close()
        server.stop()
    }

    @Test func cancellingAClickReleasesItsButtonAndModifiers() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let task = Task {
            try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .right, count: 1, hold: 5, with: ["alt"])
        }
        let down = await waitUntil {
            server.requests.contains {
                $0["cmd"] as? String == "vega.button" && $0["button"] as? String == "right" && flag($0["down"]) == true
            }
        }
        #expect(down)
        task.cancel()
        do {
            try await task.value
            Issue.record("the click finished")
        } catch {}
        let tail = Array(server.requests.suffix(2))
        #expect(tail.first?["cmd"] as? String == "vega.button")
        #expect(tail.first?["button"] as? String == "right" && flag(tail.first?["down"]) == false)
        #expect(tail.last?["cmd"] as? String == "vega.key")
        #expect(number(tail.last?["vk"]) == 0xA4 && flag(tail.last?["down"]) == false)
        await line.close()
        server.stop()
    }

    @Test func cancellingADragLetsGoAtTheStart() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let task = Task {
            try await pc.drag(from: CGPoint(x: 0.1, y: 0.2), to: CGPoint(x: 0.7, y: 0.6), hold: 5)
        }
        let down = await waitUntil {
            server.requests.contains {
                $0["cmd"] as? String == "vega.button" && $0["button"] as? String == "left" && flag($0["down"]) == true
            }
        }
        #expect(down)
        task.cancel()
        do {
            try await task.value
            Issue.record("the drag finished")
        } catch {}
        let tail = Array(server.requests.suffix(2))
        #expect(tail.first?["cmd"] as? String == "vega.move")
        #expect(abs((double(tail.first?["x"]) ?? -1) - 0.1) < 0.002)
        #expect(abs((double(tail.first?["y"]) ?? -1) - 0.2) < 0.002)
        #expect(tail.last?["cmd"] as? String == "vega.button")
        #expect(tail.last?["button"] as? String == "left" && flag(tail.last?["down"]) == false)
        await line.close()
        server.stop()
    }

    @Test func aServerHangingUpGivesNoStream() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid(), timeout: 5)
        _ = try await line.begin()
        server.hangUp()
        do {
            try await line.move(x: 0.5, y: 0.5)
            Issue.record("the command went through")
        } catch let error as PilotError {
            guard case .noStream = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        } catch {
            Issue.record("wrong error: \(error)")
        }
        await line.close()
        server.stop()
    }

    @Test func aCommandInFlightWhenTheServerHangsUpGetsNoStream() async throws {
        let server = try FakeServer(pid: getpid()) { _, _ in nil }
        let line = try StreamLine(pid: getpid(), timeout: 5)
        let waiting = Flag()
        let task = Task {
            do {
                _ = try await line.begin()
            } catch let error as PilotError {
                if case .noStream = error { waiting.set() }
            } catch {}
        }
        let got = await waitUntil { server.requests.contains { $0["cmd"] as? String == "vega.begin" } }
        #expect(got)
        server.hangUp()
        await task.value
        #expect(await waitUntil { waiting.value })
        await line.close()
        server.stop()
    }

    @Test func aMiddleSweepWithShiftGivesOrderedCommands() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        let start = server.requests.count
        let points = [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.5, y: 0.45), CGPoint(x: 0.6, y: 0.5)]
        try await pc.sweep(Sweep(points: points, button: .middle), with: ["shift"])
        let sent = Array(server.requests[start...])
        let glide = sent.prefix { $0["cmd"] as? String == "vega.move" }
        #expect(glide.count == 8)
        let rest = Array(sent.dropFirst(8))
        #expect(rest.first?["cmd"] as? String == "vega.key")
        #expect(number(rest.first?["vk"]) == 0xA0 && flag(rest.first?["down"]) == true)
        #expect(rest[1]["cmd"] as? String == "vega.button")
        #expect(rest[1]["button"] as? String == "middle" && flag(rest[1]["down"]) == true)
        let tail = Array(rest.suffix(2))
        #expect(tail.first?["cmd"] as? String == "vega.button")
        #expect(tail.first?["button"] as? String == "middle" && flag(tail.first?["down"]) == false)
        #expect(tail.last?["cmd"] as? String == "vega.key")
        #expect(number(tail.last?["vk"]) == 0xA0 && flag(tail.last?["down"]) == false)
        let moves = rest.dropFirst(2).dropLast(2)
        #expect(moves.count >= 10)
        #expect(moves.allSatisfy { $0["cmd"] as? String == "vega.move" })
        #expect(moves.contains { abs((double($0["x"]) ?? -1) - 0.5) < 0.001 && abs((double($0["y"]) ?? -1) - 0.45) < 0.001 })
        #expect(abs((double(moves.last?["x"]) ?? -1) - 0.6) < 0.001)
        #expect(abs((double(moves.last?["y"]) ?? -1) - 0.5) < 0.001)

        await line.close()
        server.stop()
    }

    @Test func ctrlScrollAndSidewaysScrollGiveOrderedCommands() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        var start = server.requests.count
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), direction: .down, notches: 2, with: ["ctrl"])
        var sent = Array(server.requests[start...].dropFirst(8))
        #expect(sent.map { $0["cmd"] as? String } == ["vega.key", "vega.scroll", "vega.scroll", "vega.key"])
        #expect(number(sent[0]["vk"]) == 0xA2 && flag(sent[0]["down"]) == true)
        #expect(sent[1]["cmd"] as? String == "vega.scroll" && number(sent[1]["amount"]) == -120)
        #expect(sent[2]["cmd"] as? String == "vega.scroll" && number(sent[2]["amount"]) == -120)
        #expect(number(sent[3]["vk"]) == 0xA2 && flag(sent[3]["down"]) == false)

        start = server.requests.count
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), direction: .right, notches: 2, with: [])
        sent = Array(server.requests[start...].dropFirst(8))
        #expect(sent.map { $0["cmd"] as? String } == ["vega.hscroll", "vega.hscroll"])
        #expect(sent.allSatisfy { number($0["amount"]) == 120 })

        start = server.requests.count
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), direction: .left, notches: 1, with: ["shift"])
        sent = Array(server.requests[start...].dropFirst(8))
        #expect(sent.map { $0["cmd"] as? String } == ["vega.key", "vega.hscroll", "vega.key"])
        #expect(number(sent[0]["vk"]) == 0xA0 && flag(sent[0]["down"]) == true)
        #expect(number(sent[1]["amount"]) == -120)
        #expect(number(sent[2]["vk"]) == 0xA0 && flag(sent[2]["down"]) == false)

        await line.close()
        server.stop()
    }

    @Test func turnSendsRelativeMovesWhoseSumIsExact() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        let start = server.requests.count
        try await pc.turn(MouseTurn(dx: 200, dy: -100, seconds: 0.1, button: .right), with: ["alt"])
        let sent = Array(server.requests[start...])
        let kinds = sent.compactMap { $0["cmd"] as? String }
        #expect(kinds.first == "vega.key" && kinds.dropFirst().first == "vega.button")
        #expect(Array(kinds.suffix(2)) == ["vega.button", "vega.key"])
        #expect(number(sent.first?["vk"]) == 0xA4 && flag(sent.first?["down"]) == true)
        #expect(sent[1]["button"] as? String == "right" && flag(sent[1]["down"]) == true)
        #expect(sent[sent.count - 2]["button"] as? String == "right" && flag(sent[sent.count - 2]["down"]) == false)
        #expect(number(sent.last?["vk"]) == 0xA4 && flag(sent.last?["down"]) == false)
        let turns = sent.filter { $0["cmd"] as? String == "vega.turn" }
        #expect(turns.count == sent.count - 4 && turns.count > 1)
        #expect(turns.compactMap { number($0["dx"]) }.reduce(0, +) == 200)
        #expect(turns.compactMap { number($0["dy"]) }.reduce(0, +) == -100)
        #expect(turns.allSatisfy { number($0["dx"]) != 0 || number($0["dy"]) != 0 })
        #expect(turns.allSatisfy { abs(number($0["dx"]) ?? 0) <= 40 && abs(number($0["dy"]) ?? 0) <= 40 })

        await line.close()
        server.stop()
    }

    @Test func aTurnNudgesByThePictureSizeTheStreamGave() async throws {
        let cases: [(Int, Int, CGFloat)] = [(3840, 2160, 0.55), (0, 0, 0.60)]
        for (width, height, expectedX) in cases {
            let server = try FakeServer(pid: getpid()) { request, _ in
                if request["cmd"] as? String == "vega.begin" {
                    return ["ok": true, "width": width, "height": height]
                }
                return ["ok": true]
            }
            let line = try StreamLine(pid: getpid())
            let pc = StreamLinePC(line: line)
            let points = PointBox()
            let reader = Task {
                for await sign in pc.handSigns {
                    if case .move(let point) = sign {
                        points.set(point)
                        break
                    }
                }
            }
            defer { reader.cancel() }
            try await pc.begin()
            try await pc.turn(MouseTurn(dx: 192, dy: 0, seconds: 0.01), with: [])
            #expect(await waitUntil { points.value != nil })
            let point = try #require(points.value)
            #expect(abs(point.x - expectedX) < 0.001, "\(width)x\(height): \(point)")
            #expect(abs(point.y - 0.5) < 0.001)
            await line.close()
            server.stop()
        }
    }

    @Test func rightButtonLongPressGivesOrderedCommands() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        let start = server.requests.count
        try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .right, count: 1, hold: 0.05)
        let sent = Array(server.requests[start...].dropFirst(8))
        #expect(sent.map { $0["cmd"] as? String } == ["vega.button", "vega.button"])
        #expect(sent[0]["button"] as? String == "right" && flag(sent[0]["down"]) == true)
        #expect(sent[1]["button"] as? String == "right" && flag(sent[1]["down"]) == false)

        await line.close()
        server.stop()
    }

    @Test func sideButtonsGoThroughAsBackAndForward() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        var start = server.requests.count
        try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .back, count: 1, hold: 0)
        var sent = Array(server.requests[start...].dropFirst(8))
        #expect(sent.map { $0["cmd"] as? String } == ["vega.button", "vega.button"])
        #expect(sent[0]["button"] as? String == "back" && flag(sent[0]["down"]) == true)
        #expect(sent[1]["button"] as? String == "back" && flag(sent[1]["down"]) == false)

        start = server.requests.count
        try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .forward, count: 1, hold: 0)
        sent = Array(server.requests[start...].dropFirst(8))
        #expect(sent.map { $0["cmd"] as? String } == ["vega.button", "vega.button"])
        #expect(sent[0]["button"] as? String == "forward" && flag(sent[0]["down"]) == true)
        #expect(sent[1]["button"] as? String == "forward" && flag(sent[1]["down"]) == false)

        await line.close()
        server.stop()
    }

    @Test func aPlainLeftDragSendsWhatItDidBefore() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()

        let start = server.requests.count
        try await pc.drag(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.5, y: 0.5), hold: 0)
        let sent = Array(server.requests[start...])
        let glide = sent.prefix { $0["cmd"] as? String == "vega.move" }
        #expect(glide.count == 8)
        let rest = Array(sent.dropFirst(8))
        #expect(rest.first?["cmd"] as? String == "vega.button")
        #expect(rest.first?["button"] as? String == "left" && flag(rest.first?["down"]) == true)
        #expect(rest.last?["cmd"] as? String == "vega.button")
        #expect(rest.last?["button"] as? String == "left" && flag(rest.last?["down"]) == false)
        let path = rest.dropFirst().dropLast()
        #expect((24...40).contains(path.count))
        #expect(path.allSatisfy { $0["cmd"] as? String == "vega.move" })
        #expect(!sent.contains { $0["cmd"] as? String == "vega.key" })
        #expect(rest.filter { $0["cmd"] as? String == "vega.button" }.allSatisfy { $0["button"] as? String == "left" })
        #expect(abs((double(path.last?["x"]) ?? -1) - 0.5) < 0.001)
        #expect(abs((double(path.last?["y"]) ?? -1) - 0.5) < 0.001)

        await line.close()
        server.stop()
    }

    @Test func cancellingASweepReleasesButtonThenKeys() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let start = server.requests.count
        let task = Task {
            try await pc.sweep(Sweep(points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.7, y: 0.6)], button: .middle, hold: 5), with: ["shift"])
        }
        let down = await waitUntil {
            server.requests.contains {
                $0["cmd"] as? String == "vega.button" && $0["button"] as? String == "middle" && flag($0["down"]) == true
            }
        }
        #expect(down)
        let before = Array(server.requests[start...]).compactMap { $0["cmd"] as? String }
        #expect(before.last == "vega.button")
        task.cancel()
        do {
            try await task.value
            Issue.record("the sweep finished")
        } catch {}
        let tail = Array(server.requests.suffix(3))
        #expect(tail[0]["cmd"] as? String == "vega.move")
        #expect(abs((double(tail[0]["x"]) ?? -1) - 0.1) < 0.002)
        #expect(abs((double(tail[0]["y"]) ?? -1) - 0.2) < 0.002)
        #expect(tail[1]["cmd"] as? String == "vega.button")
        #expect(tail[1]["button"] as? String == "middle" && flag(tail[1]["down"]) == false)
        #expect(tail[2]["cmd"] as? String == "vega.key")
        #expect(number(tail[2]["vk"]) == 0xA0 && flag(tail[2]["down"]) == false)
        await line.close()
        server.stop()
    }

    @Test func cancellingACtrlScrollReleasesTheKey() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let task = Task {
            try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), direction: .right, notches: 20, with: ["ctrl"])
        }
        let sent = await waitUntil {
            server.requests.contains { $0["cmd"] as? String == "vega.hscroll" }
        }
        #expect(sent)
        task.cancel()
        do {
            try await task.value
            Issue.record("the scroll finished")
        } catch {}
        let tail = Array(server.requests.suffix(1))
        #expect(tail[0]["cmd"] as? String == "vega.key")
        #expect(number(tail[0]["vk"]) == 0xA2 && flag(tail[0]["down"]) == false)
        await line.close()
        server.stop()
    }

    @Test func cancellingATurnReleasesButtonThenKeys() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let start = server.requests.count
        let task = Task {
            try await pc.turn(MouseTurn(dx: 4000, dy: 0, seconds: 3, button: .right), with: ["alt"])
        }
        let down = await waitUntil {
            server.requests.contains { $0["cmd"] as? String == "vega.turn" }
        }
        #expect(down)
        let before = Array(server.requests[start...]).compactMap { $0["cmd"] as? String }
        #expect(before.first == "vega.key" && before.dropFirst().first == "vega.button" && before.dropFirst(2).first == "vega.turn")
        task.cancel()
        do {
            try await task.value
            Issue.record("the turn finished")
        } catch {}
        let tail = Array(server.requests.suffix(2))
        #expect(tail[0]["cmd"] as? String == "vega.button")
        #expect(tail[0]["button"] as? String == "right" && flag(tail[0]["down"]) == false)
        #expect(tail[1]["cmd"] as? String == "vega.key")
        #expect(number(tail[1]["vk"]) == 0xA4 && flag(tail[1]["down"]) == false)
        await line.close()
        server.stop()
    }

    @Test func cancellingARightLongPressReleasesButtonThenKeys() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        let task = Task {
            try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .right, count: 1, hold: 5, with: ["shift"])
        }
        let down = await waitUntil {
            server.requests.contains {
                $0["cmd"] as? String == "vega.button" && $0["button"] as? String == "right" && flag($0["down"]) == true
            }
        }
        #expect(down)
        task.cancel()
        do {
            try await task.value
            Issue.record("the long press finished")
        } catch {}
        let tail = Array(server.requests.suffix(2))
        #expect(tail[0]["cmd"] as? String == "vega.button")
        #expect(tail[0]["button"] as? String == "right" && flag(tail[0]["down"]) == false)
        #expect(tail[1]["cmd"] as? String == "vega.key")
        #expect(number(tail[1]["vk"]) == 0xA0 && flag(tail[1]["down"]) == false)
        await line.close()
        server.stop()
    }

    @Test func anOlderStreamAppIsToldPlainlyThatItCannot() async throws {
        let server = try FakeServer(pid: getpid()) { request, _ in
            switch request["cmd"] as? String {
            case "vega.begin":
                return ["ok": true, "width": 1920, "height": 1080]
            case "vega.turn", "vega.hscroll":
                return ["ok": false, "error": "Unknown command."]
            case "vega.button":
                let name = request["button"] as? String
                if name == "back" || name == "forward" {
                    return ["ok": false, "error": "button must be left, right or middle."]
                }
                return ["ok": true]
            default:
                return ["ok": true]
            }
        }
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        try await pc.begin()
        func cannot(_ work: () async throws -> Void) async {
            do {
                try await work()
                Issue.record("the old stream app accepted it")
            } catch PilotError.cant(let why) {
                #expect(!why.isEmpty)
            } catch {
                Issue.record("wrong error: \(error)")
            }
        }
        await cannot { try await pc.turn(MouseTurn(dx: 40, dy: 0, seconds: 0.1), with: []) }
        await cannot { try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), direction: .right, notches: 1, with: []) }
        await cannot { try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .back, count: 1, hold: 0) }
        await cannot { try await pc.click(CGPoint(x: 0.5, y: 0.5), button: .forward, count: 1, hold: 0) }
        await line.close()
        server.stop()
    }

    @Test func newCommandsCarryTheirHandSigns() async throws {
        let server = try FakeServer(pid: getpid())
        let line = try StreamLine(pid: getpid())
        let pc = StreamLinePC(line: line)
        let signs = Flag()
        let reader = Task {
            var iterator = pc.handSigns.makeAsyncIterator()
            while let sign = await iterator.next() {
                if case .scroll(_, .right) = sign { signs.set() }
            }
        }
        defer { reader.cancel() }
        try await pc.begin()
        try await pc.scroll(at: CGPoint(x: 0.5, y: 0.5), direction: .right, notches: 1, with: [])
        #expect(await waitUntil { signs.value })
        await line.close()
        server.stop()
    }
}

private func makeJPEG(width: Int, height: Int) throws -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw PilotError.pc("Could not make a test JPEG.") }
    return data as Data
}
