import AntcloudKit
import AppKit
import Foundation
import UserNotifications
import VegaKit

enum ServiceError: Error {
    case failed
    case missing
}

@MainActor
final class AppKitShellService: ShellService {
    func openURL(_ url: URL) async throws {
        guard ShellHostHandler.isAllowed(url) else {
            throw ServiceError.failed
        }
        guard NSWorkspace.shared.open(url) else {
            throw ServiceError.failed
        }
    }

    func revealFile(_ path: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else {
            throw ServiceError.missing
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openSettings(_ pane: SettingsPane) async throws {
        let link: String
        switch pane {
        case .microphone:
            link = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .screenRecording:
            link = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .sound:
            link = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        case .notifications:
            link = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        }
        guard let url = URL(string: link), NSWorkspace.shared.open(url) else {
            throw ServiceError.failed
        }
    }
}

@MainActor
final class AppKitWindowService: WindowService {
    static let streamID = StreamProcess.bundleIdentifier

    weak var windowController: AppWindowController?

    init(windowController: AppWindowController) {
        self.windowController = windowController
    }

    func minimize() async {
        windowController?.minimizeWindow()
    }

    func maximize() async {
        windowController?.maximizeWindow()
    }

    func close() async {
        windowController?.closeWindow()
    }

    func show() async {
        windowController?.showWindow()
        Foreground.take()
    }

    func showStream() async {
        letStreamComeForward()
        // Hidden on purpose, the stream has no Dock icon. It shows itself when the
        // engine says so; shown any earlier it flashes an old picture.
        guard let stream = StreamProcess.mainStream(),
              stream.activationPolicy == .regular
        else { return }
        stream.unhide()
        if !stream.activate(from: .current, options: [.activateAllWindows]),
           StreamProcess.canTargetBundle(for: stream) {
            Foreground.open(stream.bundleURL)
        }
    }

    /// The stream window comes forward by itself, now or in a few seconds. macOS
    /// promises that only when the app in front gives way. Both stream windows
    /// share the bundle id, so give way to the main one when it is known.
    func letStreamComeForward() {
        if let stream = StreamProcess.mainStream() {
            NSApp.yieldActivation(to: stream)
        } else if StreamProcess.canTargetBundle(for: nil) {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: Self.streamID)
        }
    }

    /// A kept stream that is shown again covers the screen at once, but macOS
    /// sometimes leaves the keyboard with this app although it gave way.
    func makeSureStreamIsInFront() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard let stream = StreamProcess.mainStream(),
                  stream.activationPolicy == .regular, !stream.isHidden, !stream.isActive
            else { return }
            if StreamProcess.canTargetBundle(for: stream) {
                Foreground.open(stream.bundleURL)
            } else {
                NSApp.yieldActivation(to: stream)
                _ = stream.activate(from: .current, options: [.activateAllWindows])
            }
        }
    }
}

@MainActor
final class PasteboardClipboardService: ClipboardService {
    func readText() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    func writeText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

struct UserNotificationService: NotificationService {
    static func registerCategories() {
        let keepOn = UNNotificationAction(
            identifier: TurnOffNotice.keepOnActionId,
            title: TurnOffNotice.keepOnTitle,
            options: []
        )
        let category = UNNotificationCategory(
            identifier: TurnOffNotice.categoryId,
            actions: [keepOn],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func notify(title: String, body: String, kind: String?) async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            guard granted else { return false }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            if let kind {
                content.userInfo = ["kind": kind]
                if kind == TurnOffNotice.kind {
                    content.categoryIdentifier = TurnOffNotice.categoryId
                }
            }
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}
