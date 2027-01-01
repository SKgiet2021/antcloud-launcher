import AntcloudKit
import AppKit
import VegaKit
import WebKit

@MainActor
final class AppWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    static let frameDefaultsKey = "AntcloudMainWindowFrame"
    static let closeWhileOnDefaultsKey = "AntcloudCloseWhileOnShown"

    static let backgroundColor = NSColor(
        srgbRed: 0x0b / 255.0,
        green: 0x0f / 255.0,
        blue: 0x14 / 255.0,
        alpha: 1.0
    )

    let window: NSWindow
    let webView: WKWebView
    private let bridge: BridgeController
    private let schemeHandler: WebSchemeHandler
    private var lastMouseDown: NSEvent?
    private var hidesAfterFullScreen = false
    private var isAskingToCloseWhileOn = false
    private var closeWhileOnAlert: NSAlert?
    var onPageCall: (@MainActor (NovaCall) -> Void)?
    var machineSession: (@MainActor () -> (id: String, startWaits: Bool)?)?
    var turnOffMachine: (@MainActor (String) -> Void)?

    init(webRoot: URL) {
        let schemeHandler = WebSchemeHandler(webRoot: webRoot)
        let bridge = BridgeController()
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: WebSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = [.audio, .video]
        bridge.configure(configuration)

        let webView = PageWebView(frame: .zero, configuration: configuration)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WindowGeometry.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.schemeHandler = schemeHandler
        self.bridge = bridge
        self.webView = webView
        self.window = window
        super.init()

        webView.onBack = { [weak self] in
            self?.dispatchBackEvent()
        }
        webView.onFilesDragged = { [weak self] active in
            self?.dispatchFileDrag(active)
        }
        webView.onFilesDropped = { [weak self] paths in
            self?.dispatchFilesDropped(paths)
        }
        bridge.attach(webView: webView)
        bridge.onPageCall = { [weak self] call in
            self?.onPageCall?(call)
        }

        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window === self?.window {
                    self?.lastMouseDown = event
                }
            }
            return event
        }

        configureWindow()
        configureContent()
        restoreFrame()
    }

    private func configureWindow() {
        window.title = "Antcloud"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Self.backgroundColor
        window.isOpaque = true
        window.isReleasedWhenClosed = false
        window.minSize = WindowGeometry.minimumSize
        window.collectionBehavior = [.fullScreenPrimary]
        // An empty toolbar makes the title bar as tall as the page's header, with
        // the close, minimize and zoom buttons centred in it.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.delegate = self
        window.standardWindowButton(.closeButton)?.isHidden = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = false
        window.standardWindowButton(.zoomButton)?.isHidden = false
    }

    private func configureContent() {
        let container = NSView(frame: NSRect(origin: .zero, size: WindowGeometry.defaultSize))
        container.wantsLayer = true
        container.layer?.backgroundColor = Self.backgroundColor.cgColor
        container.autoresizingMask = [.width, .height]
        window.contentView = container

        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        webView.underPageBackgroundColor = Self.backgroundColor
        webView.allowsBackForwardNavigationGestures = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.registerForDraggedTypes([.fileURL])
        // Transparent, not hidden: WebKit does not draw a hidden page, so the
        // first paint we wait for would never come.
        webView.alphaValue = 0
        #if DEBUG
        webView.isInspectable = true
        #endif
        container.addSubview(webView)

        let strip = TopDragView(
            frame: NSRect(x: 0, y: container.bounds.height - 10, width: container.bounds.width, height: 10)
        )
        strip.autoresizingMask = [.width, .minYMargin]
        container.addSubview(strip)

        webView.load(URLRequest(url: URL(string: "\(WebSchemeHandler.origin)/")!))
    }

    private func restoreFrame() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: Self.frameDefaultsKey), !saved.isEmpty {
            window.setFrame(from: saved)
        } else {
            window.setFrame(NSRect(origin: .zero, size: WindowGeometry.defaultSize), display: false)
            window.center()
        }
        constrainToVisibleScreen()
    }

    private func constrainToVisibleScreen() {
        let visibleFrames = NSScreen.screens.map { $0.visibleFrame }
        guard !visibleFrames.isEmpty else { return }
        let constrained = WindowGeometry.constrained(window.frame, toVisibleFrames: visibleFrames)
        if constrained != window.frame {
            window.setFrame(constrained, display: false)
        }
    }

    private func saveFrame() {
        // Full screen is not a size to come back to.
        guard !window.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(window.frameDescriptor, forKey: Self.frameDefaultsKey)
    }

    // MARK: Actions

    func showWindow() {
        hidesAfterFullScreen = false
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if !window.isVisible && !window.styleMask.contains(.fullScreen) {
            constrainToVisibleScreen()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func closeWindow() {
        saveFrame()
        // Hiding a full-screen window leaves its empty black space behind, so
        // leave full screen first.
        guard !window.styleMask.contains(.fullScreen) else {
            hidesAfterFullScreen = true
            window.toggleFullScreen(nil)
            return
        }
        guard !isAskingToCloseWhileOn else { return }
        if window.isVisible,
           let session = machineSession?(),
           session.startWaits || !UserDefaults.standard.bool(forKey: Self.closeWhileOnDefaultsKey) {
            askToCloseWhileMachineOn(session.id, startWaits: session.startWaits)
            return
        }
        window.orderOut(nil)
    }

    func dismissCloseWarning() {
        guard let alert = closeWhileOnAlert else { return }
        closeWhileOnAlert = nil
        isAskingToCloseWhileOn = false
        window.endSheet(alert.window, returnCode: .abort)
    }

    private func askToCloseWhileMachineOn(_ id: String, startWaits: Bool) {
        isAskingToCloseWhileOn = true
        if !startWaits {
            UserDefaults.standard.set(true, forKey: Self.closeWhileOnDefaultsKey)
        }
        let alert = NSAlert()
        if startWaits {
            alert.messageText = "Your PC is about to start"
            alert.informativeText = "Antcloud keeps running in the Dock and starts your PC as soon as it can. It uses plan time from then on."
            alert.addButton(withTitle: "Start Anyway")
            alert.addButton(withTitle: "Cancel Start")
        } else {
            alert.messageText = "Your PC is still on"
            alert.informativeText = "Antcloud keeps running in the Dock, and your PC uses plan time until you stop it."
            alert.addButton(withTitle: "Keep It On")
            alert.addButton(withTitle: "Turn It Off")
        }
        alert.window.preventsApplicationTerminationWhenModal = false
        closeWhileOnAlert = alert
        alert.beginSheetModal(for: window) { [weak self, weak alert] answer in
            // Taken away by dismissCloseWarning, or a newer question is up.
            guard let self, let alert, self.closeWhileOnAlert === alert else { return }
            self.closeWhileOnAlert = nil
            self.isAskingToCloseWhileOn = false
            if answer == .alertSecondButtonReturn {
                self.turnOffMachine?(id)
            } else {
                self.window.orderOut(nil)
            }
        }
    }

    func minimizeWindow() {
        window.miniaturize(nil)
    }

    func maximizeWindow() {
        window.zoom(nil)
    }

    func dispatchCommand(_ name: String) {
        webView.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent('nova-native-command', { detail: name }));",
            arguments: ["name": name],
            in: nil,
            in: .page
        )
    }

    // MARK: Vega's bar

    /// Asks the page what it already knows. The words go as an argument, never
    /// as code. Anything but a well-formed answer gives nil.
    func askPage(_ words: String) async -> QuickAnswer? {
        let value: Any?
        do {
            value = try await webView.callAsyncJavaScript(
                "return window.antcloudVega?.answer(words) ?? null",
                arguments: ["words": words],
                in: nil,
                contentWorld: .page
            )
        } catch {
            return nil
        }
        guard let value, let answer = BarAnswer.read(value) else { return nil }
        return QuickAnswer(title: answer.title, text: answer.text, buttons: answer.buttons)
    }

    /// Presses a button of the newest answer the bar shows.
    func pressPageAnswer(_ index: Int) {
        webView.callAsyncJavaScript(
            "window.antcloudVega?.press(index);",
            arguments: ["index": index],
            in: nil,
            in: .page
        )
    }

    func dispatchBackEvent() {
        webView.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('nova-native-back'));",
            completionHandler: nil
        )
    }

    private func dispatchFileDrag(_ active: Bool) {
        webView.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent('nova-files-drag', { detail: { active } }));",
            arguments: ["active": active],
            in: nil,
            in: .page
        )
    }

    private func dispatchFilesDropped(_ paths: [String]) {
        webView.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent('nova-files-dropped', { detail: { paths } }));",
            arguments: ["paths": paths],
            in: nil,
            in: .page
        )
    }

    func reloadPage() {
        webView.alphaValue = 0
        webView.reload()
    }

    func deliver(_ envelope: BridgeEnvelope) {
        bridge.deliver(envelope)
    }

    func tearDown() {
        bridge.detach()
    }

    private func revealWebView() {
        webView.alphaValue = 1
    }

    /// The page draws the title bar, so it asks for the drag itself.
    func dragWindow() {
        guard let lastMouseDown, NSEvent.pressedMouseButtons & 1 == 1 else { return }
        window.performDrag(with: lastMouseDown)
    }

    /// Follows the double-click choice in System Settings, as native title bars do.
    func titleBarDoubleClick() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }

    func toggleFullScreen() {
        window.toggleFullScreen(nil)
    }

    private func setFullScreen(_ on: Bool) {
        webView.callAsyncJavaScript(
            "document.documentElement.toggleAttribute('data-fullscreen', on);",
            arguments: ["on": on],
            in: nil,
            in: .page
        )
    }

    // MARK: NSWindowDelegate

    func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []
    ) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideToolbar, .autoHideDock]
    }

    /// With "Keyboard navigation" on in System Settings, Tab stops at every
    /// control. WebKit then still leaves out links, and the main menu is links.
    func windowDidBecomeKey(_ notification: Notification) {
        webView.configuration.preferences.tabFocusesLinks = NSApp.isFullKeyboardAccessEnabled
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        setFullScreen(true)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        setFullScreen(false)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard hidesAfterFullScreen else { return }
        hidesAfterFullScreen = false
        closeWindow()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        closeWindow()
        return false
    }

    func windowDidMove(_ notification: Notification) {
        saveFrame()
    }

    func windowDidResize(_ notification: Notification) {
        saveFrame()
    }

    func windowWillClose(_ notification: Notification) {
        saveFrame()
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        // The pages export their lists as files they made themselves.
        if navigationAction.shouldPerformDownload, navigationAction.request.url?.scheme == "blob" {
            decisionHandler(.download)
            return
        }

        guard let url = navigationAction.request.url,
              url.scheme?.lowercased() == WebSchemeHandler.scheme,
              url.host?.lowercased() == WebSchemeHandler.host,
              navigationAction.targetFrame?.isMainFrame == true
        else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let scheme = navigationResponse.response.url?.scheme?.lowercased()
        decisionHandler(scheme == WebSchemeHandler.scheme ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        setFullScreen(window.styleMask.contains(.fullScreen))

        // A window behind others is not drawn, so the wait below may never end.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.revealWebView()
        }

        // Wait for two animation frames so the first painted frame is ready
        // before the web view is revealed over the dark background.
        webView.callAsyncJavaScript(
            "await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));",
            arguments: [:],
            in: nil,
            in: .page
        ) { [weak self] _ in
            Task { @MainActor in
                self?.revealWebView()
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        revealWebView()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        revealWebView()
    }

    /// The page's process can be killed under memory pressure; without this the
    /// window would stay blank.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reloadPage()
    }

    // MARK: Saving an export

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        panel.canCreateDirectories = true
        // Forgotten open, it would keep the Mac from shutting down.
        panel.preventsApplicationTerminationWhenModal = false
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else {
                completionHandler(nil)
                return
            }
            // The panel has already asked about replacing a file, and WebKit
            // only writes to a name that is free.
            try? FileManager.default.removeItem(at: url)
            completionHandler(url)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        // Cancelling the save panel ends here too, and needs no message.
        guard (error as? URLError)?.code != .cancelled, (error as NSError).code != NSUserCancelledError else { return }
        let alert = NSAlert()
        alert.messageText = "The file was not saved"
        alert.informativeText = error.localizedDescription
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.beginSheetModal(for: window)
    }

    // MARK: WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }
}
