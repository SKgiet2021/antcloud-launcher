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

    @Test func anUnreadableSnapshotDoesNotKeepTheMacAwake() {
        #expect(!AwakeRule.needsAwake(snapshot: .null))
    }
}
