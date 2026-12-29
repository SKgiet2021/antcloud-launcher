import Testing
@testable import AntcloudKit

struct AwakeRuleTests {
    private func needsAwake(_ state: String) -> Bool {
        AwakeRule.needsAwake(snapshot: .object(["state": .string(state)]))
    }

    @Test(arguments: ["Starting", "Booting", "Ready", "Connecting", "Streaming", "KeepAlive"])
    func theMacStaysAwakeWhileThePCIsOn(state: String) {
        #expect(needsAwake(state))
    }

    @Test(arguments: ["LoggedOut", "Idle", "Cooldown", "Error", ""])
    func theMacMaySleepWhenThePCIsOff(state: String) {
        #expect(!needsAwake(state))
    }

    /// Start was pressed, and the PC comes by itself once the last session has ended.
    @Test func theMacStaysAwakeWhileAStartWaits() {
        #expect(AwakeRule.needsAwake(snapshot: .object(["state": .string("Cooldown"), "startWaits": .bool(true)])))
        #expect(!AwakeRule.needsAwake(snapshot: .object(["state": .string("Cooldown"), "startWaits": .bool(false)])))
    }

    @Test func anUnreadableSnapshotDoesNotKeepTheMacAwake() {
        #expect(!AwakeRule.needsAwake(snapshot: .null))
    }
}
