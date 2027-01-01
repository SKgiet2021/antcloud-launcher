import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
import UniformTypeIdentifiers
@testable import VegaKit

private let closeScreen = CGSize(width: 1280, height: 720)

private func closeSight(controls: ControlList? = nil, thumb: [UInt8]? = nil, jpeg: Data = Data()) -> Sight {
    var seen = Sight(jpeg: jpeg, size: closeScreen, words: [], thumb: thumb ?? [UInt8](repeating: 128, count: 64 * 36))
    seen.controls = controls
    return seen
}

private func closeView(controls: ControlList? = nil, thumb: [UInt8]? = nil, jpeg: Data = Data(), marked: Data = Data(), sightJpeg: Data? = nil, source: CGImage? = nil) -> AgentView {
    let seen = closeSight(controls: controls, thumb: thumb, jpeg: sightJpeg ?? jpeg)
    return AgentView(jpeg: marked, marks: [], window: controls?.window, sight: seen, windows: [], closeUp: nil, source: source)
}

private func closeControl(_ id: Int, _ box: CGRect, enabled: Bool = true) -> Control {
    Control(id: id, kind: "button", name: "B\(id)", box: box, enabled: enabled)
}

private func closeImage(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    draw(ctx)
    return ctx.makeImage()!
}

private func closeJpeg(_ image: CGImage, quality: Double = 0.9) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

private func closeDecoded(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

private func closePixels(_ image: CGImage) -> [UInt8] {
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return bytes
}

private func closePixel(_ image: CGImage, x: Double, y: Double) -> (r: Int, g: Int, b: Int) {
    let bytes = closePixels(image)
    let px = min(image.width - 1, max(0, Int(Double(image.width) * x)))
    let py = min(image.height - 1, max(0, Int(Double(image.height) * y)))
    let i = (py * image.width + px) * 4
    return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
}

private func closeContains(_ outer: CGRect, _ inner: CGRect, slack: CGFloat = 1e-6) -> Bool {
    outer.minX <= inner.minX + slack && outer.minY <= inner.minY + slack
        && outer.maxX >= inner.maxX - slack && outer.maxY >= inner.maxY - slack
}

private func closeInsideScreen(_ r: CGRect, slack: CGFloat = 1e-6) -> Bool {
    r.minX >= -slack && r.minY >= -slack && r.maxX <= 1 + slack && r.maxY <= 1 + slack
}

// MARK: - Area

@Test func closeUpAreaShowsTheWholeSmallDialog() {
    let dialog = ControlList(window: "Save", all: [
        closeControl(1, CGRect(x: 0.38, y: 0.35, width: 0.24, height: 0.20)),
    ])
    let view = closeView(controls: dialog)
    let r = AgentCloseUp.area(view: view, previous: nil, focus: nil)
    let area = r!
    #expect(area.width >= 0.45 - 1e-9 && area.height >= 0.40 - 1e-9)
    #expect(area.width <= 0.62 + 1e-9 && area.height <= 0.62 + 1e-9)
    #expect(closeInsideScreen(area))
    #expect(closeContains(area, CGRect(x: 0.38, y: 0.35, width: 0.24, height: 0.20)))
    // The dialog has room to its edges.
    #expect(area.minX < 0.38 && area.maxX > 0.62 && area.minY < 0.35 && area.maxY > 0.55)
}

@Test func closeUpAreaShowsAWholeDialogThatFitsTheMaximum() {
    let dialogBox = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.45)
    let dialog = ControlList(window: "Dialog", all: [closeControl(1, dialogBox)])
    let view = closeView(controls: dialog)
    let area = AgentCloseUp.area(view: view, previous: nil, focus: nil)!
    #expect(closeContains(area, dialogBox))
    #expect(area.width <= 0.62 + 1e-9 && area.height <= 0.62 + 1e-9)
    #expect(closeInsideScreen(area))

    // A dialog exactly as large as the maximum is still shown whole.
    let largest = CGRect(x: 0.19, y: 0.19, width: 0.62, height: 0.62)
    let fits = closeView(controls: ControlList(window: "Largest", all: [closeControl(1, largest)]))
    let maxArea = AgentCloseUp.area(view: fits, previous: nil, focus: nil)!
    #expect(closeContains(maxArea, largest))
    #expect(closeInsideScreen(maxArea))
}

@Test func closeUpAreaAroundAFieldAtTheEdgeStaysInsideTheScreen() {
    let view = closeView(controls: ControlList(window: "Form", all: [
        closeControl(1, CGRect(x: 0.9, y: 0.45, width: 0.1, height: 0.06)),
    ]))
    for focus in [CGPoint(x: 0.97, y: 0.5), CGPoint(x: 0.01, y: 0.02), CGPoint(x: 0.5, y: 0.98)] {
        let area = AgentCloseUp.area(view: view, previous: nil, focus: focus)!
        #expect(closeInsideScreen(area))
        #expect(area.contains(focus))
        #expect(area.width >= 0.45 - 1e-9 && area.height >= 0.40 - 1e-9)
        #expect(area.width <= 0.62 + 1e-9 && area.height <= 0.62 + 1e-9)
    }
    // A focus in the middle keeps the target well away from the edge.
    let middle = AgentCloseUp.area(view: view, previous: nil, focus: CGPoint(x: 0.5, y: 0.5))!
    #expect(middle.midX == 0.5 && middle.midY == 0.5)
    #expect(middle.width == 0.45 && middle.height == 0.40)
}

@Test func closeUpAreaIsNilForAWholeScreenApp() {
    let whole = ControlList(window: "Full", all: [
        closeControl(1, CGRect(x: 0.01, y: 0.01, width: 0.98, height: 0.95)),
    ])
    let view = closeView(controls: whole)
    #expect(AgentCloseUp.area(view: view, previous: nil, focus: nil) == nil)
}

@Test func closeUpAreaIsNilWithoutControlsOrFocusOrChange() {
    let bare = closeView()
    #expect(AgentCloseUp.area(view: bare, previous: nil, focus: nil) == nil)

    // Nothing changed since the previous picture: falls back to the front window, or nil without controls.
    let dialog = ControlList(window: "Dialog", all: [closeControl(1, CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2))])
    let withControls = closeView(controls: dialog)
    #expect(AgentCloseUp.area(view: withControls, previous: withControls, focus: nil) != nil)
    #expect(AgentCloseUp.area(view: bare, previous: bare, focus: nil) == nil)
}

@Test func closeUpAreaUsesACompactChangedRegionAndFocusWins() {
    let old = closeView()
    var thumb = [UInt8](repeating: 128, count: 64 * 36)
    for y in 20..<25 {
        for x in 30..<41 { thumb[y * 64 + x] = 20 }
    }
    let changed = closeView(thumb: thumb)
    let area = AgentCloseUp.area(view: changed, previous: old, focus: nil)!
    let region = CGRect(x: 30.0 / 64, y: 20.0 / 36, width: 11.0 / 64, height: 5.0 / 36)
    #expect(closeContains(area, region))
    #expect(closeInsideScreen(area))
    #expect(area.width >= 0.45 - 1e-9 && area.height >= 0.40 - 1e-9)

    // With a focus the place just used wins over the changed region.
    let focused = AgentCloseUp.area(view: changed, previous: old, focus: CGPoint(x: 0.1, y: 0.9))!
    #expect(focused.contains(CGPoint(x: 0.1, y: 0.9)))
    #expect(!focused.contains(CGPoint(x: region.midX, y: region.midY)))
}

@Test func closeUpAreaIgnoresAChangedRegionThatIsNotCompact() {
    let dialog = ControlList(window: "Dialog", all: [closeControl(1, CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.1))])
    let old = closeView(controls: dialog)
    var thumb = [UInt8](repeating: 128, count: 64 * 36)
    thumb[1 * 64 + 1] = 0
    thumb[34 * 64 + 62] = 0
    let spread = closeView(controls: dialog, thumb: thumb)
    let area = AgentCloseUp.area(view: spread, previous: old, focus: nil)!
    // The whole screen changed: show the front window instead.
    #expect(closeContains(area, CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.1)))
    #expect(area.width < 0.5 && area.height < 0.5)

    let noControls = closeView(thumb: thumb)
    let oldBare = closeView()
    #expect(AgentCloseUp.area(view: noControls, previous: oldBare, focus: nil) == nil)
}

// MARK: - Picture

@Test func closeUpHasNoPinkNumbersAndIgnoresTheMarkedPicture() {
    let pink = closeImage(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 140.0 / 255.0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    }
    let gray = closeImage(width: 1280, height: 720) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    }
    let view = closeView(marked: closeJpeg(pink), sightJpeg: closeJpeg(gray))
    let data = AgentCloseUp.closeUp(view: view, previous: nil, focus: CGPoint(x: 0.5, y: 0.5))!
    let image = closeDecoded(data)!
    let bytes = closePixels(image)
    var pinkCount = 0
    for i in stride(from: 0, to: bytes.count, by: 4) {
        let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
        if r > 170, g < 100, b > 70 { pinkCount += 1 }
    }
    #expect(pinkCount == 0)
    let middle = closePixel(image, x: 0.5, y: 0.5)
    #expect(abs(middle.r - middle.g) < 30 && abs(middle.g - middle.b) < 30 && middle.r > 180)
}

@Test func closeUpUsesTheSharpRawPictureAndNeverUpscales() {
    // Left half green, right half blue, at the full stream size.
    let raw = closeImage(width: 1600, height: 900) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0.7, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 900))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 800, y: 0, width: 800, height: 900))
    }
    let red = closeImage(width: 640, height: 360) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
    }
    let view = closeView(sightJpeg: closeJpeg(red), source: raw)
    let data = AgentCloseUp.closeUp(view: view, previous: nil, focus: CGPoint(x: 0.75, y: 0.5))!
    let image = closeDecoded(data)!
    // 0.45 of 1600 px from the raw picture, not 0.45 of the shrunken 640 px copy.
    #expect(image.width == 720)
    let middle = closePixel(image, x: 0.5, y: 0.5)
    #expect(middle.b > 120 && middle.r < 90 && middle.g < 90)

    // A small picture is not blown up to 1280.
    let small = closeImage(width: 800, height: 600) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
    }
    let smallData = AgentCloseUp.render(small, area: CGRect(x: 0.275, y: 0.3, width: 0.45, height: 0.40))!
    let smallImage = closeDecoded(smallData)!
    #expect(smallImage.width == 360)
    #expect(smallImage.height == 240)
}

@Test func closeUpStaysUnderTwoHundredFiftyKilobytesAnd1280Wide() {
    // Busy noise is the worst case for JPEG size.
    let w = 2400, h = 1350
    var seed: UInt32 = 123456789
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    for i in stride(from: 0, to: bytes.count, by: 4) {
        seed = seed &* 1664525 &+ 1013904223
        bytes[i] = UInt8(truncatingIfNeeded: seed >> 16)
        bytes[i + 1] = UInt8(truncatingIfNeeded: seed >> 8)
        bytes[i + 2] = UInt8(truncatingIfNeeded: seed)
        bytes[i + 3] = 255
    }
    let noisy: CGImage = bytes.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
    let controls = ControlList(window: "Noise", all: [
        closeControl(1, CGRect(x: 0.21, y: 0.21, width: 0.58, height: 0.58)),
    ])
    let view = closeView(controls: controls, source: noisy)
    let data = AgentCloseUp.closeUp(view: view, previous: nil, focus: nil)!
    #expect(data.count <= 250_000)
    let image = closeDecoded(data)!
    #expect(image.width <= 1280)
    #expect(image.width > 100)
}

// MARK: - Wire

private func closeParse(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func closeParts(_ data: Data) -> [[String: Any]]? {
    let root = closeParse(data)
    let turn = ((root?["clientContent"] as? [String: Any])?["turns"] as? [[String: Any]])?.first
    guard let parts = turn?["parts"] as? [[String: Any]] else { return nil }
    return Array(parts.dropFirst())
}

@Test func wireAnswerWritesWholeFirstThenCloseUpAndOnePartWithoutCloseUp() throws {
    let picture = Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9])
    let close = Data([0xFF, 0xD8, 4, 5, 6, 7, 0xFF, 0xD9])
    let both = LiveWire.resultTurn(result: "Clicked.", when: "WHEN_IDLE", picture: picture, closeUp: close)
    let parts = try #require(both.flatMap(closeParts))
    #expect(parts.count == 2)
    let first = try #require(parts[0]["inlineData"] as? [String: Any])
    let second = try #require(parts[1]["inlineData"] as? [String: Any])
    #expect(first["mimeType"] as? String == "image/jpeg")
    #expect(second["mimeType"] as? String == "image/jpeg")
    #expect(first["data"] as? String == picture.base64EncodedString())
    #expect(second["data"] as? String == close.base64EncodedString())

    let one = LiveWire.resultTurn(result: "Clicked.", when: "WHEN_IDLE", picture: picture, closeUp: nil)
    #expect(one == LiveWire.resultTurn(result: "Clicked.", when: "WHEN_IDLE", picture: picture))
    let only = try #require(one.flatMap(closeParts))
    #expect(only.count == 1)
    #expect((only[0]["inlineData"] as? [String: Any])?["data"] as? String == picture.base64EncodedString())

    let none = LiveWire.answer(id: "c3", name: "plan", result: "Done.")
    let response = try #require(((closeParse(none)?["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first)
    #expect(response["parts"] == nil)
    #expect(LiveWire.resultTurn(result: "Done.", when: "WHEN_IDLE", picture: nil) == nil)
}

// MARK: - Desk

@MainActor private final class CloseUpDeskBox {
    var sent: [(id: String, name: String, result: String, when: String, picture: Data?, closeUp: Data?)] = []
    var parsed: [String: AgentCall] = [:]
    var beginReply = AgentReply(text: "Started.", jpeg: Data([1]), closeUp: Data([11]))
    var actReply: @MainActor (AgentStep) -> AgentReply = { _ in AgentReply(text: "Acted.", jpeg: Data([3]), closeUp: Data([13])) }
    weak var desk: AgentDesk?

    var app: AgentApp {
        AgentApp(
            begin: { [self] _ in beginReply },
            act: { [self] step, _ in actReply(step) },
            finish: { _, _, _ in }
        )
    }
}

@MainActor private func closeDesk(_ box: CloseUpDeskBox) -> AgentDesk {
    let desk = AgentDesk(app: box.app) { id, name, result, when, picture, closeUp in
        box.sent.append((id, name, result, when, picture, closeUp))
    }
    desk.read = { _, arguments in
        guard let key = arguments["key"], let call = box.parsed[key] else { throw PilotError.brain("bad call") }
        return call
    }
    desk.wordWait = .milliseconds(50)
    box.desk = desk
    return desk
}

@MainActor private func closeCall(_ desk: AgentDesk, _ box: CloseUpDeskBox, _ id: String, _ call: AgentCall) {
    box.parsed[id] = call
    let name: String
    switch call {
    case .plan: name = "plan"
    case .act: name = "act"
    case .finish: name = "finish"
    }
    desk.call(id: id, name: name, arguments: ["key": id])
}

@MainActor private func closeUntil(_ what: @MainActor () -> Bool) async throws {
    let start = ContinuousClock.now
    while !what() {
        if ContinuousClock.now - start > .seconds(5) { throw PilotError.cant("waited too long") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@Test @MainActor func deskAnswerNamesTheCloseUpAndSendsBothPictures() async throws {
    let box = CloseUpDeskBox(), desk = closeDesk(box)
    desk.ownerSpoke()
    closeCall(desk, box, "p", .plan(wish: "Write a note", todo: ["Write it"]))
    try await closeUntil { box.sent.count == 1 }
    #expect(box.sent[0].picture == Data([1]))
    #expect(box.sent[0].closeUp == Data([11]))
    let front = "Picture 1 is the whole screen. Picture 2 is a close-up of the front window: read small text, fields and ticks there."
    #expect(box.sent[0].result.contains(front))

    let step = AgentStep(see: "the screen", point: 1, act: .click(mark: 2, double: false, right: false))
    closeCall(desk, box, "a1", .act(step))
    try await closeUntil { box.sent.count == 2 }
    #expect(box.sent[1].picture == Data([3]))
    #expect(box.sent[1].closeUp == Data([13]))
    let place = "Picture 1 is the whole screen. Picture 2 is a close-up of the place you just used: read small text, fields and ticks there."
    #expect(box.sent[1].result.components(separatedBy: place).count == 2)
    #expect(!place.contains("\n"))

    box.actReply = { _ in AgentReply(text: "Stepped.", jpeg: Data([4])) }
    closeCall(desk, box, "a2", .act(step))
    try await closeUntil { box.sent.count == 3 }
    #expect(box.sent[2].picture == Data([4]))
    #expect(box.sent[2].closeUp == nil)
    #expect(!box.sent[2].result.contains("Picture 2"))
}

@Test @MainActor func deskReconnectResendsPictureAndCloseUpTogether() async throws {
    let box = CloseUpDeskBox(), desk = closeDesk(box)
    desk.ownerSpoke()
    closeCall(desk, box, "p", .plan(wish: "Write a note", todo: ["Write it"]))
    try await closeUntil { box.sent.count == 1 }
    desk.reconnecting()
    closeCall(desk, box, "f", .finish(done: true, proof: "Nothing is on the screen.", say: "Nothing there.", checks: ["Nothing"]))
    try await closeUntil { box.sent.count == 2 }
    #expect(box.sent[1].id == "f")
    #expect(box.sent[1].picture == Data([1]))
    #expect(box.sent[1].closeUp == Data([11]))
    #expect(box.sent[1].result.contains("Picture 2 is a close-up of the front window"))
}

// MARK: - Live wire reconnect

private final class CloseUpServer: @unchecked Sendable {
    struct Message: Sendable {
        let connection: Int
        let text: String
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "vega-closeup-test-server")
    private var listener: NWListener?
    private var connections: [Int: NWConnection] = [:]
    private var nextConnection = 0
    private var port: UInt16?
    private var startFailure: String?
    private var _messages: [Message] = []

    func start() async throws -> UInt16 {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(queue) { _, _ in NWProtocolWebSocket.Response(status: .accept, subprotocol: nil) }
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let listener = try NWListener(using: params, on: .any)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let value = listener.port?.rawValue { lock.withLock { port = value } }
            case .failed(let error):
                lock.withLock { startFailure = String(describing: error) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(5) {
            if let value = lock.withLock({ port }) { return value }
            if let why = lock.withLock({ startFailure }) { throw PilotError.cant("Test server failed: \(why)") }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PilotError.cant("The test server did not start.")
    }

    private func accept(_ connection: NWConnection) {
        let index = lock.withLock { () -> Int in
            let index = nextConnection
            nextConnection += 1
            connections[index] = connection
            return index
        }
        connection.start(queue: queue)
        receive(connection, index: index)
    }

    private func receive(_ connection: NWConnection, index: Int) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if meta?.opcode == .text || meta?.opcode == .binary {
                    let text = String(decoding: data, as: UTF8.self)
                    lock.withLock { _messages.append(Message(connection: index, text: text)) }
                }
            }
            if error == nil { receive(connection, index: index) }
        }
    }

    func send(_ text: String, to connection: Int = 0) {
        let socket = lock.withLock { connections[connection] }
        guard let socket else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "live-message", metadata: [meta])
        socket.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    func messages(on connection: Int) -> [Message] {
        lock.withLock { _messages.filter { $0.connection == connection } }
    }

    func stop() {
        let closing = lock.withLock { () -> [NWConnection] in
            listener?.cancel()
            listener = nil
            let all = Array(connections.values)
            connections.removeAll()
            return all
        }
        for socket in closing { socket.cancel() }
    }
}

private final class CloseUpEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [LiveEvent] = []
    private var _done = false
    private var _failure: String?

    func add(_ event: LiveEvent) { lock.withLock { _events.append(event) } }
    func finish(_ error: (any Error)?) {
        lock.withLock {
            if let error { _failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            _done = true
        }
    }
    func snapshot() -> (events: [LiveEvent], done: Bool, failure: String?) {
        lock.withLock { (_events, _done, _failure) }
    }
}

private func closeCollect(_ stream: AsyncThrowingStream<LiveEvent, any Error>, into log: CloseUpEvents) -> Task<Void, Never> {
    Task {
        do {
            for try await event in stream { log.add(event) }
            log.finish(nil)
        } catch {
            log.finish(error)
        }
    }
}

private func closePoll(_ check: @Sendable () -> Bool) async throws {
    let start = ContinuousClock.now
    while !check() {
        if start.duration(to: .now) > .seconds(10) { throw PilotError.cant("The test waited too long.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func closeResponses(_ messages: [CloseUpServer.Message], skipping skip: Int) -> [[String: Any]] {
    messages.dropFirst(skip).compactMap { closeParse(Data($0.text.utf8))?["toolResponse"] as? [String: Any] }
        .flatMap { ($0["functionResponses"] as? [[String: Any]]) ?? [] }
}

@Test func liveReconnectReplayKeepsBothPictures() async throws {
    let server = CloseUpServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = CloseUpEvents()
    let reader = closeCollect(stream, into: log)
    defer { reader.cancel() }

    try await closePoll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    try await closePoll { log.snapshot().events.contains(.ready) }

    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-1"},"goAway":{"timeLeft":"50s"}}"#, to: 0)
    try await closePoll { log.snapshot().events.contains(.reconnecting) }
    try await closePoll { server.messages(on: 1).count >= 1 }

    let picture = Data([1, 2, 3])
    let close = Data([4, 5, 6])
    await talk.answer(id: "a1", name: "act", result: "one", when: "WHEN_IDLE", picture: picture, closeUp: close)
    await talk.answer(id: "a2", name: "act", result: "two", when: "WHEN_IDLE")
    server.send(#"{"setupComplete":{}}"#, to: 1)
    try await closePoll { closeResponses(server.messages(on: 1), skipping: 1).count >= 2 }

    let sent = closeResponses(server.messages(on: 1), skipping: 1)
    #expect(sent.compactMap { $0["id"] as? String } == ["a1", "a2"])
    #expect(sent[0]["parts"] == nil)
    let parts = try #require(closeParts(Data(server.messages(on: 1)[2].text.utf8)))
    #expect(parts.count == 2)
    #expect((parts[0]["inlineData"] as? [String: Any])?["data"] as? String == picture.base64EncodedString())
    #expect((parts[1]["inlineData"] as? [String: Any])?["data"] as? String == close.base64EncodedString())
    #expect(sent[1]["parts"] == nil)

    await talk.close()
    try await closePoll { log.snapshot().done }
    #expect(log.snapshot().failure == nil)
}

@Test func liveReconnectDropsAndKeepsTheCloseUpWithItsPicture() async throws {
    let server = CloseUpServer()
    let port = try await server.start()
    defer { server.stop() }
    let url = URL(string: "ws://127.0.0.1:\(port)/ws")!
    let talk = try LiveTalk(key: "key", instructions: "Be the voice.", tools: [], url: url)
    let stream = await talk.start()
    let log = CloseUpEvents()
    let reader = closeCollect(stream, into: log)
    defer { reader.cancel() }

    try await closePoll { server.messages(on: 0).count == 1 }
    server.send(#"{"setupComplete":{}}"#, to: 0)
    try await closePoll { log.snapshot().events.contains(.ready) }

    server.send(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-2"},"goAway":{"timeLeft":"50s"}}"#, to: 0)
    try await closePoll { log.snapshot().events.contains(.reconnecting) }
    try await closePoll { server.messages(on: 1).count >= 1 }

    let oldPicture = Data([1, 1]), oldClose = Data([2, 2])
    let newPicture = Data([3, 3]), newClose = Data([4, 4])
    await talk.answer(id: "a1", name: "act", result: "one", when: "WHEN_IDLE", picture: oldPicture, closeUp: oldClose)
    await talk.answer(id: "a2", name: "act", result: "two", when: "WHEN_IDLE")
    await talk.answer(id: "a3", name: "act", result: "three", when: "WHEN_IDLE", picture: newPicture, closeUp: newClose)
    server.send(#"{"setupComplete":{}}"#, to: 1)
    try await closePoll { closeResponses(server.messages(on: 1), skipping: 1).count >= 3 }

    let sent = closeResponses(server.messages(on: 1), skipping: 1)
    #expect(sent.compactMap { $0["id"] as? String } == ["a1", "a2", "a3"])
    #expect(sent[0]["parts"] == nil)
    #expect(sent[1]["parts"] == nil)
    #expect(sent[2]["parts"] == nil)
    try await closePoll { server.messages(on: 1).count >= 5 }
    #expect(server.messages(on: 1).count == 5)
    let parts = try #require(closeParts(Data(server.messages(on: 1)[4].text.utf8)))
    #expect(parts.count == 2)
    #expect((parts[0]["inlineData"] as? [String: Any])?["data"] as? String == newPicture.base64EncodedString())
    #expect((parts[1]["inlineData"] as? [String: Any])?["data"] as? String == newClose.base64EncodedString())

    await talk.close()
    try await closePoll { log.snapshot().done }
    #expect(log.snapshot().failure == nil)
}

// MARK: - Conversation

private final class CloseUpLine: LiveLine, @unchecked Sendable {
    struct Answer: Sendable {
        let id: String
        let picture: Data?
        let closeUp: Data?
    }

    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<LiveEvent, any Error>.Continuation
    let stream: AsyncThrowingStream<LiveEvent, any Error>
    private var _answers: [Answer] = []

    init() {
        (stream, continuation) = AsyncThrowingStream<LiveEvent, any Error>.makeStream()
    }

    func start() async -> AsyncThrowingStream<LiveEvent, any Error> { stream }
    func send(sound: Data) async {}
    func tell(_ text: String) async {}
    func answer(id: String, name: String, result: String, when: String) async {}
    func answer(id: String, name: String, result: String, when: String, picture: Data?) async {}
    func answer(id: String, name: String, result: String, when: String, picture: Data?, closeUp: Data?) async {
        lock.withLock { _answers.append(Answer(id: id, picture: picture, closeUp: closeUp)) }
    }
    func close() async {}
    func push(_ event: LiveEvent) { continuation.yield(event) }

    var answers: [Answer] { lock.withLock { _answers } }
}

@Test @MainActor func conversationPassesTheCloseUpToTheLine() async throws {
    let line = CloseUpLine()
    let reply = AgentReply(text: "Started.", jpeg: Data([1, 2]), closeUp: Data([3, 4]))
    let conversation = Conversation(line: line, app: Conversation.App(), quiet: .seconds(300), patience: .milliseconds(50), agent: AgentApp(begin: { _ in reply }))
    let task = Task { await conversation.run() }
    line.push(.ready)
    line.push(.heard("please open the folder"))
    line.push(.call(id: "p1", name: "plan", arguments: ["wish": "Open the folder", "todo": "[\"Open the folder\"]"]))
    try await closeUntil { !line.answers.isEmpty }
    let answer = try #require(line.answers.first)
    #expect(answer.id == "p1")
    #expect(answer.picture == Data([1, 2]))
    #expect(answer.closeUp == Data([3, 4]))
    conversation.end()
    await task.value
}

// MARK: - AgentHand

private final class CloseUpPC: PC, @unchecked Sendable {
    func look() async throws -> CGImage { throw PilotError.pc("no picture") }
    func click(_ point: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {}
    func hover(_ point: CGPoint) async throws {}
    func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {}
    func scroll(at point: CGPoint, down: Bool, notches: Int) async throws {}
    func type(_ text: String) async throws {}
    func press(_ keys: KeyPress) async throws {}
    func hold(_ keys: KeyPress, seconds: Double) async throws {}
}

private final class CloseUpSource: @unchecked Sendable {
    let view: AgentView
    init(_ view: AgentView) { self.view = view }
    func next() -> AgentView { view }
}

@Test func agentHandTakesAFrontWindowCloseUpOnPlanAndTheUsedPlaceAfterAClick() async throws {
    let raw = closeImage(width: 1600, height: 900) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0.7, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 900))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 800, y: 0, width: 800, height: 900))
    }
    let dialog = ControlList(window: "Dialog", all: [
        closeControl(1, CGRect(x: 0.1, y: 0.35, width: 0.15, height: 0.05)),
        closeControl(2, CGRect(x: 0.1, y: 0.45, width: 0.15, height: 0.05)),
    ])
    let mark = AgentMark(number: 1, kind: "button", name: "Play", box: CGRect(x: 0.7, y: 0.55, width: 0.1, height: 0.05))
    let seen = closeSight(controls: dialog)
    let view = AgentView(jpeg: Data(), marks: [mark], window: "Dialog", sight: seen, windows: [], closeUp: nil, source: raw)
    let source = CloseUpSource(view)
    var timings = AgentHand.Timings()
    timings.settleFirst = 0.001; timings.settleAgain = 0.001; timings.settleAll = 0.02; timings.settlePoll = 0.002
    let hand = AgentHand(
        pc: CloseUpPC(), helper: nil,
        on: { _ in }, approve: { _, _ in true },
        lookAt: { _, _ in source.next() },
        changed: { _, _ in false },
        now: { Date() },
        timings: timings
    )

    // The first look of plan gets the front window from its controls.
    let first = try await hand.look()
    let planData = try #require(first.closeUp)
    let planImage = try #require(closeDecoded(planData))
    #expect(planImage.width == 720)
    let planMiddle = closePixel(planImage, x: 0.5, y: 0.5)
    #expect(planMiddle.g > 120 && planMiddle.r < 80 && planMiddle.b < 80)

    // After clicking mark 1 the close-up shows the place just used.
    let result = try await hand.perform(AgentStep(see: "the dialog", point: 1, act: .click(mark: 1, double: false, right: false)))
    #expect(result.end == .did)
    let actData = try #require(result.view?.closeUp)
    let actImage = try #require(closeDecoded(actData))
    #expect(actImage.width == 720)
    let actMiddle = closePixel(actImage, x: 0.5, y: 0.5)
    #expect(actMiddle.b > 120 && actMiddle.r < 80 && actMiddle.g < 80)
}
