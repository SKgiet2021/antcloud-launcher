import Foundation
import Testing
@testable import AntcloudKit

struct RestartRuleTests {
    /// How many of twenty crashes in a row are followed by a restart.
    private func restarts(crashEvery seconds: TimeInterval) -> Int {
        var rule = RestartRule()
        return (0..<20).filter { rule.allowsRestart(at: Date(timeIntervalSinceReferenceDate: Double($0) * seconds)) }.count
    }

    /// Every restart loads the page afresh, so nobody could use the window in between.
    @Test(arguments: [1.0, 12, 40])
    func anEngineThatKeepsEndingIsNotRestartedForEver(seconds: TimeInterval) {
        #expect(restarts(crashEvery: seconds) < 20)
    }

    @Test func aRareCrashIsAlwaysRepaired() {
        #expect(restarts(crashEvery: 600) == 20)
    }
}
