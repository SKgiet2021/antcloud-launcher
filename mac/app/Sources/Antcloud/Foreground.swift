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

    static func open(_ app: URL?) {
        // Started from a plain build folder there is no app to open.
        guard let app, app.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }
}
