import Foundation

/// Handles `clipboard.read` and `clipboard.write`.
@MainActor
public struct ClipboardHostHandler: HostMethodHandler {
    private let service: any ClipboardService

    public init(service: any ClipboardService) {
        self.service = service
    }

    public func handles(_ method: String) -> Bool {
        method == "clipboard.read" || method == "clipboard.write"
    }

    public func handle(method: String, payload: JSONValue) async -> HostCallResult {
        switch method {
        case "clipboard.read":
            let text = service.readText() ?? ""
            return .success(.object(["text": .string(text)]))
        case "clipboard.write":
            guard let text = payload["text"]?.stringValue else {
                return .failure(HostCallErrorCode.invalid)
            }
            service.writeText(text)
            return .success(.object(["ok": .bool(true)]))
        default:
            return .failure(HostCallErrorCode.unknown)
        }
    }
}
