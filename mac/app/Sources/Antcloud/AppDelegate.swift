import AntcloudKit
import AppKit
import Foundation
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let showNotification = Notification.Name("com.antcloud-clone.app.show-window")
    private static let maxRestartsInWindow = 3
    private static let restartWindow: TimeInterval = 30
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
    private var restartTimestamps: [Date] = []
    private var menuState = MenuState() {
        didSet { updateDockBadge() }
    }
    private var launcherShortcut: LauncherShortcut?
    private var awake: NSObjectProtocol?
    private var silenceAlert: NSAlert?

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
        let router = HostCallRouter(
            shell: ShellHostHandler(service: AppKitShellService()),
            window: WindowHostHandler(service: windowService),
            notify: NotifyHostHandler(service: UserNotificationService()),
            clipboard: ClipboardHostHandler(service: PasteboardClipboardService())
        )
        controller.onPageCall = { [weak self] call in
            self?.forwardPageCall(call)
        }
        controller.isMachineOn = { [weak self] in
            self?.menuState.machineOn ?? false
        }
        controller.turnOffMachine = { [weak self] in
            guard let self, self.menuState.allows(.stop) else { return }
            self.showMainWindowAction(nil)
            // Not the menu's "stop": the page would ask a second time.
            self.windowController?.dispatchCommand("stop-now")
        }
        self.windowController = controller
        self.router = router
        UNUserNotificationCenter.current().delegate = self

        MenuBuilder.install(appDelegate: self)
        launcherShortcut = LauncherShortcut { [weak self] in
            self?.showMainWindowAction(nil)
        }
        controller.showWindow()
        startEngine()
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSApp.dockTile.badgeLabel = nil
        windowController?.tearDown()
        if let showObserver {
            DistributedNotificationCenter.default().removeObserver(showObserver)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// A click on the Dock icon, which has already brought the app forward.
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
        guard let engine else {
            return .terminateNow
        }
        if menuState.machineOn, !isSystemQuit, !mayQuitWithMachineOn {
            askToQuitWithMachineOn()
            return .terminateCancel
        }
        isTerminating = true
        updateDockBadge()
        // The engine can take some seconds, to finish a recording for example.
        NSApp.hide(nil)
        engine.shutdown {
            MainActor.assumeIsolated { self.finishQuitting() }
        }
        return .terminateLater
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
        RunLoop.main.perform {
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
        NSApp.activate()
        alert.runModal()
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
                if reloadingPage {
                    self?.windowController?.reloadPage()
                }
            } catch {
                guard let self, self.engine === process else { return }
                self.engine = nil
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
                keepMacAwake(AwakeRule.needsAwake(snapshot: event.payload))
            }
            windowController?.deliver(envelope)
        case .response:
            windowController?.deliver(envelope)
        case .hostCall(let call):
            guard let router else { return }
            Task { @MainActor [weak self] in
                let response: HostResponse
                if call.method.hasPrefix("window."), self?.isTerminating == true {
                    response = HostResponse(id: call.id, result: .object(["ok": .bool(true)]))
                } else {
                    response = await router.respond(to: call)
                }
                guard let self else { return }
                if let engine = self.engine {
                    do {
                        try engine.send(.hostResponse(response))
                    } catch {
                        // Encoding constant envelopes cannot fail; ignore.
                    }
                }
            }
        case .call, .hostResponse:
            break
        }
    }

    private func handleEngineTermination(_ termination: EngineProcess.Termination) {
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
        engine?.shutdown(graceful: 1) {
            MainActor.assumeIsolated {
                if !self.isTerminating {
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
        let now = Date()
        restartTimestamps = restartTimestamps.filter { now.timeIntervalSince($0) < Self.restartWindow }
        guard restartTimestamps.count < Self.maxRestartsInWindow else {
            presentEngineAlert(
                title: "Antcloud keeps stopping",
                message: "It stopped several times in a row. If this goes on, restart your Mac or install Antcloud again."
            )
            return
        }
        restartTimestamps.append(now)
        engine = nil
        startEngine(reloadingPage: true)
    }

    /// Nothing in the window works without the engine, so there is no "Cancel".
    private func presentEngineAlert(title: String, message: String, canTryAgain: Bool = true) {
        showProblem(
            title: title, message: message, buttons: canTryAgain ? ["Try Again", "Quit Antcloud"] : ["Quit Antcloud"]
        ) { [weak self] answer in
            if canTryAgain, answer == .alertFirstButtonReturn {
                self?.restartTimestamps = []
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

// MARK: - Menu items

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let command = menuItem.representedObject as? MenuCommand else { return true }
        menuItem.title = menuState.title(for: command)
        menuItem.state = command == .microphone && menuState.microphone ? .on : .off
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
        await MainActor.run { showMainWindowAction(nil) }
    }
}
