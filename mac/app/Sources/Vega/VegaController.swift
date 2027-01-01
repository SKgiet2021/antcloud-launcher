import AppKit
import Carbon.HIToolbox
import Observation
import os
import SwiftUI
import VegaKit

/// A bar that floats over the stream window, the full-screen stream included.
@MainActor final class BarPanel: NSPanel {
    /// True while the bar may take the keyboard: the bar seat. In the shared seat clicks still reach the bar,
    /// but the keyboard stays with the window that had it.
    var mayType = true
    /// Command-W in the bar hides it, as its Hide button does.
    var onClose: (() -> Void)?
    /// The window the bar lives over now, which it may not leave.
    var home: CGRect?
    /// Drives the short scale and fade when the bar folds into the icon and back.
    let flip = Flip(shown: true)

    override var canBecomeKey: Bool { mayType }

    convenience init(model: Model) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 660, height: 54), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // The window follows the bar's own size. AppKit doesn't do that by itself for a panel like this.
        let host = NSHostingView(rootView: FlipBox(flip: flip) { Bar(model: model).fixedSize() }.onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] in self?.fit($0) })
        host.sizingOptions = []
        contentView = host
    }

    /// Grows upwards: its foot stays where it is, unless the top would leave the window it lives over or the screen.
    private func fit(_ size: CGSize) {
        guard size.height > 0, size != frame.size else { return }
        var new = NSRect(origin: frame.origin, size: size)
        if let top = home?.maxY ?? screen?.visibleFrame.maxY, new.maxY > top { new.origin.y = top - size.height }
        if let bottom = home?.minY, new.origin.y < bottom { new.origin.y = bottom }
        setFrame(new, display: true)
    }

    /// Escape is left to the bar itself. Command-W hides the bar, and Command-Q quits Antcloud as its menu item does.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if keys == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "w" {
                onClose?()
                return true
            }
            if key == "q" {
                NSApp.terminate(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Where the bar or the small icon sits inside the window it lives over: 0 to 1 from left to right and from bottom
/// to top. Kept this way, a place stays where it was put when the window moves or changes size, and inside it.
struct PanelAnchor: Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat

    /// Bottom middle of the window: where a bar with no saved place goes.
    static let bottomMiddle = PanelAnchor(x: 0.5, y: 0)
    /// The right-hand side, a little above the foot: where the icon waits until it is put somewhere else.
    static let lowerRight = PanelAnchor(x: 1, y: 0.12)

    init(x: CGFloat, y: CGFloat) {
        self.x = x.isFinite ? min(1, max(0, x)) : 0.5
        self.y = y.isFinite ? min(1, max(0, y)) : 0
    }

    /// The origin for a panel of this size in `window`, wholly inside it. A window smaller than the panel centres it.
    nonisolated func origin(of size: CGSize, in window: CGRect) -> CGPoint {
        let across = window.width - size.width, up = window.height - size.height
        let px = across >= 0 ? window.minX + x * across : window.midX - size.width / 2
        let py = up >= 0 ? window.minY + y * up : window.midY - size.height / 2
        return CGPoint(x: px.rounded(), y: py.rounded())
    }

    /// The place of a panel in `rect` inside `window`. A place hanging over an edge is brought back inside.
    nonisolated static func of(_ rect: CGRect, in window: CGRect) -> PanelAnchor {
        func share(_ offset: CGFloat, _ room: CGFloat) -> CGFloat {
            guard room > 0 else { return 0.5 }
            return min(1, max(0, offset / room))
        }
        return PanelAnchor(
            x: share(rect.minX - window.minX, window.width - rect.width),
            y: share(rect.minY - window.minY, window.height - rect.height)
        )
    }
}

/// Which app is in front, as the place rule needs it.
enum FrontApp: Equatable, Sendable { case stream, antcloud, other }

/// Vega inside Antcloud: the bar, the voice and the work on the PC, switched on and off by the settings.
@MainActor
public final class VegaController {
    /// Where the bar was last put, relative to the window it lives over, kept between starts.
    static let placeKey = "vegaBarPlace"
    /// Where the small icon was last put, the same way.
    static let bubbleKey = "vegaBubblePlace"
    private nonisolated static let relativePrefix = "rel:"

    private var settings: VegaSettings
    private let keys: VegaKeys
    private var supply: Supply?
    private var model: Model?
    private var panel: BarPanel?
    private var bubble: BubblePanel?
    private var hotKey: HotKey?
    /// The talk's own key: there only while a live talk is open, so it can never bring the bar up or put it away.
    private var muteKey: HotKey?
    private var muteKeyTried = false
    /// One press may come twice, from macOS and passed on by the stream: it must never unmute again by itself.
    private var mutePressedAt: ContinuousClock.Instant?
    /// Shows the row for a moment after the mute key when the bar was away; never takes the keyboard.
    private var muteFlash: Task<Void, Never>?
    private var flashing = false
    /// Put away: as the small round icon, or because Vega is off. A task or a talk goes on unseen; the bar returns
    /// when it needs an answer.
    private var hidden = true
    /// Put away as the icon in the corner of the window Vega lives over.
    private var shrunk = false
    private var placed = false
    /// Switched off: the task that is still letting go of the PC must not bring the bar back.
    private var ended = false
    private var shutDown = false
    private var shutdownTask: Task<Void, Never>?
    private var holding: Task<Void, Never>?
    private var holdingElsewhere = false
    private var barAnchor = PanelAnchor.bottomMiddle
    private var bubbleAnchor = PanelAnchor.lowerRight
    private var loadedBar = false
    private var loadedBubble = false
    /// Once per waiting question, so the Dock asks for the person only once.
    private var attentionAsked = false
    /// The bar should take the keyboard as soon as it is seen (show, the shortcut, a waiting question).
    private var keyWhenShown = false
    /// Bumped with every change between bar and icon, so a late fade-out does nothing.
    private var motion = 0
    private var moveObserver: NSObjectProtocol?
    private var resizeObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var passObserver: NSObjectProtocol?
    private var mutePassObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var watchesPlace = false

    public var openSettings: () -> Void = {}
    public var quickAnswer: (String) async -> QuickAnswer? = { _ in nil }
    public var pressQuick: (Int) -> Void = { _ in }
    /// A notification of the app, for when Vega has something to tell and no talk is open.
    public var notify: (String, String) async -> Bool = { _, _ in false }

    public init(settings: VegaSettings, keys: VegaKeys) {
        self.settings = settings
        self.keys = keys
        // Nothing else is made here: starting Antcloud costs nothing until the bar is really used.
        if settings.enabled { registerHotKey() }
        passObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.antcloud-clone.vega-shortcut"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.passedOn() }
        }
        mutePassObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.antcloud-clone.vega-mute-shortcut"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.mutePassedOn() }
        }
    }

    isolated deinit {
        muteFlash?.cancel()
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let passObserver { DistributedNotificationCenter.default().removeObserver(passObserver) }
        if let mutePassObserver { DistributedNotificationCenter.default().removeObserver(mutePassObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        if watchesPlace {
            StreamPlace.shared.pause()
            StreamPlace.shared.onChange = nil
        }
    }

    // MARK: Settings

    public var isOn: Bool { settings.enabled }
    /// A task is running.
    public var busy: Bool { model?.busy ?? false }

    public func update(_ settings: VegaSettings) {
        self.settings = settings
        supply?.update(settings)
        model?.settingsChanged()
        syncMuteKey()
        if settings.enabled {
            // Turning on only makes the key work; the bar stays away until it is asked for.
            if hotKey == nil { registerHotKey() }
        } else {
            turnOff()
        }
    }

    /// Off: the key is gone, task, talk and dictation stop, and the bar and icon go away. Turning on does not open the bar.
    private func turnOff() {
        hotKey = nil
        muteKey = nil
        muteKeyTried = false
        cancelFlash()
        ended = true
        stop()
        model?.muteShortcut = false
        rememberBarPlace()
        hidden = true
        shrunk = false
        keyWhenShown = false
        hidePanels()
        if watchesPlace { StreamPlace.shared.pause() }
    }

    /// Stops the task, a talk and dictation.
    public func stop() {
        holding?.cancel()
        holding = nil
        model?.stopEverything()
        syncMuteKey()
    }

    // MARK: Showing

    public func show() {
        guard settings.enabled, !shutDown else { return }
        cancelFlash()
        let model = ensureModel()
        let fromIcon = shrunk
        hidden = false
        shrunk = false
        ended = false
        // While a task or a talk goes on, the keyboard stays with the stream.
        panel?.mayType = !model.busy && model.talkLine == nil || model.waits
        StreamPlace.shared.resume()
        keyWhenShown = true
        if fromIcon { expandFromIcon() } else { updatePlace() }
        model.findHelper()
    }

    public func ask(_ words: String, as ask: VegaAsk) -> String? {
        guard settings.enabled else { return "Vega is off. Turn it on in Settings, Vega." }
        guard !shutDown else { return "I'm closing." }
        show()
        return ensureModel().give(words, as: ask)
    }

    /// The person wants the bar out of the way: it becomes the small round icon, which waits in the corner.
    private func hide() {
        guard settings.enabled, !shutDown, !ended, let panel, model != nil else {
            hidePanels()
            return
        }
        cancelFlash()
        hidden = true
        shrunk = true
        keyWhenShown = false
        rememberBarPlace()
        guard let home = currentHome() else {
            hidePanels()
            return
        }
        motion += 1
        let token = motion
        panel.flip.shown = false
        if reduceMotion {
            panel.orderOut(nil)
            panel.flip.shown = true
            presentBubble(in: home, animated: false, token: token)
            return
        }
        presentBubble(in: home, animated: true, token: token)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, self.motion == token, self.shrunk else { return }
            self.panel?.orderOut(nil)
            self.panel?.flip.shown = true
        }
    }

    /// Opens the bar again from the small icon, growing out of it while the icon fades away.
    private func expandFromIcon() {
        guard settings.enabled, !shutDown, let bubble else { return }
        guard let home = currentHome() else {
            hidePanels()
            return
        }
        motion += 1
        let token = motion
        bubble.flip.shown = false
        if reduceMotion {
            bubble.orderOut(nil)
            presentBar(in: home, animated: false, token: token)
            return
        }
        presentBar(in: home, animated: true, token: token)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, self.motion == token, !self.shrunk, !self.hidden else { return }
            self.bubble?.orderOut(nil)
            self.bubble?.flip.shown = false
        }
    }

    /// Makes the model, its supply, the bar and the icon at the first real use: show, the hot key or ask.
    @discardableResult
    private func ensureModel() -> Model {
        if let model { return model }
        let supply = Supply(settings: settings, keys: keys)
        self.supply = supply
        let model = Model(supply: supply)
        model.openSettings = { [weak self] in self?.openSettings() }
        model.quickAnswer = { [weak self] words in
            guard let self else { return nil }
            return await self.quickAnswer(words)
        }
        model.pressQuick = { [weak self] index in self?.pressQuick(index) }
        model.notify = { [weak self] title, body in _ = await self?.notify(title, body) }
        model.onSeat = { [weak self] seat in self?.seatChanged(seat) }
        model.onHide = { [weak self] in self?.hide() }
        self.model = model

        let panel = BarPanel(model: model)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onClose = { [weak self] in self?.model?.hide() }
        self.panel = panel

        let bubble = BubblePanel(model: model)
        bubble.onOpen = { [weak self] in self?.show() }
        bubble.onMoved = { [weak self] in self?.bubbleMoved(save: false) }
        bubble.onDropped = { [weak self] in self?.bubbleMoved(save: true) }
        self.bubble = bubble

        // Moving the bar by hand or by its growing keeps its place, relative to the window it lives over.
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.barMoved() }
        }
        // Its content growing or shrinking changes how its place relates to the window, even when its foot stays.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.barMoved() }
        }
        // When screens come or go, the bar must not stay outside every screen.
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updatePlace() }
        }
        // Vega is seen only while the stream or Antcloud itself is in front, on the desktop that is here now.
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.updatePlace() }
            })
        }
        // Antcloud's own window moving, changing size or going away moves the bar with it.
        for name in [
            NSWindow.didMoveNotification, NSWindow.didResizeNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
            NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
        ] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.object as? NSWindow).map(ObjectIdentifier.init)
                Task { @MainActor in self?.windowChanged(id) }
            })
        }
        StreamPlace.shared.onChange = { [weak self] in self?.updatePlace() }
        watchesPlace = true
        watchModel()
        return model
    }

    // MARK: The seats

    /// What a change of seat does to the bar: who may type, whether it takes the keyboard when shown,
    /// whether it comes out of hiding or the icon, and whether the keyboard goes back to the window that had it.
    struct SeatMove: Equatable {
        let mayType: Bool
        let keyWhenShown: Bool
        let show: Bool
        let fromIcon: Bool
        let handBack: Bool
    }

    /// The bar seat takes the keyboard; the shared seat gives it back; the free seat may be clicked into
    /// but never takes the keyboard by itself, since what the owner types then is meant for the PC.
    nonisolated static func seatMove(_ seat: Model.Seat, hidden: Bool, shrunk: Bool) -> SeatMove {
        switch seat {
        case .bar:
            return SeatMove(mayType: true, keyWhenShown: true, show: true, fromIcon: shrunk, handBack: false)
        case .shared:
            return SeatMove(mayType: false, keyWhenShown: false, show: false, fromIcon: false, handBack: !hidden && !shrunk)
        case .free:
            return SeatMove(mayType: true, keyWhenShown: false, show: false, fromIcon: false, handBack: false)
        }
    }

    /// The bar seat has the keyboard; the shared seat keeps the bar in front and clickable but gives the keyboard back.
    private func seatChanged(_ seat: Model.Seat) {
        guard settings.enabled, !shutDown, !ended, let panel else { return }
        let move = Self.seatMove(seat, hidden: hidden, shrunk: shrunk)
        panel.mayType = move.mayType
        keyWhenShown = move.keyWhenShown
        if move.show {
            // The bar seat: a waiting question or approval opens the bar from the icon by itself.
            cancelFlash()
            hidden = false
            shrunk = false
            if move.fromIcon { expandFromIcon() } else { updatePlace() }
            return
        }
        if seat == .shared {
            guard !hidden, !shrunk else { return }
            guard currentHome() != nil else {
                updatePlace()
                return
            }
            guard panel.isVisible else { return }
            // Going out for an instant and back without becoming key is what really hands the keyboard back to the
            // window that had it. A non-activating panel that only stays in front would keep the keyboard where it was
            // taken, so the old order out and in again is still needed.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
            return
        }
        // The free seat leaves the bar as it is: an icon stays the icon, and a shown bar stays in front without
        // becoming key. A hidden one follows the usual place rules.
        guard !hidden, !shrunk else {
            updatePlace()
            return
        }
        if panel.isVisible { panel.orderFrontRegardless() } else { updatePlace() }
    }

    // MARK: The key

    /// The mute shortcut lives only while a live talk is open, and never after Vega is off or closing.
    nonisolated static func muteShortcutNeeded(talkOpen: Bool, enabled: Bool, ended: Bool, shutDown: Bool) -> Bool {
        enabled && !ended && !shutDown && talkOpen
    }

    private func registerHotKey() {
        hotKey = nil
        // macOS may refuse it, for example when another app has it; the rest of Vega still works.
        hotKey = HotKey(
            signature: 0x5645_4741,
            key: kVK_Space,
            modifiers: controlKey | optionKey,
            pressed: { [weak self] in self?.keyDown() },
            released: { [weak self] in self?.keyUp() }
        )
    }

    /// Registers the mute key when a talk opens and lets it go when the talk ends, however it ends.
    private func syncMuteKey() {
        let wanted = Self.muteShortcutNeeded(
            talkOpen: model?.talkLine != nil, enabled: settings.enabled, ended: ended, shutDown: shutDown
        )
        if wanted {
            if !muteKeyTried {
                muteKeyTried = true
                // Refused, for example because another app has it: the button still works, without the key named.
                muteKey = HotKey(
                    signature: 0x5645_4741,
                    key: kVK_ANSI_M,
                    modifiers: controlKey | optionKey,
                    pressed: { [weak self] in self?.muteKeyPressed() }
                )
            }
        } else {
            muteKeyTried = false
            muteKey = nil
        }
        let live = muteKey != nil
        if model?.muteShortcut != live { model?.muteShortcut = live }
    }

    /// The mute key: it only ever mutes or unmutes the microphone, never shows or hides the bar.
    private func muteKeyPressed() {
        guard settings.enabled, !shutDown, !ended, let model, model.talkLine != nil else { return }
        if let last = mutePressedAt, .now - last < .milliseconds(250) { return }
        mutePressedAt = .now
        model.toggleMute()
        announce(MuteWords.announcement(muted: model.muted))
        if panel?.isVisible != true { flashBarBriefly() }
    }

    /// A quick press that the stream had and passed on, like the Space key's.
    private func mutePassedOn() {
        guard settings.enabled, !shutDown else { return }
        muteKeyPressed()
    }

    private func announce(_ text: String) {
        let element: Any = panel.map { $0 as Any } ?? NSApp as Any
        NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func cancelFlash() {
        flashing = false
        muteFlash?.cancel()
        muteFlash = nil
    }

    /// The owner pressed the mute key while the bar was away: show its row for about a second and a half,
    /// without taking the keyboard from the stream, then put it back as it was.
    private func flashBarBriefly() {
        guard settings.enabled, !shutDown, !ended, let panel, model != nil else { return }
        guard !flashing else { return }
        let wasHidden = hidden, wasShrunk = shrunk, wasMayType = panel.mayType
        guard let home = currentHome() ?? (StreamPlace.shared.frame ?? antcloudMainWindow()?.frame)?.insetBy(dx: 14, dy: 14) else { return }
        flashing = true
        motion += 1
        let token = motion
        hidden = false
        shrunk = false
        keyWhenShown = false
        panel.mayType = false
        move(panel, anchor: &barAnchor, loaded: &loadedBar, saved: Self.placeKey, in: home)
        panel.flip.shown = true
        panel.orderFrontRegardless()
        bubble?.orderOut(nil)
        bubble?.flip.shown = false
        muteFlash?.cancel()
        muteFlash = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.flashing, self.motion == token else { return }
            self.flashing = false
            self.muteFlash = nil
            guard self.settings.enabled, !self.shutDown, !self.ended, let model = self.model,
                  model.talkLine != nil, !model.waits, self.panel?.isKeyWindow != true else { return }
            if wasShrunk {
                self.hide()
            } else if wasHidden {
                self.hidden = true
                self.shrunk = false
                self.hidePanels()
            } else {
                self.hidden = false
                self.shrunk = false
                self.panel?.mayType = wasMayType
                self.updatePlace()
            }
        }
    }

    /// A short press shows, hides or stops. Held down, it listens until the key is let go.
    private func keyDown() {
        guard settings.enabled, !shutDown else { return }
        ensureModel()
        holding?.cancel()
        let elsewhere = !Self.frontmostIsOurs || currentHome() == nil
        holdingElsewhere = elsewhere
        holding = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.holding = nil
            // A conversation already has the microphone; holding the keys does nothing new.
            guard self.model?.talkLine == nil else { return }
            if elsewhere {
                self.bringToFront()
                self.recheckSoon()
            }
            if self.panel?.isVisible != true { self.show() }
            self.model?.listen()
        }
    }

    private func keyUp() {
        guard settings.enabled, !shutDown else { return }
        if let short = holding {
            short.cancel()
            holding = nil
            if let model {
                if holdingElsewhere { bringToFrontAndShow() } else { toggle(model) }
            }
        } else {
            model?.endListening()
        }
    }

    /// A quick press that the stream had and passed on. Its release is not known, so it never listens.
    private func passedOn() {
        guard settings.enabled, !shutDown, holding == nil else { return }
        let model = ensureModel()
        if Self.frontmostIsOurs, currentHome() != nil { toggle(model) } else { bringToFrontAndShow() }
    }

    private func toggle(_ model: Model) {
        if shrunk {
            // The shortcut opens the bar from the icon.
            show()
        } else if hidden, !model.busy || model.waits {
            show()
        } else if model.listening {
            model.endListening()
        } else if model.busy {
            model.stop()
        } else if model.talkLine != nil {
            model.endTalking()
        } else if panel?.isVisible == true, panel?.isKeyWindow == true {
            model.hide()
        } else {
            show()
        }
    }

    /// Pressed in another app: the stream comes to the front, or Antcloud's own window when no stream runs, and the
    /// bar is shown there for typing.
    private func bringToFrontAndShow() {
        bringToFront()
        show()
        recheckSoon()
    }

    /// Brings the stream in front, or Antcloud's own window when no stream runs.
    private func bringToFront() {
        if let stream = OpenStream.app, stream.activationPolicy == .regular {
            stream.unhide()
            if !stream.activate(from: .current, options: [.activateAllWindows]) {
                Self.openRunningApp(stream.bundleURL)
            }
            return
        }
        if let window = antcloudMainWindow() { window.makeKeyAndOrderFront(nil) }
        NSApp.activate()
        Self.openRunningApp(Bundle.main.bundleURL)
    }

    private static func openRunningApp(_ url: URL?) {
        // Started from a plain build folder there is no app to open.
        guard let url, url.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// Looks once more a moment later, for an app or a Space that took a moment to come to the front.
    private func recheckSoon() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !self.shutDown else { return }
            self.updatePlace()
        }
    }

    // MARK: Where the bar is

    /// The window the bar and the icon live over now: the stream window while it is on screen and the stream or
    /// Antcloud is in front; otherwise Antcloud's own main window while no stream window is on screen and Antcloud is
    /// in front. Nil where Vega must stay hidden.
    nonisolated static func home(stream: CGRect?, antcloud: CGRect?, front: FrontApp) -> CGRect? {
        guard front != .other else { return nil }
        if let stream { return stream }
        return front == .antcloud ? antcloud : nil
    }

    /// Reads a saved place of the bar or the icon. New places are kept relative to the window, as "rel:x,y". Places
    /// saved before that were whole screen frames; they are kept where they were inside `window`, never outside it.
    nonisolated static func savedAnchor(_ saved: String?, in window: CGRect, size: CGSize) -> PanelAnchor? {
        guard let saved, !saved.isEmpty else { return nil }
        if saved.hasPrefix(relativePrefix) {
            let parts = saved.dropFirst(relativePrefix.count).split(separator: ",")
            guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]), x.isFinite, y.isFinite else { return nil }
            return PanelAnchor(x: CGFloat(x), y: CGFloat(y))
        }
        // An older, absolute place.
        let rect = NSRectFromString(saved)
        guard rect.width > 0, rect.height > 0, rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        return PanelAnchor.of(CGRect(origin: rect.origin, size: size), in: window)
    }

    nonisolated static func savedText(_ anchor: PanelAnchor) -> String {
        "\(relativePrefix)\(anchor.x),\(anchor.y)"
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Which app is in front. A click on Vega's own nonactivating panel leaves the app that was in front there, or
    /// makes this one frontmost; both are places where the bar belongs.
    private static func frontApp() -> FrontApp {
        guard let front = NSWorkspace.shared.frontmostApplication else { return .antcloud }
        return frontApp(
            frontBundle: front.bundleIdentifier,
            frontPid: front.processIdentifier,
            streamPid: OpenStream.app?.processIdentifier,
            ownPid: ProcessInfo.processInfo.processIdentifier,
            secondDisplay: StreamProcess.isSecondDisplay(pid: front.processIdentifier)
        )
    }

    /// What the app in front means for the bar. Only the main stream counts as the stream. The second display
    /// has the same bundle id; it counts as a window of ours, so the bar stays over the main stream's window
    /// (or Antcloud's own) instead of going away as if the owner had left.
    nonisolated static func frontApp(frontBundle: String?, frontPid: Int32, streamPid: Int32?, ownPid: Int32, secondDisplay: Bool) -> FrontApp {
        if let streamPid, streamPid == frontPid { return .stream }
        if frontBundle == StreamProcess.bundleIdentifier {
            // Another process of the stream's bundle: the second display.
            return secondDisplay ? .antcloud : .stream
        }
        if frontPid == ownPid { return .antcloud }
        return .other
    }

    private static var frontmostIsOurs: Bool {
        let front = frontApp()
        return front == .stream || front == .antcloud
    }

    /// Antcloud's own main window, while it is on screen in the active Space. Never one of Vega's panels.
    private func antcloudMainWindow() -> NSWindow? {
        NSApp.windows.first { window in
            window.isVisible && !window.isMiniaturized && window.isOnActiveSpace
                && !(window is NSPanel) && !(window is BarPanel) && !(window is BubblePanel)
                && window.styleMask.contains(.titled) && window.styleMask.contains(.resizable)
                && window.frame.width > 0 && window.frame.height > 0
        }
    }

    /// The window Vega may be seen over now, or nil where she must stay hidden.
    private func currentHome() -> CGRect? {
        // A little air, so neither the bar nor the icon sticks to the window's edge.
        Self.home(stream: StreamPlace.shared.frame, antcloud: antcloudMainWindow()?.frame, front: Self.frontApp())?.insetBy(dx: 14, dy: 14)
    }

    /// Puts the bar or the icon where it lives now, or takes both away. Runs whenever the window it lives over
    /// changes, another app comes to the front, or a screen comes or goes.
    private func updatePlace() {
        defer { askForAttention() }
        guard settings.enabled, !shutDown, !ended, model != nil, let panel, let bubble else {
            hidePanels()
            return
        }
        guard let home = currentHome(), !(hidden && !shrunk) else {
            hidePanels()
            return
        }
        if shrunk {
            if panel.isVisible {
                panel.orderOut(nil)
                panel.flip.shown = true
            }
            if bubble.isVisible {
                move(bubble, anchor: &bubbleAnchor, loaded: &loadedBubble, saved: Self.bubbleKey, in: home)
                bubble.flip.shown = true
            } else {
                presentBubble(in: home, animated: false, token: motion)
            }
        } else {
            if bubble.isVisible {
                bubble.orderOut(nil)
                bubble.flip.shown = false
            }
            if panel.isVisible {
                move(panel, anchor: &barAnchor, loaded: &loadedBar, saved: Self.placeKey, in: home)
                if keyWhenShown {
                    keyWhenShown = false
                    frontBar(key: true)
                }
            } else {
                presentBar(in: home, animated: false, token: motion)
            }
        }
    }

    /// Takes both away without forgetting the state they are in; they come back as they were.
    private func hidePanels() {
        motion += 1
        panel?.orderOut(nil)
        bubble?.orderOut(nil)
        panel?.home = nil
        panel?.flip.shown = true
        bubble?.flip.shown = false
    }

    /// Puts a panel at its remembered place in `home`, reading the saved place the first time.
    private func move(_ window: NSWindow, anchor: inout PanelAnchor, loaded: inout Bool, saved: String, in home: CGRect) {
        if !loaded {
            anchor = Self.savedAnchor(UserDefaults.standard.string(forKey: saved), in: home, size: window.frame.size) ?? (window is BubblePanel ? .lowerRight : .bottomMiddle)
            loaded = true
        }
        let origin = anchor.origin(of: window.frame.size, in: home)
        if window.frame.origin != origin { window.setFrameOrigin(origin) }
        if let panel = window as? BarPanel { panel.home = home }
    }

    /// Gives the bar the keyboard when its seat allows it, or just keeps it in front.
    private func frontBar(key: Bool) {
        guard let panel else { return }
        if key && panel.mayType { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    private func presentBar(in home: CGRect, animated: Bool, token: Int) {
        guard let panel else { return }
        move(panel, anchor: &barAnchor, loaded: &loadedBar, saved: Self.placeKey, in: home)
        placed = true
        let key = keyWhenShown
        keyWhenShown = false
        if animated && !reduceMotion {
            // Let the first frame draw small before it grows.
            panel.flip.shown = false
            panel.orderFrontRegardless()
            Task { @MainActor [weak self, weak panel] in
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, self.motion == token, let panel, panel.isVisible, !self.hidden, !self.shrunk else {
                    // Another app came in front during the fade-in: keep the keyboard for when it is seen again.
                    if key, let self, self.motion != token, self.settings.enabled, !self.ended, !self.shutDown, !self.hidden, !self.shrunk {
                        self.keyWhenShown = true
                    }
                    return
                }
                self.frontBar(key: key)
                panel.flip.shown = true
            }
        } else {
            panel.flip.shown = true
            frontBar(key: key)
        }
    }

    private func presentBubble(in home: CGRect, animated: Bool, token: Int) {
        guard let bubble else { return }
        move(bubble, anchor: &bubbleAnchor, loaded: &loadedBubble, saved: Self.bubbleKey, in: home)
        if animated && !reduceMotion {
            bubble.flip.shown = false
            bubble.orderFrontRegardless()
            Task { @MainActor [weak self, weak bubble] in
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, self.motion == token, let bubble, bubble.isVisible, self.shrunk, self.hidden else { return }
                bubble.orderFrontRegardless()
                bubble.flip.shown = true
            }
        } else {
            bubble.flip.shown = true
            bubble.orderFrontRegardless()
        }
    }

    /// The bar was moved by hand or by its content growing: keep it inside the window it lives over, and remember
    /// the place relative to that window.
    private func barMoved() {
        guard let panel, let home = currentHome() else { return }
        let anchor = PanelAnchor.of(panel.frame, in: home)
        let origin = anchor.origin(of: panel.frame.size, in: home)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if anchor != barAnchor {
            barAnchor = anchor
            saveAnchor(anchor, key: Self.placeKey)
        }
    }

    /// The icon was dragged: it stays inside the window it lives over, and where it is dropped is saved.
    private func bubbleMoved(save: Bool) {
        guard let bubble, let home = currentHome() else { return }
        let anchor = PanelAnchor.of(bubble.frame, in: home)
        let origin = anchor.origin(of: bubble.frame.size, in: home)
        if bubble.frame.origin != origin { bubble.setFrameOrigin(origin) }
        if save, anchor != bubbleAnchor {
            bubbleAnchor = anchor
            saveAnchor(anchor, key: Self.bubbleKey)
        }
    }

    private func windowChanged(_ id: ObjectIdentifier?) {
        if let id, let panel = self.panel, id == ObjectIdentifier(panel) { return }
        if let id, let bubble = self.bubble, id == ObjectIdentifier(bubble) { return }
        updatePlace()
    }

    private func saveAnchor(_ anchor: PanelAnchor, key: String) {
        UserDefaults.standard.set(Self.savedText(anchor), forKey: key)
    }

    /// The place to keep for the bar, or nil when the panel is not on screen to tell where it is.
    nonisolated static func barPlace(panelVisible: Bool, placed: Bool, frame: CGRect, home: CGRect?) -> PanelAnchor? {
        guard placed, panelVisible, let home else { return nil }
        return PanelAnchor.of(frame, in: home)
    }

    private func rememberBarPlace() {
        guard let panel, panel.isVisible else { return }
        guard let anchor = Self.barPlace(panelVisible: panel.isVisible, placed: placed, frame: panel.frame, home: currentHome()) else { return }
        barAnchor = anchor
        saveAnchor(anchor, key: Self.placeKey)
    }

    // MARK: Waiting for an answer

    /// Notices questions, approvals and the end of work, and keeps the icon's state and the Dock's attention right.
    private func watchModel() {
        guard model != nil, !shutDown else { return }
        withObservationTracking {
            _ = model?.waits
            _ = model?.busy
            _ = model?.listening
            _ = model?.writing
            _ = model?.talkLine
            _ = model?.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.shutDown else { return }
                self.modelChanged()
                self.watchModel()
            }
        }
    }

    private func modelChanged() {
        syncMuteKey()
        guard let model, settings.enabled, !shutDown, !ended else { return }
        if model.waits {
            // A waiting question or approval opens the bar from the icon by itself.
            if shrunk {
                hidden = false
                shrunk = false
                keyWhenShown = true
                expandFromIcon()
            }
            updatePlace()
        } else {
            attentionAsked = false
        }
    }

    /// When a question or an approval waits where the person cannot see Vega, the Dock asks for attention, once.
    private func askForAttention() {
        guard let model, settings.enabled, !shutDown, !ended, model.waits else {
            attentionAsked = false
            return
        }
        guard !attentionAsked, panel?.isVisible != true, bubble?.isVisible != true else { return }
        attentionAsked = true
        _ = NSApp.requestUserAttention(.criticalRequest)
    }

    // MARK: Keeping notes

    public func forget() throws {
        if let model {
            try model.forget()
            return
        }
        // Nothing was opened yet: forget the notes and routines straight in the files the model keeps them in.
        var failure: (any Error)?
        do { try Notes(file: Model.notesFile).forget() } catch { failure = error }
        do { try Routines(file: Supply.routinesFile).forget() } catch { failure = failure ?? error }
        if FileManager.default.fileExists(atPath: Supply.routinesFile.path) {
            do { try FileManager.default.removeItem(at: Supply.routinesFile) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    // MARK: Quitting

    /// Lets go of the PC and the microphone and waits for a running task, at most 3 seconds.
    /// Safe to call twice and when nothing was ever opened.
    public func shutdown() async {
        let work: Task<Void, Never>
        if let shutdownTask {
            work = shutdownTask
        } else {
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.shutDownNow()
            }
            shutdownTask = task
            work = task
        }
        await work.value
    }

    private func shutDownNow() async {
        shutDown = true
        hotKey = nil
        muteKey = nil
        muteKeyTried = false
        cancelFlash()
        model?.muteShortcut = false
        holding?.cancel()
        holding = nil
        rememberBarPlace()
        hidden = true
        shrunk = false
        hidePanels()
        if watchesPlace { StreamPlace.shared.pause() }
        guard let model else { return }
        model.shutdown()
        if let run = model.runTask {
            await Self.wait(atMost: .seconds(3), for: run)
        }
    }

    /// Resolves when the task ends or when the limit is over, whichever comes first.
    private static func wait(atMost limit: Duration, for task: Task<Void, Never>) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task.detached {
                _ = await task.value
                once.resume()
            }
            Task.detached {
                try? await Task.sleep(for: limit)
                once.resume()
            }
        }
    }

    #if DEBUG
    /// Every state of the bar as a picture, without showing a window.
    public static func drawPictures(into folder: URL) {
        Pictures.draw(into: folder)
    }
    #endif
}

/// Ends a wait once, from whichever comes first: the task or the time.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    private let continuation: CheckedContinuation<Void, Never>

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        let first = lock.withLock { done -> Bool in
            guard !done else { return false }
            done = true
            return true
        }
        if first { continuation.resume() }
    }
}
