import AntcloudKit
import AppKit
import Foundation
import UserNotifications
import Vega
import VegaKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let showNotification = Notification.Name("com.antcloud-clone.app.show-window")
    /// Followed by the process that is about to end and that this one takes over from.
    private static let replacesArgument = "-replaces"

    static func replacing(_ process: pid_t) -> [String] { [replacesArgument, String(process)] }

    private var windowController: AppWindowController?
    private var engine: EngineProcess?
    private var router: HostCallRouter?
    private var windowService: AppKitWindowService?
    private var isTerminating = false
    private var isAskingToQuit = false
    private var mayQuitWithMachineOn = false
    private var opensAgain = false
    private var startedAsSecondInstance = false
    private var showObserver: NSObjectProtocol?
    private var restartRule = RestartRule()
    private var menuState = MenuState() {
        didSet {
            if let id = oldValue.sessionID, !menuState.canTurnOff(id) {
                windowController?.dismissCloseWarning()
            } else if oldValue.waiting || oldValue.startWaits, !menuState.waiting, !menuState.startWaits {
                // "About to start" is over: its Cancel Start would turn off a PC that runs now.
                windowController?.dismissCloseWarning()
            }
            updateDockBadge()
        }
    }
    private var launcherShortcut: LauncherShortcut?
    private var awake: NSObjectProtocol?
    private var silenceAlert: NSAlert?
    private var intentHost: AppIntentHost?
    private var vegaDesk: VegaDesk?
    private var vega: VegaController?
    private var wakeObserver: NSObjectProtocol?
    private var engineIsRunning = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !bringExistingInstanceForwardIfNeeded() else {
            startedAsSecondInstance = true
            NSApp.terminate(nil)
            return
        }

        showObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.showNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showMainWindowAction(nil)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !startedAsSecondInstance else { return }
        NSApp.setActivationPolicy(.regular)
        updateDockBadge()

        let controller = AppWindowController(webRoot: RuntimePaths.webRoot())
        let windowService = AppKitWindowService(windowController: controller)
        self.windowService = windowService
        let intentHost = AppIntentHost(
            engine: { [weak self] in self?.engineIsRunning == true ? self?.engine : nil },
            showStream: { [weak self] in
                guard let self, let windowService = self.windowService else { return false }
                let visible = StreamProcess.mainStream()?.activationPolicy == .regular
                await windowService.showStream()
                return visible
            },
            beforeStreamConnect: { [weak self] in self?.windowService?.letStreamComeForward() }
        )
        self.intentHost = intentHost
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.intentHost?.refresh() }
        }
        let router = HostCallRouter(
            shell: ShellHostHandler(service: AppKitShellService()),
            window: WindowHostHandler(service: windowService),
            notify: NotifyHostHandler(service: UserNotificationService()),
            clipboard: ClipboardHostHandler(service: PasteboardClipboardService())
        )
        controller.onPageCall = { [weak self] call in
            self?.forwardPageCall(call)
        }
        controller.machineSession = { [weak self] in
            guard let self, let id = self.menuState.sessionID, self.menuState.canTurnOff(id) else { return nil }
            return (id, self.menuState.startWaits)
        }
        controller.turnOffMachine = { [weak self] id in
            guard let self, self.menuState.canTurnOff(id) else { return }
            self.showMainWindowAction(nil)
            // Not the menu's "stop": the page would ask a second time.
            self.windowController?.dispatchCommand("stop-now:\(id)")
        }
        self.windowController = controller
        self.router = router
        installVega()
        UNUserNotificationCenter.current().delegate = self
        UserNotificationService.registerCategories()

        MenuBuilder.install(appDelegate: self)
        launcherShortcut = LauncherShortcut { [weak self] in
            self?.showMainWindowAction(nil)
        }
        let launchedByIntent = (notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool) == false
        if !launchedByIntent {
            controller.showWindow()
        }
        startEngine()
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSApp.dockTile.badgeLabel = nil
        intentHost?.tearDown()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        windowController?.tearDown()
        if let showObserver {
            DistributedNotificationCenter.default().removeObserver(showObserver)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// A click on the Dock icon, which has already brought the app forward.
    func applicationDidBecomeActive(_ notification: Notification) {
        // The engine reads the plan again when its hours are old.
        Task { @MainActor [weak self] in await self?.intentHost?.refresh(force: false) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !isTerminating else {
            opensAgain = true
            return false
        }
        windowController?.showWindow()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if startedAsSecondInstance {
            return .terminateNow
        }
        if isTerminating {
            return .terminateLater
        }
        if let engine {
            if menuState.machineOn, !isSystemQuit, !mayQuitWithMachineOn {
                askToQuitWithMachineOn()
                return .terminateCancel
            }
            isTerminating = true
            updateDockBadge()
            // The engine can take some seconds, to finish a recording for example.
            NSApp.hide(nil)
            let vega = self.vega
            if let vega, vega.busy || vega.isOn {
                // Vega lets go of the PC and the microphone before the engine stops.
                Task { @MainActor [weak self] in
                    await self?.letVegaGo(vega)
                    guard let self else { return }
                    self.shutDownEngine(engine)
                }
            } else {
                shutDownEngine(engine)
            }
            return .terminateLater
        }
        // No engine to stop, but Vega may still hold the PC or the microphone.
        guard let vega = self.vega, vega.busy || vega.isOn else {
            return .terminateNow
        }
        isTerminating = true
        updateDockBadge()
        NSApp.hide(nil)
        Task { @MainActor [weak self] in
            await self?.letVegaGo(vega)
            self?.finishQuitting()
        }
        return .terminateLater
    }

    private func shutDownEngine(_ engine: EngineProcess) {
        engine.shutdown {
            MainActor.assumeIsolated { self.finishQuitting() }
        }
    }

    /// Lets Vega put down the PC and the microphone. Vega promises at most
    /// three seconds; quitting never waits longer than that.
    private func letVegaGo(_ vega: VegaController) async {
        let gate = VegaShutdownGate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let timer = Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled, gate.finish() {
                    continuation.resume()
                }
            }
            Task { @MainActor in
                await vega.shutdown()
                timer.cancel()
                if gate.finish() {
                    continuation.resume()
                }
            }
        }
    }

    private func finishQuitting() {
        guard opensAgain else {
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        // The Dock icon was clicked while the app was quitting.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = Self.replacing(ProcessInfo.processInfo.processIdentifier)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.reply(toApplicationShouldTerminate: true) }
        }
    }

    private func updateDockBadge() {
        NSApp.dockTile.badgeLabel = menuState.machineOn && !isTerminating ? "ON" : nil
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let commands: [MenuCommand] = menuState.machineOn ? [.showStream, .record, .screenshot, .stop] : [.start, .stop]
        for command in commands where menuState.allows(command) {
            let item = MenuBuilder.command(command, self)
            item.title = menuState.title(for: command)
            menu.addItem(item)
        }
        if vegaMenuState.allows(.ask) {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            menu.addItem(MenuBuilder.vega(.ask, self, title: VegaMenuState.dockAskTitle))
        }
        return menu.items.isEmpty ? nil : menu
    }

    // MARK: Quitting while the cloud PC is on

    /// Logging out, restarting and shutting down must not wait for an answer.
    private var isSystemQuit: Bool {
        NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }

    /// Asks after the request to quit has been turned down. As long as one is
    /// open, macOS passes on no other, and logging out would be stuck.
    private func askToQuitWithMachineOn() {
        Foreground.take()
        guard !isAskingToQuit else { return }
        isAskingToQuit = true

        let alert = NSAlert()
        alert.messageText = "Quit while your PC is on?"
        alert.informativeText = "The stream closes, and your cloud PC shuts itself down about a minute later. Save your open work on it first."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.window.preventsApplicationTerminationWhenModal = false
        Foreground.bringHere(alert)
        // Also while another message of ours is open.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                var answer: NSApplication.ModalResponse
                repeat {
                    // Choosing Quit once more closes the question without an answer.
                    answer = alert.runModal()
                } while answer != .alertFirstButtonReturn && answer != .alertSecondButtonReturn && !self.isTerminating
                self.isAskingToQuit = false
                self.mayQuitWithMachineOn = answer == .alertFirstButtonReturn
                if self.mayQuitWithMachineOn {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    // MARK: Menu actions

    @objc func runMenuCommand(_ sender: Any?) {
        guard let command = (sender as? NSMenuItem)?.representedObject as? MenuCommand,
              menuState.allows(command)
        else { return }
        // A shortcut held down repeats, and would stop the recording it just started.
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        if command == .showStream, menuState.streaming {
            Task { @MainActor in await windowService?.showStream() }
            return
        }
        if command.needsWindow {
            showMainWindowAction(nil)
        }
        windowController?.dispatchCommand(command.rawValue)
    }

    @objc func runVegaMenuCommand(_ sender: Any?) {
        guard let command = (sender as? NSMenuItem)?.representedObject as? VegaMenuCommand,
              vegaMenuState.allows(command)
        else { return }
        switch command {
        case .ask: vega?.show()
        case .stop: vega?.stop()
        }
    }

    @objc func goBack(_ sender: Any?) {
        windowController?.dispatchBackEvent()
    }

    @objc func reloadPage(_ sender: Any?) {
        windowController?.reloadPage()
    }

    @objc func showMainWindowAction(_ sender: Any?) {
        guard !isTerminating else { return }
        windowController?.showWindow()
        Foreground.take()
    }

    @objc func showHelp(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Antcloud Help"
        alert.informativeText = "Closing the window keeps Antcloud running, so your cloud PC stays on. Click the Dock icon to show the window again.\n\nQuit with ⌘Q. Go back with ⌘[."
        alert.addButton(withTitle: "OK")
        // Otherwise macOS could not shut down for as long as this is open.
        alert.window.preventsApplicationTerminationWhenModal = false
        NSApp.activate()
        Foreground.bringHere(alert)
        alert.runModal()
    }

    // MARK: Vega

    /// Both are made once at launch, after the window. They cost nothing until used.
    private func installVega() {
        let keys = VegaKeys()
        let desk = VegaDesk(keys: keys, tester: VegaChecks()) { [weak self] settings in
            self?.vega?.update(settings)
        }
        let controller = VegaController(settings: desk.settings, keys: keys)
        controller.openSettings = { [weak self] in
            guard let self, !self.isTerminating else { return }
            self.showMainWindowAction(nil)
            self.windowController?.dispatchCommand("open-vega-settings")
        }
        controller.quickAnswer = { [weak self] words in
            guard let self, !self.isTerminating, let windowController = self.windowController else { return nil }
            return await windowController.askPage(words)
        }
        controller.pressQuick = { [weak self] index in
            guard let self, !self.isTerminating else { return }
            // A press can open a page or ask a question in the main window.
            self.showMainWindowAction(nil)
            self.windowController?.pressPageAnswer(index)
        }
        controller.notify = { title, body in
            await UserNotificationService().notify(title: title, body: body, kind: nil)
        }
        desk.onShow = { [weak self] in
            self?.vega?.show()
        }
        desk.onForget = { [weak self] in
            guard let vega = self?.vega else { throw VegaFailure("Vega isn't ready yet. Try again in a moment.") }
            try vega.forget()
        }
        desk.onAsk = { [weak self] words, ask in
            guard let vega = self?.vega else { return "Vega isn't ready yet. Try again in a moment." }
            return vega.ask(words, as: ask)
        }
        self.vega = controller
        self.vegaDesk = desk
    }

    private var vegaMenuState: VegaMenuState {
        VegaMenuState(isOn: vega?.isOn == true, busy: vega?.busy == true)
    }

    // MARK: Engine

    private func forwardPageCall(_ call: NovaCall) {
        if call.method.hasPrefix("app.") {
            switch call.method {
            case MenuState.method:
                let returned = menuState.kept
                menuState = MenuState(payload: call.payload)
                if returned, menuState.streaming {
                    windowService?.makeSureStreamIsInFront()
                }
            case "app.dragWindow": windowController?.dragWindow()
            case "app.titleBarDoubleClick": windowController?.titleBarDoubleClick()
            case "app.toggleFullScreen": windowController?.toggleFullScreen()
            default: break
            }
            windowController?.deliver(.response(NovaResponse(id: call.id, result: .null, error: nil)))
            return
        }
        // Vega's settings live in the app. Only calls from our own bundled pages
        // reach here, through the bridge injected by the window controller.
        if call.method.hasPrefix("vega.") {
            guard let desk = vegaDesk else {
                windowController?.deliver(
                    .response(NovaResponse(id: call.id, result: .null, error: "Vega is not ready yet."))
                )
                return
            }
            let payload = (try? JSONEncoder().encode(call.payload)) ?? Data()
            Task { @MainActor [weak self] in
                let answer = await desk.handle(method: call.method, payload: payload)
                let response: NovaResponse
                switch answer {
                case .success(let data):
                    let result = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
                    response = NovaResponse(id: call.id, result: result)
                case .failure(let failure):
                    response = NovaResponse(id: call.id, error: failure.message)
                }
                self?.windowController?.deliver(.response(response))
            }
            return
        }
        guard let engine else {
            windowController?.deliver(
                .response(NovaResponse(id: call.id, result: .null, error: EngineProcess.offlineError))
            )
            return
        }
        if call.method == "session.connect" {
            windowService?.letStreamComeForward()
        }
        engine.callFromPage(id: call.id, method: call.method, payload: call.payload)
    }

    private func startEngine(reloadingPage: Bool = false) {
        engineIsRunning = false
        guard let executable = RuntimePaths.engineExecutable() else {
            engine = nil
            presentEngineAlert(
                title: "Antcloud is incomplete",
                message: "A part of the app is missing. Please install Antcloud again.",
                canTryAgain: false
            )
            return
        }

        let process = EngineProcess(
            configuration: EngineProcess.Configuration(executableURL: executable),
            onEnvelope: { [weak self] envelope in
                MainActor.assumeIsolated {
                    self?.handleEngineEnvelope(envelope)
                }
            },
            onTermination: { [weak self] termination in
                MainActor.assumeIsolated {
                    self?.handleEngineTermination(termination)
                }
            },
            onSilence: { [weak self] silent in
                MainActor.assumeIsolated {
                    self?.handleEngineSilence(silent)
                }
            }
        )
        engine = process
        Task { @MainActor [weak self] in
            do {
                try await process.start()
                guard let self, self.engine === process else { return }
                self.engineIsRunning = true
                if reloadingPage {
                    self.windowController?.reloadPage()
                }
                self.intentHost?.engineDidStart()
            } catch {
                guard let self, self.engine === process else { return }
                self.engine = nil
                self.engineIsRunning = false
                if self.isTerminating { return }
                self.presentEngineAlert(
                    title: "Antcloud could not start",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func handleEngineEnvelope(_ envelope: BridgeEnvelope) {
        switch envelope {
        case .event(let event):
            if event.event == AwakeRule.event {
                if let state = event.payload["state"]?.stringValue,
                   ["Idle", "Cooldown", "LoggedOut"].contains(state) {
                    windowController?.dismissCloseWarning()
                }
                keepMacAwake(AwakeRule.needsAwake(snapshot: event.payload))
            }
            intentHost?.handle(event: event)
            windowController?.deliver(envelope)
        case .response(let response):
            if intentHost?.handle(response: response) == true {
                return
            }
            windowController?.deliver(envelope)
        case .hostCall(let call):
            guard let router, let engine else { return }
            Task { @MainActor [weak self] in
                if call.method.hasPrefix("window."), self?.isTerminating == true {
                    try? engine.send(.hostResponse(HostResponse(id: call.id, result: .object(["ok": .bool(true)]))))
                } else {
                    await router.answer(call, from: engine)
                }
            }
        case .call, .hostResponse:
            break
        }
    }

    private func handleEngineTermination(_ termination: EngineProcess.Termination) {
        engineIsRunning = false
        switch termination {
        case .requested:
            break
        case .unexpected(let code):
            NSLog("The engine closed unexpectedly (%@)", code.map { "code \($0)" } ?? "signal")
            menuState = MenuState()
            keepMacAwake(false)
            // While quitting it is not needed any more.
            guard !isTerminating else { return }
            engine = nil
            restartEngine()
        }
    }

    /// The engine runs but answers nothing, so nothing in the window works, not
    /// even Stop, while the PC may be on.
    private func handleEngineSilence(_ silent: Bool) {
        guard silent else {
            if let silenceAlert {
                windowController?.window.endSheet(silenceAlert.window, returnCode: .abort)
            }
            return
        }
        guard silenceAlert == nil, !isTerminating else { return }
        silenceAlert = showProblem(
            title: "Antcloud is not answering",
            message: "Restart it to go on. If your PC is on, the stream closes, and you can connect again right after.",
            buttons: ["Restart Antcloud", "Wait"]
        ) { [weak self] answer in
            self?.silenceAlert = nil
            if answer == .alertFirstButtonReturn {
                self?.replaceHungEngine()
            }
        }
    }

    private func replaceHungEngine() {
        menuState = MenuState()
        keepMacAwake(false)
        // It is past finishing anything, so there is little to wait for.
        let hung = engine
        hung?.shutdown(graceful: 1) {
            MainActor.assumeIsolated {
                // If it ended by itself meanwhile, a new one is running already.
                if !self.isTerminating, self.engine === hung {
                    self.startEngine(reloadingPage: true)
                }
            }
        }
    }

    /// The screen may still turn off, and closing the lid still puts the Mac to sleep.
    private func keepMacAwake(_ on: Bool) {
        engine?.keepWatch(on)
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: .userInitiated,
                reason: "Your cloud PC is on"
            )
        } else if !on, let awake {
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
    }

    /// Starts the engine again and lets the page load afresh from it. A PC that
    /// was on is then offered again, because the engine remembers it.
    private func restartEngine() {
        guard restartRule.allowsRestart(at: Date()) else {
            presentEngineAlert(
                title: "Antcloud keeps stopping",
                message: "It stopped several times in a row. If this goes on, restart your Mac or install Antcloud again."
            )
            return
        }
        engine = nil
        startEngine(reloadingPage: true)
    }

    /// Nothing in the window works without the engine, so there is no "Cancel".
    private func presentEngineAlert(title: String, message: String, canTryAgain: Bool = true) {
        showProblem(
            title: title, message: message, buttons: canTryAgain ? ["Try Again", "Quit Antcloud"] : ["Quit Antcloud"]
        ) { [weak self] answer in
            if canTryAgain, answer == .alertFirstButtonReturn {
                self?.restartRule = RestartRule()
                self?.restartEngine()
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    @discardableResult
    private func showProblem(
        title: String,
        message: String,
        buttons: [String],
        answer: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) -> NSAlert? {
        guard let windowController else { return nil }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        for button in buttons {
            alert.addButton(withTitle: button)
        }
        alert.window.preventsApplicationTerminationWhenModal = false
        windowController.showWindow()
        NSApp.requestUserAttention(.criticalRequest)
        alert.beginSheetModal(for: windowController.window, completionHandler: answer)
        return alert
    }

    // MARK: Single instance

    private func bringExistingInstanceForwardIfNeeded() -> Bool {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return false }
        let ours = [
            Int(ProcessInfo.processInfo.processIdentifier),
            UserDefaults.standard.integer(forKey: String(Self.replacesArgument.dropFirst())),
        ]
        let other = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == bundleIdentifier && !ours.contains(Int($0.processIdentifier))
        }
        guard let other else { return false }
        other.activate(options: [.activateAllWindows])
        DistributedNotificationCenter.default().postNotificationName(
            Self.showNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return true
    }
}

/// Lets only the first of two racing waits resume the continuation.
@MainActor
private final class VegaShutdownGate {
    private var waiting = true

    func finish() -> Bool {
        guard waiting else { return false }
        waiting = false
        return true
    }
}

// MARK: - Menu items

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let command = menuItem.representedObject as? VegaMenuCommand {
            let state = vegaMenuState
            menuItem.isHidden = !state.showsItems
            // The separator before the two Vega items goes with them.
            if command == .ask, let menu = menuItem.menu {
                let index = menu.index(of: menuItem)
                if index > 0, index < menu.numberOfItems, let before = menu.item(at: index - 1),
                   before.isSeparatorItem {
                    before.isHidden = !state.showsItems
                }
            }
            return state.allows(command)
        }
        guard let command = menuItem.representedObject as? MenuCommand else { return true }
        menuItem.title = menuState.title(for: command)
        menuItem.state = ((command == .microphone && menuState.microphone) ||
                          (command == .smallStream && menuState.mini)) ? .on : .off
        return menuState.allows(command)
    }
}

// MARK: - Notifications

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Without this, macOS hides notifications while the app is in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if let method = TurnOffNotice.engineMethod(actionIdentifier: response.actionIdentifier) {
            await MainActor.run {
                // Its own number: the app's own calls count down from -2.
                engine?.callFromPage(id: .int(-1_000_000_000), method: method, payload: .null)
            }
            return
        }
        await MainActor.run { showMainWindowAction(nil) }
    }
}
