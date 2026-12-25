import AntcloudKit
import AppKit

@main
@MainActor
struct AntcloudMain {
    static func main() {
        let application = NSApplication.shared
        let installs = InstallPlace.shouldInstall(bundlePath: Bundle.main.bundlePath, home: NSHomeDirectory())
        let delegate: any NSApplicationDelegate = installs ? InstallerController() : AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
