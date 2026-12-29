import Foundation
import Testing
@testable import AntcloudKit

private actor AppCallRecorder {
    private(set) var envelopes: [BridgeEnvelope] = []
    private(set) var terminations: [EngineProcess.Termination] = []
    func add(_ envelope: BridgeEnvelope) { envelopes.append(envelope) }
    func add(_ termination: EngineProcess.Termination) { terminations.append(termination) }
}

private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<250 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@Suite struct EngineProcessAppCallTests {
    @Test func appCallsCarryTheirOwnIdAndFailOfflineWhenTheEngineIsGone() async throws {
        let recorder = AppCallRecorder()
        let script = #"""
        read line
        case "$line" in
        *'"id":-2'*) echo '{"__nova_response":true,"id":-2,"result":{"ok":true},"error":null}' ;;
        esac
        exit 3
        """#
        let engine = EngineProcess(
            configuration: .init(
                executableURL: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", script],
                gracefulShutdownTimeout: 5,
                sigtermTimeout: 5
            ),
            onEnvelope: { envelope in Task { await recorder.add(envelope) } },
            onTermination: { termination in Task { await recorder.add(termination) } }
        )
        try await engine.start()
        engine.callFromApp(id: .int(-2), method: "session.current", payload: .null)

        #expect(await eventually {
            await recorder.envelopes.contains(.response(
                NovaResponse(id: .int(-2), result: .object(["ok": .bool(true)]))
            ))
        })
        #expect(await eventually { await recorder.terminations == [.unexpected(code: 3)] })

        engine.callFromApp(id: .int(-3), method: "session.current", payload: .null)
        #expect(await eventually {
            await recorder.envelopes.contains(.response(
                NovaResponse(id: .int(-3), result: .null, error: "offline")
            ))
        })
    }
}
