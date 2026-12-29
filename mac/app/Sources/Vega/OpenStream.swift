import AppKit
import CoreGraphics
import VegaKit

/// The stream window on this Mac and where the PC's picture is on the screen. Bounds, owner and layer from the
/// window list need no permission; the window's name would, so it is never read.
@MainActor
enum OpenStream {
    static let bundle = "com.antcloud-clone.stream"

    /// For tests: replaces the lookup of the running stream app.
    static var findApp: (() -> NSRunningApplication?)?

    /// Running, not terminated.
    static var app: NSRunningApplication? {
        if let findApp { return findApp() }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first { !$0.isTerminated }
    }

    static var running: Bool { app != nil }

    /// Where the PC's picture is, in global screen coordinates from the top left of the main display, as Pointer
    /// needs them. nil when the stream's window is not on the screen now (closed, hidden, minimised or another Space).
    static func area() -> CGRect? {
        guard let app else { return nil }
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let owner = Int(app.processIdentifier), windows = raw.compactMap(LayeredWindow.init)
        guard let window = window(of: owner, in: windows) else { return nil }
        return picture(of: window, displays: displays(), menuBar: !Spot.barApart(from: window, of: owner, in: windows) && menuBar, bar: titleBar)
    }

    // MARK: The window and its picture

    /// The stream's main window: its largest window at layer 0 that is on the screen. Small helper windows (under
    /// 300 by 200), covered layers and windows that draw nothing are left out.
    static func window(of owner: Int, in windows: [LayeredWindow]) -> CGRect? {
        windows.filter { $0.owner == owner && $0.layer == 0 && $0.alpha > 0 && $0.bounds.width > 300 && $0.bounds.height > 200 }
            .map(\.bounds)
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// The display the window is mostly on, as in the old StreamPC.
    static func display(for window: CGRect, among displays: [CGRect]) -> CGRect? {
        func shared(_ display: CGRect) -> CGFloat {
            let both = display.intersection(window)
            return both.isNull ? 0 : both.width * both.height
        }
        guard let best = displays.max(by: { shared($0) < shared($1) }), shared(best) > 0 else { return nil }
        return best
    }

    /// Where the PC's picture sits inside the stream's window. A normal window has a title bar above its view; a full
    /// screen window has none (Spot.fills tells the two apart from the window and display sizes and the menu bar, so
    /// no permission is needed). Black bars fill what is left when the window's view is not the picture's 16 to 9.
    static func picture(of window: CGRect, displays: [CGRect], menuBar: Bool, bar: CGFloat) -> CGRect? {
        guard let display = display(for: window, among: displays) else { return nil }
        let top = Spot.fills(window, display, menuBar: menuBar) ? 0 : bar
        // Only what is on the screen can be seen or pointed at.
        let view = CGRect(x: window.minX, y: window.minY + top, width: window.width, height: window.height - top).intersection(display)
        guard view.width > 100, view.height > 100 else { return nil }
        return picture(in: view)
    }

    /// The PC's 16 to 9 picture inside the window's view, laid out as the stream window does it: a view of another
    /// shape has black bars. (Spot.picture does the same for VegaKit, where it is not public.)
    static func picture(in view: CGRect) -> CGRect {
        let width = (view.height * 16 / 9).rounded(.up), height = (view.width * 9 / 16).rounded(.up)
        if height > view.height {
            return CGRect(x: view.minX + ((view.width - width) / 2).rounded(.down), y: view.minY, width: width, height: view.height)
        }
        return CGRect(x: view.minX, y: view.minY + ((view.height - height) / 2).rounded(.down), width: view.width, height: height)
    }

    /// The height of the Mac's title bar on a normal window.
    private static var titleBar: CGFloat {
        NSWindow.frameRect(forContentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: .titled).height - 400
    }

    /// Whether the Mac draws a menu bar now. A zoomed window can be as big as its display and still has one; a full
    /// screen window does not. Owner name, layer and alpha tell, none of which needs a permission.
    private static var menuBar: Bool {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.contains {
            $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow))
                && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
                && $0[kCGWindowOwnerName as String] as? String == "Window Server"
        }
    }

    /// Every active display, in the same global coordinates as the window list.
    private static func displays() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }
}

/// One use of the PC, from the first look to letting go.
@MainActor
final class StreamTurn {
    let pc: StreamLinePC

    /// False while Vega waits for the person's answer: their hand then is not taking over. True at the start.
    var heedsHand: Bool {
        get { engine.heedsHand }
        set { engine.heedsHand = newValue }
    }

    private let engine: StreamEngine

    init(pc: StreamLinePC, engine: StreamEngine) {
        self.pc = pc
        self.engine = engine
    }

    /// Opens a line to the running stream and begins a run. Without a running stream: PilotError.noStream.
    static func begin(hand: @escaping @MainActor () -> Void) async throws -> StreamTurn {
        guard let app = OpenStream.app else { throw PilotError.noStream }
        let line = try StreamLine(pid: app.processIdentifier)
        let pc = StreamLinePC(line: line)
        let engine = StreamEngine(
            hands: pc.handEvents,
            begin: { try await pc.begin() },
            release: { try? await pc.end() },
            close: { await line.close() },
            hand: hand
        )
        do {
            try await engine.begin()
        } catch {
            // Nothing stays open when the stream did not begin.
            await engine.abandon()
            throw error
        }
        return StreamTurn(pc: pc, engine: engine)
    }

    /// Lets go of the PC and closes the line. Safe to call twice, and finishes even when the caller was cancelled.
    func end() async { await engine.end() }
}

/// The parts of a StreamTurn that need no socket: heeding the person's hand, and letting go of the PC once. The
/// pieces are closures, so they can be tried without a stream.
@MainActor
final class StreamEngine {
    /// How long the stream gets to answer before the line is closed anyway.
    static let lettingGo: Duration = .seconds(3)

    /// False while Vega waits for the person's answer: their hand then is not taking over.
    var heedsHand = true

    private let hands: AsyncStream<Void>
    private let beginRun: @MainActor () async throws -> Void
    private let release: @MainActor () async -> Void
    private let close: @MainActor () async -> Void
    private let hand: @MainActor () -> Void
    private var listener: Task<Void, Never>?
    private var ending: Task<Void, Never>?
    private var stopped = false
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        hands: AsyncStream<Void>,
        begin: @escaping @MainActor () async throws -> Void,
        release: @escaping @MainActor () async -> Void,
        close: @escaping @MainActor () async -> Void,
        hand: @escaping @MainActor () -> Void
    ) {
        self.hands = hands
        self.beginRun = begin
        self.release = release
        self.close = close
        self.hand = hand
    }

    /// Begins the run, then listens for the person's hand and heeds it only while heedsHand is true.
    func begin() async throws {
        try await beginRun()
        let hands = self.hands, hand = self.hand
        listener = Task { [weak self] in
            for await _ in hands {
                guard let self, self.heedsHand, !self.stopped else { continue }
                hand()
            }
        }
    }

    /// After a failed begin: closes what was opened before the error goes on.
    func abandon() async {
        stopped = true
        listener?.cancel()
        listener = nil
        await close()
    }

    /// Lets go of the PC and closes the line, in its own task so a cancelled caller still ends the run. Waits no
    /// longer than `lettingGo` for the stream to answer; then closes the line anyway, which lets go there too.
    /// A second call waits for the first; after the first finished it returns at once.
    func end() async {
        stopped = true
        listener?.cancel()
        listener = nil
        if ending == nil {
            let release = self.release, close = self.close
            ending = Task { [weak self] in
                await release()
                await close()
                self?.finish()
            }
        }
        guard !released else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.lettingGo)
            guard let self, !self.released else { return }
            await self.close()
            self.wake()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if released { continuation.resume() } else { waiters.append(continuation) }
        }
    }

    private func finish() {
        released = true
        wake()
    }

    private func wake() {
        let all = waiters
        waiters.removeAll()
        for waiter in all { waiter.resume() }
    }
}
