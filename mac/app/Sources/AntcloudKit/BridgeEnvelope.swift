import Foundation

/// The JSON envelopes exchanged between the page, the native host and the
/// engine. Every envelope serializes to exactly one line of UTF-8 JSON.
public enum BridgeEnvelope: Equatable, Sendable {
    case call(NovaCall)
    case response(NovaResponse)
    case event(NovaEvent)
    case hostCall(HostCall)
    case hostResponse(HostResponse)
}

public struct NovaCall: Equatable, Sendable {
    public var id: JSONValue
    public var method: String
    public var payload: JSONValue

    public init(id: JSONValue, method: String, payload: JSONValue = .null) {
        self.id = id
        self.method = method
        self.payload = payload
    }
}

public struct NovaResponse: Equatable, Sendable {
    public var id: JSONValue
    public var result: JSONValue
    public var error: String?

    public init(id: JSONValue, result: JSONValue = .null, error: String? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }
}

public struct NovaEvent: Equatable, Sendable {
    public var event: String
    public var payload: JSONValue

    public init(event: String, payload: JSONValue = .null) {
        self.event = event
        self.payload = payload
    }
}

public struct HostCall: Equatable, Sendable {
    public var id: JSONValue
    public var method: String
    public var payload: JSONValue

    public init(id: JSONValue, method: String, payload: JSONValue = .null) {
        self.id = id
        self.method = method
        self.payload = payload
    }
}

public struct HostResponse: Equatable, Sendable {
    public var id: JSONValue
    public var result: JSONValue
    public var error: String?

    public init(id: JSONValue, result: JSONValue = .null, error: String? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }
}

public enum BridgeCodecError: Error, Equatable, Sendable {
    case invalidJSON
    case notAnEnvelope
    case missingField(String)
}

public enum BridgeCodec {
    // MARK: Encoding

    public static func encode(_ envelope: BridgeEnvelope) throws -> Data {
        let object: JSONValue
        switch envelope {
        case .call(let call):
            object = .object([
                "__nova_call": .bool(true),
                "id": call.id,
                "method": .string(call.method),
                "payload": call.payload,
            ])
        case .response(let response):
            object = .object([
                "__nova_response": .bool(true),
                "id": response.id,
                "result": response.result,
                "error": response.error.map { .string($0) } ?? .null,
            ])
        case .event(let event):
            object = .object([
                "__nova_event": .bool(true),
                "event": .string(event.event),
                "payload": event.payload,
            ])
        case .hostCall(let call):
            object = .object([
                "__host_call": .bool(true),
                "id": call.id,
                "method": .string(call.method),
                "payload": call.payload,
            ])
        case .hostResponse(let response):
            object = .object([
                "__host_response": .bool(true),
                "id": response.id,
                "result": response.result,
                "error": response.error.map { .string($0) } ?? .null,
            ])
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(object)
    }

    public static func encodeLine(_ envelope: BridgeEnvelope) throws -> Data {
        var data = try encode(envelope)
        data.append(0x0A)
        return data
    }

    /// Encodes an envelope as a single-line UTF-8 string without newline.
    public static func encodeString(_ envelope: BridgeEnvelope) throws -> String {
        let data = try encode(envelope)
        guard let string = String(data: data, encoding: .utf8) else {
            throw BridgeCodecError.invalidJSON
        }
        return string
    }

    // MARK: Decoding

    public static func decode(_ data: Data) throws -> BridgeEnvelope {
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw BridgeCodecError.invalidJSON
        }
        guard case .object(let fields) = value else {
            throw BridgeCodecError.notAnEnvelope
        }
        return try decodeObject(fields)
    }

    public static func decodeObject(_ fields: [String: JSONValue]) throws -> BridgeEnvelope {
        if fields["__nova_call"]?.boolValue == true {
            return .call(NovaCall(
                id: try required("id", fields),
                method: try requiredString("method", fields),
                payload: fields["payload"] ?? .null
            ))
        }
        if fields["__nova_response"]?.boolValue == true {
            return .response(NovaResponse(
                id: try required("id", fields),
                result: fields["result"] ?? .null,
                error: try optionalError(fields)
            ))
        }
        if fields["__nova_event"]?.boolValue == true {
            return .event(NovaEvent(
                event: try requiredString("event", fields),
                payload: fields["payload"] ?? .null
            ))
        }
        if fields["__host_call"]?.boolValue == true {
            return .hostCall(HostCall(
                id: try required("id", fields),
                method: try requiredString("method", fields),
                payload: fields["payload"] ?? .null
            ))
        }
        if fields["__host_response"]?.boolValue == true {
            return .hostResponse(HostResponse(
                id: try required("id", fields),
                result: fields["result"] ?? .null,
                error: try optionalError(fields)
            ))
        }
        throw BridgeCodecError.notAnEnvelope
    }

    /// Decodes a message posted by the page through WKScriptMessage.
    /// Returns `nil` for anything that is not the text of a nova call.
    public static func decodePageCall(_ message: Any) -> NovaCall? {
        guard let json = message as? String,
              case .call(let call)? = try? decode(Data(json.utf8))
        else { return nil }
        return call
    }

    private static func required(_ key: String, _ fields: [String: JSONValue]) throws -> JSONValue {
        guard let value = fields[key], value != .null else {
            throw BridgeCodecError.missingField(key)
        }
        return value
    }

    private static func requiredString(_ key: String, _ fields: [String: JSONValue]) throws -> String {
        guard let value = fields[key]?.stringValue else {
            throw BridgeCodecError.missingField(key)
        }
        return value
    }

    private static func optionalError(_ fields: [String: JSONValue]) throws -> String? {
        guard let value = fields["error"], value != .null else { return nil }
        guard let string = value.stringValue else {
            throw BridgeCodecError.missingField("error")
        }
        return string
    }
}
