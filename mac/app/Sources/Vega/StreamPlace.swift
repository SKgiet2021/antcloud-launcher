import AppKit
import Observation
import VegaKit

/// Where the stream window is right now. Vega's bar, icon and hands follow it and show nowhere else.
@MainActor @Observable final class StreamPlace {
    static let shared = StreamPlace()

    /// The stream window's frame in AppKit's screen coordinates. Nil while it is closed, minimized, hidden or on another desktop.
    private(set) var frame: CGRect?
    /// The part of `frame` that shows the PC's picture, without title bar and black bars.
    private(set) var picture: CGRect?

    /// Told after `frame` or `picture` changed, so the bar and the icon can move with the window.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    /// For tests: replaces the lookup of the running stream app.
    @ObservationIgnored static var findApp: (() -> NSRunningApplication?)?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var screenObserver: NSObjectProtocol?

    init() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in names {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundle = app?.bundleIdentifier
                let pid = app?.processIdentifier ?? 0
                Task { @MainActor in
                    // The second display has the stream's bundle id, but it is not the window Vega follows.
                    if bundle == StreamProcess.bundleIdentifier,
                       StreamProcess.isSecondDisplay(pid: pid) || StreamProcess.wasSecondDisplay(pid: pid) {
                        return
                    }
                    self?.refresh()
                }
            })
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    isolated deinit {
        timer?.invalidate()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// Stops looking while Vega is off: the timer stops and the notifications do nothing.
    func pause() {
        paused = true
        stopTimer()
    }

    /// Looks again and keeps looking while the stream runs.
    func resume() {
        paused = false
        refresh()
    }

    /// Looks at the stream's window now. While the stream runs, a light timer keeps looking four times a second; when
    /// it is gone the timer stops and only the workspace notifications bring this back.
    func refresh() {
        guard !paused else { return }
        let app = Self.findApp?() ?? StreamProcess.mainStream()
        if app != nil { startTimer() } else { stopTimer() }
        // Nothing to ask the window list when the stream does not run or has no window on the screen.
        let found: (frame: CGRect, picture: CGRect?)? = app.flatMap { running in
            let windows = Self.windows()
            guard Self.window(of: Int(running.processIdentifier), in: windows) != nil else { return nil }
            return Self.locate(
                pid: Int(running.processIdentifier),
                windows: windows,
                mainHeight: Self.mainHeight,
                displays: Self.displays(),
                menuBar: Self.menuBar,
                bar: Self.titleBar
            )
        }
        let newFrame = found?.frame, newPicture = found?.picture
        var changed = false
        if newFrame != frame { frame = newFrame; changed = true }
        if newPicture != picture { picture = newPicture; changed = true }
        if changed { onChange?() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Where the window is, without a screen

    /// Where a stream window is, in AppKit's coordinates and in CoreGraphics' ones.
    /// `windows` and `displays` are as the window list and the display list give them: from the top left of the main
    /// display, y going down. AppKit starts from its bottom left, y going up, so y is measured down from its top.
    nonisolated static func locate(pid: Int?, windows: [LayeredWindow], mainHeight: CGFloat, displays: [CGRect], menuBar: @autoclosure () -> Bool, bar: CGFloat) -> (frame: CGRect, picture: CGRect?)? {
        guard let pid, let cg = window(of: pid, in: windows) else { return nil }
        let frame = appKit(from: cg, mainHeight: mainHeight)
        let picture = picture(of: cg, displays: displays, menuBar: !Spot.barApart(from: cg, of: pid, in: windows) && menuBar(), bar: bar).map { appKit(from: $0, mainHeight: mainHeight) }
        return (frame, picture)
    }

    /// The stream's main window: its largest window at layer 0 that is on the screen. Small helper windows (under
    /// 300 by 200), covered layers and windows that draw nothing are left out. Never reads a window's title.
    nonisolated static func window(of owner: Int, in windows: [LayeredWindow]) -> CGRect? {
        windows.filter { $0.owner == owner && $0.layer == 0 && $0.alpha > 0 && $0.bounds.width > 300 && $0.bounds.height > 200 }
            .map(\.bounds)
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// The display the window is mostly on.
    nonisolated static func display(for window: CGRect, among displays: [CGRect]) -> CGRect? {
        func shared(_ display: CGRect) -> CGFloat {
            let both = display.intersection(window)
            return both.isNull ? 0 : both.width * both.height
        }
        guard let best = displays.max(by: { shared($0) < shared($1) }), shared(best) > 0 else { return nil }
        return best
    }

    /// Where the PC's picture sits inside the stream's window. A normal window has a title bar above its view; a full
    /// screen window has none. Black bars fill what is left when the view is not 16 to 9, as the stream lays it out.
    nonisolated static func picture(of window: CGRect, displays: [CGRect], menuBar: @autoclosure () -> Bool, bar: CGFloat) -> CGRect? {
        guard let display = display(for: window, among: displays) else { return nil }
        let top = Spot.fills(window, display, menuBar: menuBar()) ? 0 : bar
        // Only what is on the screen can be seen.
        let view = CGRect(x: window.minX, y: window.minY + top, width: window.width, height: window.height - top).intersection(display)
        guard view.width > 100, view.height > 100 else { return nil }
        return picture(in: view)
    }

    /// The PC's 16 to 9 picture inside the window's view, centred, with black bars beside it or above and below it.
    nonisolated static func picture(in view: CGRect) -> CGRect {
        let width = (view.height * 16 / 9).rounded(.up), height = (view.width * 9 / 16).rounded(.up)
        if height > view.height {
            return CGRect(x: view.minX + ((view.width - width) / 2).rounded(.down), y: view.minY, width: width, height: view.height)
        }
        return CGRect(x: view.minX, y: view.minY + ((view.height - height) / 2).rounded(.down), width: view.width, height: height)
    }

    /// A rectangle from CoreGraphics' window list (top left of the main display, y down) in AppKit's screen
    /// coordinates (bottom left of the main display, y up). Works the same on any other screen beside the main one.
    nonisolated static func appKit(from cg: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: cg.minX, y: mainHeight - cg.maxY, width: cg.width, height: cg.height)
    }

    // MARK: What the system says now

    private static func windows() -> [LayeredWindow] {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return raw.compactMap(LayeredWindow.init)
    }

    /// The height of the main display in points, where AppKit's y starts.
    private static var mainHeight: CGFloat {
        if let first = NSScreen.screens.first { return first.frame.height }
        return CGDisplayBounds(CGMainDisplayID()).height
    }

    /// Every active display, in the same coordinates as the window list.
    private static func displays() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// Whether the Mac draws a menu bar now, which tells a full-screen stream window from a zoomed one.
    nonisolated private static var menuBar: Bool {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.contains {
            $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow))
                && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
                && $0[kCGWindowOwnerName as String] as? String == "Window Server"
        }
    }

    /// The height of the Mac's title bar on a normal window.
    private static let titleBar: CGFloat = {
        NSWindow.frameRect(forContentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: .titled).height - 400
    }()
}
