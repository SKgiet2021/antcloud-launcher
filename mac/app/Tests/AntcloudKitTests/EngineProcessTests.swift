import Foundation
import Testing
@testable import AntcloudKit

/// Collects what the engine connection reports, in order.
private actor Recorder {
    private(set) var envelopes: [BridgeEnvelope] = []
    private(set) var terminations: [EngineProcess.Termination] = []
    private(set) var silences: [Bool] = []
    func add(_ envelope: BridgeEnvelope) { envelopes.append(envelope) }
    func add(_ termination: EngineProcess.Termination) { terminations.append(termination) }
    func add(silent: Bool) { silences.append(silent) }
}

/// While it answers, the next engine takes the place of the one that asked.
@MainActor private final class LateHandler: HostMethodHandler {
    private(set) var running: EngineProcess
    private let next: EngineProcess
    init(_ running: EngineProcess, next: EngineProcess) { self.running = running; self.next = next }
    func handles(_ method: String) -> Bool { true }
    func handle(method: String, payload: JSONValue) async -> HostCallResult {
        await running.shutdown()
        running = next
        return .success(.object(["ok": .bool(true)]))
    }
}

private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<250 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@Suite struct EngineProcessTests {
    private let recorder = Recorder()

    private func engine(
        _ script: String, graceful: TimeInterval = 5, term: TimeInterval = 5,
        maxLine: Int = LineFramer.defaultMaxLineBytes, patience: TimeInterval = 10
    ) -> EngineProcess {
        let recorder = recorder
        return EngineProcess(
            configuration: .init(
                executableURL: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", script],
                maxLineBytes: maxLine, gracefulShutdownTimeout: graceful, sigtermTimeout: term, patience: patience),
            onEnvelope: { envelope in Task { await recorder.add(envelope) } },
            onTermination: { termination in Task { await recorder.add(termination) } },
            onSilence: { silent in Task { await recorder.add(silent: silent) } })
    }

    @Test func repliesAndEventsArrive() async throws {
        let engine = engine(#"""
        echo noise; echo 'log line' >&2
        read line
        echo '{"__nova_event":true,"event":"settings.changed","payload":{"fps":120}}'
        echo '{"__nova_response":true,"id":5,"result":"ok","error":null}'
        cat >/dev/null
        """#)
        try await engine.start()
        engine.callFromPage(id: .int(5), method: "settings.get", payload: .null)
        let recorder = recorder
        #expect(await eventually { await recorder.envelopes.count == 2 })
        #expect(await recorder.envelopes.contains(.response(NovaResponse(id: .int(5), result: .string("ok")))))
        await engine.shutdown()
        #expect(await eventually { await recorder.terminations == [.requested(code: 0)] })
    }

    @Test func aCrashFailsWaitingCalls() async throws {
        let engine = engine("read line; exit 3")
        try await engine.start()
        engine.callFromPage(id: .int(9), method: "session.current", payload: .null)
        let recorder = recorder
        #expect(await eventually { await recorder.terminations == [.unexpected(code: 3)] })
        #expect(await eventually { await recorder.envelopes == [.response(NovaResponse(id: .int(9), error: "offline"))] })
        engine.callFromPage(id: .int(10), method: "session.current", payload: .null)
        #expect(await eventually { await recorder.envelopes.count == 2 })
    }

    /// The engine skips a line that is too long and says nothing about it.
    @Test func aCallTooLongForTheEngineIsAnswered() async throws {
        let engine = engine("cat >/dev/null", maxLine: 1000)
        try await engine.start()
        engine.callFromPage(id: .int(1), method: "clipboard.paste", payload: .string(String(repeating: "x", count: 1000)))
        let recorder = recorder
        #expect(await eventually { await recorder.envelopes == [.response(NovaResponse(id: .int(1), error: "tooLong"))] })
        await engine.shutdown()
    }

    @Test func aStuckEngineIsForcedToStop() async throws {
        let engine = engine("trap '' TERM; while :; do sleep 0.1; done", graceful: 0.2, term: 0.2)
        try await engine.start()
        try await Task.sleep(for: .milliseconds(200))
        let started = Date()
        await engine.shutdown()
        #expect(Date().timeIntervalSince(started) < 3)
        let recorder = recorder
        #expect(await eventually { await recorder.terminations == [.requested(code: nil)] })
    }

    /// Answers the call "first", and "wake" with all the others.
    private static func script(_ others: String) -> String {
        """
        answer() { echo '{"__nova_response":true,"id":'$1',"result":null,"error":null}'; }
        while read -r line; do case "$line" in
        *'"first"'*) answer 1 ;;
        \(others)
        esac; done
        """
    }

    @Test func anEngineThatHangsIsNoticed() async throws {
        let engine = engine(Self.script(#"*'"wake"'*) answer 3 ;;"#), patience: 0.15)
        try await engine.start()
        let recorder = recorder
        // It may still wait for the person to allow it the Keychain.
        engine.callFromPage(id: .int(9), method: "early", payload: .null)
        try await Task.sleep(for: .milliseconds(600))
        #expect(await recorder.silences.isEmpty)

        engine.callFromPage(id: .int(1), method: "first", payload: .null)
        engine.callFromPage(id: .int(2), method: "session.stop", payload: .null)
        #expect(await eventually { await recorder.silences == [true] })
        engine.callFromPage(id: .int(3), method: "wake", payload: .null)
        #expect(await eventually { await recorder.silences == [true, false] })
        await engine.shutdown()
    }

    @Test func aHangIsNoticedWithoutACallWhileThePCIsOn() async throws {
        let engine = engine(Self.script(""), patience: 0.15)
        try await engine.start()
        engine.callFromPage(id: .int(1), method: "first", payload: .null)
        let recorder = recorder
        #expect(await eventually { await recorder.envelopes.count == 1 })
        try await Task.sleep(for: .milliseconds(600))
        #expect(await recorder.silences.isEmpty)
        engine.keepWatch(true)
        #expect(await eventually { await recorder.silences == [true] })
        await engine.shutdown()
    }

    /// The question about a hung engine must not outlive it: "Restart" would then end the next one.
    @Test func aHangEndsWithTheEngine() async throws {
        let engine = engine(Self.script(#"*'"wake"'*) exit 4 ;;"#), patience: 0.15)
        try await engine.start()
        engine.callFromPage(id: .int(1), method: "first", payload: .null)
        engine.callFromPage(id: .int(2), method: "session.stop", payload: .null)
        let recorder = recorder
        #expect(await eventually { await recorder.silences == [true] })
        engine.callFromPage(id: .int(3), method: "wake", payload: .null)
        #expect(await eventually { await recorder.terminations == [.unexpected(code: 4)] })
        try await Task.sleep(for: .milliseconds(500))
        #expect(await recorder.silences == [true, false])
    }

    @Test func aSlowCallIsNotAHang() async throws {
        let engine = engine(Self.script(#"*'"link.status"'*) answer -1 ;;"#), patience: 0.1)
        try await engine.start()
        engine.callFromPage(id: .int(1), method: "first", payload: .null)
        engine.callFromPage(id: .int(2), method: "speedtest.run", payload: .null)
        try await Task.sleep(for: .seconds(1))
        let recorder = recorder
        #expect(await recorder.silences.isEmpty)
        // The answers to its own questions are not for the page.
        #expect(await recorder.envelopes == [.response(NovaResponse(id: .int(1)))])
        await engine.shutdown()
    }

    /// macOS may ask the person first, so an answer can take minutes.
    @MainActor @Test func aLateAnswerNeverReachesTheNextEngine() async throws {
        // Only a line read makes it speak; closing stdin must not.
        let script = #"read line && echo '{"__nova_event":true,"event":"heard"}'; cat >/dev/null"#
        let first = engine(script), second = engine(script)
        try await first.start()
        try await second.start()
        let call = HostCall(id: .int(1), method: "notify"), recorder = recorder
        let late = LateHandler(first, next: second)
        await HostCallRouter(handlers: [late]).answer(call, from: late.running)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await recorder.envelopes.isEmpty)

        await HostCallRouter(handlers: []).answer(call, from: second)
        #expect(await eventually { await recorder.envelopes == [.event(NovaEvent(event: "heard"))] })
        await second.shutdown()
    }

    @Test func aMissingEngineIsReported() async {
        let engine = EngineProcess(configuration: .init(executableURL: URL(fileURLWithPath: "/nonexistent/engine")))
        let error = await #expect(throws: EngineProcessError.self) { try await engine.start() }
        // Shown to the person, so it has to be the reason and not "error 1".
        #expect(error?.localizedDescription.contains("EngineProcessError") == false)
    }
}
