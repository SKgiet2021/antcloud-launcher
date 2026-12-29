import CoreGraphics
import Foundation
import ImageIO

/// The made-up Windows desktop in `practice/`, driven through a hidden Chrome. For trying things without a real PC.
public struct PracticePC: PC, Helper {
    let base: URL
    public init(port: Int) { base = URL(string: "http://127.0.0.1:\(port)/")! }

    public func look() async throws -> CGImage {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "look"))
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PilotError.pc("The practice PC sent no picture.") }
        return image
    }
    public func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double) async throws {
        try await send(["do": "click", "x": p.x, "y": p.y, "button": button.rawValue, "count": count, "hold": hold])
    }
    public func click(_ p: CGPoint, button: MouseButton, count: Int, hold: Double, with keys: [String]) async throws {
        try await send(["do": "click", "x": p.x, "y": p.y, "button": button.rawValue, "count": count, "hold": hold, "modifiers": keys])
    }
    public func hover(_ p: CGPoint) async throws { try await send(["do": "hover", "x": p.x, "y": p.y]) }
    public func drag(from a: CGPoint, to b: CGPoint, hold: Double) async throws {
        try await send(["do": "drag", "x": a.x, "y": a.y, "x2": b.x, "y2": b.y, "hold": hold])
    }
    public func scroll(at p: CGPoint, down: Bool, notches: Int) async throws { try await send(["do": "scroll", "x": p.x, "y": p.y, "dy": (down ? 1 : -1) * notches * 100]) }
    public func type(_ text: String) async throws { try await send(["do": "type", "text": text]) }
    public func press(_ keys: KeyPress) async throws { try await send(["do": "press", "key": keys.key, "modifiers": keys.modifiers]) }
    public func hold(_ keys: KeyPress, seconds: Double) async throws {
        try await send(["do": "hold", "key": keys.key, "modifiers": keys.modifiers, "seconds": seconds])
    }

    public func reset(_ patch: [String: Any] = [:]) async throws { try await send(["do": "reset", "patch": patch]) }
    public func state() async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "state"))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    /// The skill rooms' own questions, such as "rooms" and "judge".
    public func ask(_ what: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: base.appending(path: what))
        if let body { request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let got = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PilotError.pc(String(decoding: data, as: UTF8.self)) }
        return got
    }

    public func lists() async throws -> HelperLists {
        let (data, response) = try await URLSession.shared.data(from: base.appending(path: "pc/lists"))
        guard (response as? HTTPURLResponse)?.statusCode == 200, let lists = try? JSONDecoder().decode(HelperLists.self, from: data) else {
            throw PilotError.cant("The practice PC sent no helper lists.")
        }
        return lists
    }

    public func controls() async throws -> ControlList? {
        try ControlList.read(try await URLSession.shared.data(from: base.appending(path: "pc/controls")).0)
    }

    public func run(_ command: Command) async throws -> String {
        var request = URLRequest(url: base.appending(path: "pc/do"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = command.body
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw PilotError.cant(PCHelper.down) }
        let said = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["say"] as? String
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PilotError.cant(said.flatMap { $0.isEmpty ? nil : $0 } ?? "The practice PC could not do that.")
        }
        return said.flatMap { $0.isEmpty ? nil : $0 } ?? "Done."
    }

    private func send(_ body: [String: Any]) async throws {
        var request = URLRequest(url: base.appending(path: "do"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PilotError.pc(String(decoding: data, as: UTF8.self)) }
    }
}
