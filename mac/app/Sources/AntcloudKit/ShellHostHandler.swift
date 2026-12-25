import Foundation

/// Handles `shell.openUrl`, `shell.revealFile`, and `shell.openSettings`.
@MainActor
public struct ShellHostHandler: HostMethodHandler {
    private let service: any ShellService

    public init(service: any ShellService) {
        self.service = service
    }

    /// Web pages over https, and the support address. Nothing else, so a bad
    /// link can never open a file or another app.
    public nonisolated static func isAllowed(_ url: URL) -> Bool {
        if url.absoluteString == "mailto:support@antcloud.co" { return true }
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
