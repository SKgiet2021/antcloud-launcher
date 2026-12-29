import AppKit

/// Bringing an app in front of all others.
///
/// macOS refuses an app in the background that activates itself, whichever call
/// it uses, unless the app in front gave way first. Opening a running app, as a
/// click on its Dock icon does, always works, also out of another app's full
/// screen. It starts no second copy.
@MainActor
enum Foreground {
    static func take() {
        guard !NSApp.isActive else { return }
        NSApp.activate()
        open(Bundle.main.bundleURL)
    }

    /// Shows a question on the desktop the person is looking at. Vega's bar counts as a window of ours over a
    /// full-screen stream, so macOS does not go to the desktop of the main window, where the question would open unseen.
    static func bringHere(_ alert: NSAlert) {
        alert.window.collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary]
        // While Vega's bar has the keyboard over the full-screen stream, macOS keeps an ordinary window of ours out of
        // that desktop: the question would wait unseen. Only a panel of this kind shows there, as the bar itself does.
        alert.window.styleMask.insert(.nonactivatingPanel)
        (alert.window as? NSPanel)?.hidesOnDeactivate = false
    }

    static func open(_ app: URL?) {
        // Started from a plain build folder there is no app to open.
        guard let app, app.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }
}
