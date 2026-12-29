import Testing
import VegaKit
@testable import Vega

@Suite("Agent owner")
struct AgentOwnerRunTests {
    @Test func ownerIsAKindAndNotJudgedByThePicture() {
        #expect(AgentRun.kind(of: .owner("type your password")) == "owner")
        #expect(!AgentRun.kind(of: .owner("type your password")).contains("password"))
        #expect(!AgentRun.stuck(end: .did, changed: false, act: .owner("solve the captcha")))
    }
}
