import Foundation

/// Handles `shell.openUrl`, `shell.revealFile`, and `shell.openSettings`.
@MainActor
public struct ShellHostHandler: HostMethodHandler {
    private let service: any ShellService

    public init(service: any ShellService) {
        self.service = service
    }

    /// The programs with a page of their own that the private link brings to this Mac
    /// ("Use my PC's graphics card"), the same ports as in mac/link/share_ports.go.
    private nonisolated static let sharedPages: Set<Int> = [8188, 28188, 7860, 27860, 8888, 28888]

    /// Web pages over https, the support address, and the pages of the PC's own AI programs.
    /// Nothing else, so a bad link can never open a file or another app.
    public nonisolated static func isAllowed(_ url: URL) -> Bool {
        if url.absoluteString == "mailto:support@antcloud.co" { return true }
        if let port = url.port, sharedPages.contains(port), url.absoluteString == "http://127.0.0.1:\(port)" { return true }
        return url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
    }

    public func handles(_ method: String) -> Bool {
        method == "shell.openUrl" || method == "shell.revealFile" || method == "shell.openSettings"
    }

    public func handle(method: String, payload: JSONValue) async -> HostCallResult {
        switch method {
        case "shell.openUrl":
            guard let raw = payload["url"]?.stringValue,
                  let url = URL(string: raw),
                  Self.isAllowed(url)
            else {
                return .failure(HostCallErrorCode.invalid)
            }
            do {
                try await service.openURL(url)
                return .success(.object(["ok": .bool(true)]))
            } catch {
                return .failure(HostCallErrorCode.failed)
            }

        case "shell.revealFile":
            guard let path = payload["path"]?.stringValue, !path.isEmpty else {
                return .failure(HostCallErrorCode.invalid)
            }
            do {
                try await service.revealFile(path)
                return .success(.object(["ok": .bool(true)]))
            } catch {
                return .failure(HostCallErrorCode.failed)
            }

        case "shell.openSettings":
            guard let raw = payload["pane"]?.stringValue,
                  let pane = SettingsPane(rawValue: raw)
            else {
                return .failure(HostCallErrorCode.invalid)
            }
            do {
                try await service.openSettings(pane)
                return .success(.object(["ok": .bool(true)]))
            } catch {
                return .failure(HostCallErrorCode.failed)
            }

        default:
            return .failure(HostCallErrorCode.unknown)
        }
    }
}
