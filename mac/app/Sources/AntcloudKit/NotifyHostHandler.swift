import Foundation

/// Handles `notify {title, body, kind}` through a notification service.
@MainActor
public struct NotifyHostHandler: HostMethodHandler {
    private let service: any NotificationService

    public init(service: any NotificationService) {
        self.service = service
    }

    public func handles(_ method: String) -> Bool {
        method == "notify"
    }

    public func handle(method: String, payload: JSONValue) async -> HostCallResult {
        guard method == "notify" else {
            return .failure(HostCallErrorCode.unknown)
        }
        guard let title = payload["title"]?.stringValue,
              let body = payload["body"]?.stringValue
        else {
            return .failure(HostCallErrorCode.invalid)
        }
        let kind = payload["kind"]?.stringValue
        let accepted = await service.notify(title: title, body: body, kind: kind)
        return .success(.object(["ok": .bool(accepted)]))
    }
}
