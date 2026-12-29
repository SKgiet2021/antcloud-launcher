import Foundation

public enum HostCallErrorCode {
    public static let unknown = "unknown"
    public static let invalid = "invalid"
    public static let failed = "failed"
}

/// Outcome of handling one host call. Success carries the JSON `result`;
/// failure carries the string sent as `error` on the wire.
public enum HostCallResult: Equatable, Sendable {
    case success(JSONValue)
    case failure(String)
}

@MainActor
public protocol HostMethodHandler: Sendable {
    func handles(_ method: String) -> Bool
    func handle(method: String, payload: JSONValue) async -> HostCallResult
}

public enum SettingsPane: String, CaseIterable, Sendable {
    case microphone
    case screenRecording
    case notifications
    case sound
}

public protocol NotificationService: Sendable {
    /// Delivers a notification and returns whether it was accepted.
    func notify(title: String, body: String, kind: String?) async -> Bool
}

@MainActor
public protocol ShellService: Sendable {
    func openURL(_ url: URL) async throws
    func revealFile(_ path: String) async throws
    func openSettings(_ pane: SettingsPane) async throws
}

@MainActor
public protocol WindowService: Sendable {
    func minimize() async
    func maximize() async
    func close() async
    func show() async
    func showStream() async
}

@MainActor
public protocol ClipboardService: Sendable {
    func readText() -> String?
    func writeText(_ text: String)
}

@MainActor
public final class HostCallRouter {
    private let handlers: [any HostMethodHandler]

    public init(handlers: [any HostMethodHandler]) {
        self.handlers = handlers
    }

    public convenience init(
        shell: ShellHostHandler,
        window: WindowHostHandler,
        notify: NotifyHostHandler,
        clipboard: ClipboardHostHandler
    ) {
        self.init(handlers: [shell, window, notify, clipboard])
    }

    public func route(method: String, payload: JSONValue) async -> HostCallResult {
        for handler in handlers where handler.handles(method) {
            return await handler.handle(method: method, payload: payload)
        }
        return .failure(HostCallErrorCode.unknown)
    }

    public func respond(to call: HostCall) async -> HostResponse {
        switch await route(method: call.method, payload: call.payload) {
        case .success(let result):
            return HostResponse(id: call.id, result: result, error: nil)
        case .failure(let error):
            return HostResponse(id: call.id, result: .null, error: error)
        }
    }

    /// Carries out the call and answers the engine that asked, and only that one:
    /// an engine started in the meantime counts its calls from 1 again.
    public func answer(_ call: HostCall, from engine: EngineProcess) async {
        let response = await respond(to: call)
        try? engine.send(.hostResponse(response))
    }
}
