import Foundation

/// Handles `window.minimize`, `window.maximize`, `window.close`,
/// `window.show`, and `window.showStream`.
@MainActor
public struct WindowHostHandler: HostMethodHandler {
    private let service: any WindowService

    public init(service: any WindowService) {
        self.service = service
    }

    public func handles(_ method: String) -> Bool {
        method == "window.minimize"
            || method == "window.maximize"
            || method == "window.close"
            || method == "window.show"
            || method == "window.showStream"
    }

    public func handle(method: String, payload: JSONValue) async -> HostCallResult {
        switch method {
        case "window.minimize":
            await service.minimize()
        case "window.maximize":
            await service.maximize()
        case "window.close":
            await service.close()
        case "window.show":
            await service.show()
        case "window.showStream":
            await service.showStream()
        default:
            return .failure(HostCallErrorCode.unknown)
        }
        return .success(.object(["ok": .bool(true)]))
    }
}
