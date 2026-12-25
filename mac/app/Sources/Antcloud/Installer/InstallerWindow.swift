import AntcloudKit
import AppKit
import SceneKit
import Security

/// Takes the pointer and the keys for the room, and is one big button for VoiceOver.
@MainActor
private final class StageView: SCNView {
    var pressed: ((CGPoint) -> Void)?
    var dragged: ((CGPoint) -> Void)?
    var released: ((CGPoint) -> Void)?
    var moved: ((CGPoint) -> Void)?
    var goOn: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func place(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    override func mouseDown(with event: NSEvent) { pressed?(place(event)) }
    override func mouseDragged(with event: NSEvent) { dragged?(place(event)) }
    override func mouseUp(with event: NSEvent) { released?(place(event)) }
    override func mouseMoved(with event: NSEvent) { moved?(place(event)) }
    override func keyDown(with event: NSEvent) {
        // Space, Return, Enter and the down arrow
        if [49, 36, 76, 125].contains(event.keyCode) { if !event.isARepeat { goOn?() } } else { super.keyDown(with: event) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { goOn?(); return true }
}

/// Installs the app as a small game: push the cartridge in, watch the ant run, press start.
@MainActor
final class InstallerController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private enum Phase { case waiting, inserting, copying, ready, paused, leaving }

    /// Even on a fast Mac the level stays long enough to be seen.
    private static let shortestLevel: CGFloat = 7

    private let stage = InstallerStage(icon: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
    private let chip = Chip()
    private let view = StageView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
    private let hint = NSTextField(labelWithString: "")
    private var window: NSWindow?
    private var clock: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var phase = Phase.waiting { didSet { tell() } }
    private var pull = CGPoint.zero
    private var grab: CGFloat?
    private var part: CGFloat = 0
    private var copied: CGFloat = 0
    private var installed: URL?
    private var work: Task<Void, Never>?
    private var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        view.scene = stage.scene
        view.pointOfView = stage.camera
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 120
        view.rendersContinuously = true
        view.isPlaying = true
        view.pressed = { [weak self] in self?.press(at: $0) }
        view.dragged = { [weak self] in self?.drag(to: $0) }
        view.released = { [weak self] _ in self?.release() }
        view.moved = { [weak self] in self?.lean(to: $0) }
        view.goOn = { [weak self] in self?.goOn() }
        stage.tv.onCoin = { [weak self] in self?.chip.play(.coin) }
        stage.tv.onJump = { [weak self] in self?.chip.play(.jump) }

        hint.font = .systemFont(ofSize: 13, weight: .medium)
        hint.textColor = NSColor(white: 1, alpha: 0.72)
        hint.alignment = .center
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hint.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
        ])
        let terms = NSButton(title: "Antcloud’s terms", target: self, action: #selector(showTerms))
        terms.isBordered = false
        terms.font = .systemFont(ofSize: 12)
        terms.contentTintColor = NSColor(white: 1, alpha: 0.6)
        terms.toolTip = "Opens antcloud.co"
        terms.refusesFirstResponder = true
        terms.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(terms)
        NSLayoutConstraint.activate([
            terms.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            terms.firstBaselineAnchor.constraint(equalTo: hint.firstBaselineAnchor),
        ])

        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Install Antcloud"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        self.window = window
        NSApp.activate()

        let clock = view.displayLink(target: self, selector: #selector(tick(_:)))
        clock.add(to: .main, forMode: .common)
        self.clock = clock
        tell()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        work?.cancel()
        clock?.invalidate()
        chip.stop()
    }

    /// The half copy goes away before the app does.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard phase == .copying, let work else { return .terminateNow }
        work.cancel()
        Task {
            await work.value
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Each picture

    @objc private func tick(_ link: CADisplayLink) {
        let dt = last == 0 ? 0 : min(0.05, link.timestamp - last)
        last = link.timestamp
        switch phase {
        case .waiting where grab == nil && part > 0:
            // Let go too early: it floats back up.
            part = max(0, part - dt * 3)
            stage.setInserted(part)
        case .inserting:
            part = min(1, part + dt * 3.4)
            stage.setInserted(part)
            if part == 1 { begin() }
        case .copying:
            let step = dt / Self.shortestLevel
            stage.tv.progress = min(installed == nil ? min(copied, 0.96) : 1, stage.tv.progress + step)
            if stage.tv.progress >= 1 { finish() }
        default:
            break
        }
        stage.step(dt, pull: calm ? .zero : pull, floats: phase == .waiting && grab == nil && part == 0)
    }

    private func tell() {
        let words = switch phase {
        case .waiting: "Drag the cartridge into the console, or press Space"
        case .inserting, .copying: ""
        case .ready: "Antcloud is in your Applications folder. Click or press Space to start"
        case .paused: "Click or press Space to try again"
        case .leaving: ""
        }
        hint.stringValue = words
        view.setAccessibilityLabel(phase == .waiting ? "Install Antcloud" : phase == .copying ? "Installing Antcloud" : words)
        if phase != .waiting, phase != .inserting {
            NSAccessibility.post(element: view, notification: .layoutChanged)
        }
    }

    // MARK: The hand

    private func overCartridge(_ point: CGPoint) -> Bool {
        view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue]).contains { hit in
            sequence(first: hit.node, next: \.parent).contains { $0 === stage.cartridge }
        }
    }

    private func press(at point: CGPoint) {
        switch phase {
        case .waiting where overCartridge(point):
            grab = point.y + part * 170
            NSCursor.closedHand.set()
            chip.play(.pickUp)
        case .copying, .ready, .paused:
            goOn()
        default:
            break
        }
    }

    private func drag(to point: CGPoint) {
        guard phase == .waiting, let grab else { return }
        part = max(0, min(1, (grab - point.y) / 170))
        stage.setInserted(part)
        // The last bit goes in by itself, as a real one does.
        if part > 0.72 { insert() }
    }

    private func release() {
        guard phase == .waiting, grab != nil else { return }
        // A click without a drag is enough.
        if part < 0.02 || part > 0.45 { insert() }
        grab = nil
        NSCursor.arrow.set()
    }

    private func lean(to point: CGPoint) {
        pull = CGPoint(x: (point.x / view.bounds.width) * 2 - 1, y: -((point.y / view.bounds.height) * 2 - 1))
        guard phase == .waiting else { return }
        (overCartridge(point) ? NSCursor.openHand : .arrow).set()
    }

    private func goOn() {
        switch phase {
        case .waiting: insert()
        case .copying: stage.tv.jump()
        case .ready: leave()
        case .paused: begin()
        default: break
        }
    }

    // MARK: Installing

    private func insert() {
        grab = nil
        NSCursor.arrow.set()
        phase = .inserting
    }

    private func begin() {
        let first = phase == .inserting
        phase = .copying
        if first { stage.switchOn() }
        chip.play(.insert)
        stage.look(at: .television, seconds: calm ? 0.2 : 1.5)
        stage.tv.progress = 0
        stage.tv.show = .level
        copied = 0

        let mine = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        guard !others.contains(where: { $0.processIdentifier != mine }) else {
            pause(["ANTCLOUD IS OPEN.", "QUIT IT FIRST."])
            return
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let installer = AppInstaller(
            source: Bundle.main.bundleURL,
            folders: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
            verify: { Self.isWhole($0) }
        )
        let report: @Sendable (Double) -> Void = { [weak self] done in
            Task { @MainActor in
                guard let self else { return }
                self.copied = max(self.copied, CGFloat(done))
            }
        }
        work = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try installer.run(progress: report) }
            }.cancellableValue
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let place): self.installed = place
            case .failure(let error): self.pause(Self.words(for: error))
            }
        }
    }

    /// The signature covers every file, so a damaged copy never gets into place.
    private nonisolated static func isWhole(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let all = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, all, nil) == errSecSuccess
    }

    private static func words(for error: Error) -> [String] {
        switch error as? InstallError {
        case .noSpace(let needed): ["NOT ENOUGH ROOM ON THIS MAC.", "IT NEEDS \(needed) MB."]
        case .notAllowed: ["THIS MAC DOES NOT LET YOU", "ADD APPS. ASK ITS OWNER."]
        case .oldCopyStays: ["AN OLD ANTCLOUD IS IN THE WAY.", "MOVE IT FROM APPLICATIONS", "TO THE BIN."]
        case .damaged: ["THE COPY IS NOT COMPLETE.", "IF IT HAPPENS AGAIN, GET", "A NEW COPY OF THE FILE."]
        case .failed(let text): ["THAT DID NOT WORK.", String(text.uppercased().prefix(44))]
        case nil: ["THAT DID NOT WORK."]
        }
    }

    private func pause(_ lines: [String]) {
        phase = .paused
        stage.tv.show = .message(lines)
        chip.play(.pause)
    }

    private func finish() {
        phase = .ready
        stage.tv.show = .ready(coins: stage.tv.coins)
        stage.celebrate()
        chip.play(.clear)
    }

    /// Through the glass, and the installed app opens where this one was.
    private func leave() {
        guard let installed else { return }
        phase = .leaving
        chip.play(.start)
        stage.look(at: .inside, seconds: calm ? 0.2 : 0.9)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = calm ? 0.2 : 0.95
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window?.animator().alphaValue = 0
        }
        let configuration = NSWorkspace.OpenConfiguration()
        // Both have the same name for macOS, so say that a second one is wanted
        configuration.createsNewApplicationInstance = true
        configuration.arguments = AppDelegate.replacing(ProcessInfo.processInfo.processIdentifier)
        Task {
            try? await Task.sleep(for: .seconds(calm ? 0.2 : 0.8))
            do {
                _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: configuration)
                NSApp.terminate(nil)
            } catch {
                NSWorkspace.shared.activateFileViewerSelecting([installed])
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func showTerms() {
        NSWorkspace.shared.open(URL(string: "https://antcloud.co/terms-and-conditions")!)
    }

    private func buildMenu() {
        let bar = NSMenu()
        let item = bar.addItem(withTitle: "", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit Antcloud", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        NSApp.mainMenu = bar
    }
}

private extension Task where Failure == Never {
    /// The value, passing a cancellation on to the work.
    var cancellableValue: Success {
        get async { await withTaskCancellationHandler { await value } onCancel: { cancel() } }
    }
}
