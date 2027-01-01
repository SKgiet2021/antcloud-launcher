import CoreGraphics
import Foundation
import JavaScriptCore
import Testing
@testable import AntcloudKit

struct ProtocolTests {
    @Test func framerJoinsPartialLinesAndSkipsEmptyOnes() {
        var framer = LineFramer()
        #expect(framer.append(Data("{\"a\"".utf8)).isEmpty)
        #expect(framer.append(Data(":1}\r\n\n{\"b\":2}\n{".utf8)) == [Data("{\"a\":1}".utf8), Data("{\"b\":2}".utf8)])
        #expect(framer.finish() == Data("{".utf8))
    }

    @Test func framerLeavesOutOnlyTheLineThatIsTooLong() {
        var framer = LineFramer(maxLineBytes: 8)
        #expect(framer.append(Data("one\n123456789".utf8)) == [Data("one".utf8)])
        #expect(framer.append(Data("still the same line".utf8)).isEmpty)
        #expect(framer.append(Data("its end\ntwo\n".utf8)) == [Data("two".utf8)])
        #expect(framer.append(Data("three\n123456789\n12345678\n".utf8)) == [Data("three".utf8), Data("12345678".utf8)])
        #expect(framer.skippedLines == 2)
    }

    @Test func envelopesSurviveARoundTrip() throws {
        let envelopes: [BridgeEnvelope] = [
            .call(NovaCall(id: .int(1), method: "session.start", payload: .object(["keepAlive": .bool(true)]))),
            .response(NovaResponse(id: .int(1), result: .array([.double(1.5), .null, .string("é\n\u{2028}")]))),
            .response(NovaResponse(id: .int(2), error: "offline")),
            .event(NovaEvent(event: "settings.changed", payload: .object(["fps": .int(120)]))),
            .hostCall(HostCall(id: .string("h1"), method: "window.show")),
            .hostResponse(HostResponse(id: .string("h1"), result: .bool(true))),
        ]
        for envelope in envelopes {
            let line = try BridgeCodec.encodeLine(envelope)
            #expect(line.filter { $0 == 0x0A }.count == 1)
            #expect(try BridgeCodec.decode(line.dropLast()) == envelope)
        }
    }

    @Test func pageMessagesMustBeCalls() {
        #expect(BridgeCodec.decodePageCall(#"{"__nova_call":true,"id":7,"method":"settings.get"}"#)?.method == "settings.get")
        #expect(BridgeCodec.decodePageCall(#"{"__host_response":true,"id":7}"#) == nil)
        #expect(BridgeCodec.decodePageCall("settings.get") == nil)
        #expect(BridgeCodec.decodePageCall(["__nova_call": true, "id": 7, "method": "settings.get"]) == nil)
    }

    /// What the native side gets when a freshly loaded page makes this call.
    private func call(_ invocation: String) throws -> NovaCall {
        let page = try #require(JSContext())
        page.evaluateScript("""
        var sent = [];
        var window = { webkit: { messageHandlers: { nova: { postMessage: (m) => sent.push(m) } } } };
        """)
        page.evaluateScript(BridgeScript.injection)
        page.evaluateScript("window.nova.invoke(\(invocation));")
        return try #require(BridgeCodec.decodePageCall(page.evaluateScript("sent[0]").toObject() as Any))
    }

    /// A late answer to a call from before a reload must not settle a new call.
    @Test func everyPageLoadNumbersItsCallsAnew() throws {
        var ids: [Int64] = []
        for _ in 0..<2 {
            let call = try call("'settings.get', null")
            let id = try #require(call.id.intValue)
            ids.append(id)
            // The engine only takes whole numbers, written without an exponent.
            let line = String(decoding: try BridgeCodec.encodeLine(.call(call)), as: UTF8.self)
            #expect(line.contains("\"id\":\(id)"))
            Thread.sleep(forTimeInterval: 0.005)
        }
        #expect(ids[1] - ids[0] >= 1000)
    }

    /// A call that cannot be read is never answered, and the page waits for ever.
    @Test func everythingThePageSendsCanBeRead() throws {
        let call = try call(#"'x', { fps: NaN, at: new Date(0), left: undefined, cut: '\u{1F600}'.slice(0, 1), whole: '\u{1F600}\u2028' }"#)
        #expect(call.payload == .object([
            "fps": .null, "at": .string("1970-01-01T00:00:00.000Z"), "cut": .string("\u{FFFD}"), "whole": .string("\u{1F600}\u{2028}"),
        ]))
        #expect(try self.call("'x'").payload == .null)
    }

    @Test func textCannotBreakOutOfTheScript() throws {
        let json = "\"</script>\u{2028}\\\"); alert(1); (\""
        let script = BridgeScript.receiveJavaScript(json: json)
        #expect(!script.contains("\u{2028}") && !script.contains("</script>"))
        // The text must be exactly one string literal that reads back unchanged.
        let prefix = "window.__novaReceive(JSON.parse(", suffix = "));"
        #expect(script.hasPrefix(prefix) && script.hasSuffix(suffix))
        let literal = Data(script.dropFirst(prefix.count).dropLast(suffix.count).utf8)
        #expect(try JSONDecoder().decode(String.self, from: literal) == json)
    }

    @Test func windowIgnoresEmptyDisplaysDuringScreenRemoval() {
        let lost = CGRect(x: 4100, y: 200, width: 1200, height: 740)
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(WindowGeometry.constrained(lost, toVisibleFrames: [.zero, main])
            == WindowGeometry.constrained(lost, toVisibleFrames: [main]))
        #expect(WindowGeometry.constrained(lost, toVisibleFrames: [.zero]) == lost)
    }

    @Test func windowReturnsToAVisibleScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let inside = CGRect(x: 100, y: 80, width: 1180, height: 780)
        #expect(WindowGeometry.constrained(inside, toVisibleFrames: [screen]) == inside)
        let lost = WindowGeometry.constrained(CGRect(x: 4000, y: -900, width: 1180, height: 780), toVisibleFrames: [screen])
        #expect(screen.contains(lost))
    }
}

@MainActor
struct HostCallTests {
    final class Shell: ShellService {
        var opened: [URL] = []
        func openURL(_ url: URL) async throws { opened.append(url) }
        func revealFile(_ path: String) async throws { throw CocoaError(.fileNoSuchFile) }
        func openSettings(_ pane: SettingsPane) async throws {}
    }

    @Test func onlySecureLinksOpen() async {
        let shell = Shell()
        let router = HostCallRouter(handlers: [ShellHostHandler(service: shell)])
        for bad in ["http://antcloud.co", "file:///etc/passwd", "javascript:alert(1)", "mailto:someone@example.com", ""] {
            #expect(await router.route(method: "shell.openUrl", payload: .object(["url": .string(bad)])) == .failure("invalid"))
        }
        _ = await router.route(method: "shell.openUrl", payload: .object(["url": .string("https://antcloud.co/plans")]))
        #expect(shell.opened.map(\.absoluteString) == ["https://antcloud.co/plans"])
        #expect(await router.route(method: "shell.revealFile", payload: .object(["path": .string("/nope")])) == .failure("failed"))
        #expect(await router.route(method: "shell.format", payload: .null) == .failure("unknown"))
    }
}

@Test func onlyTheOwnAIPagesOpenWithoutHttps() {
    func ok(_ text: String) -> Bool { URL(string: text).map(ShellHostHandler.isAllowed) ?? false }
    #expect(ok("http://127.0.0.1:8188"))
    #expect(ok("http://127.0.0.1:27860"))
    #expect(!ok("http://127.0.0.1:47812"))
    #expect(!ok("http://127.0.0.1:8188/evil"))
    #expect(!ok("http://user@127.0.0.1:8188"))
    #expect(!ok("http://example.com:8188"))
    #expect(ok("https://antcloud.co/pricing"))
}
