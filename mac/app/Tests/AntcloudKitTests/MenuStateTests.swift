import Foundation
import Testing
@testable import AntcloudKit

struct MenuStateTests {
    private func state(_ fields: [String: JSONValue]) -> MenuState {
        MenuState(payload: .object(fields))
    }

    @Test func closeWarningOnlyAppliesToTheSameRunningSession() {
        let original = state(["machineOn": .bool(true), "sessionId": .string("first")])
        #expect(original.canTurnOff("first"))
        #expect(!MenuState().canTurnOff("first"))
        let newer = state(["machineOn": .bool(true), "sessionId": .string("second")])
        #expect(!newer.canTurnOff("first"))
    }

    @Test func closeCanCancelOnlyTheMatchingLeaseWait() {
        let lease = state(["waiting": .bool(true), "startWaits": .bool(true), "sessionId": .string("first")])
        #expect(lease.canTurnOff("first"))
        #expect(!lease.canTurnOff("second"))
        let queue = state(["waiting": .bool(true), "sessionId": .string("first")])
        #expect(!queue.canTurnOff("first"))
    }

    @Test func nothingButHelpWorksBeforeThePageHasSpoken() {
        let allowed = MenuCommand.allCases.filter { MenuState().allows($0) }
        #expect(allowed == [.shortcuts, .legal])
    }

    @Test func anIdlePCCanOnlyBeStarted() {
        let idle = state(["signedIn": .bool(true), "canStart": .bool(true)])
        #expect(idle.allows(.start))
        #expect(!idle.allows(.stop))
        #expect(!idle.allows(.record))
        #expect(!idle.allows(.screenshot))
        #expect(!idle.allows(.showStream))
        #expect(idle.allows(.settings))
    }

    @Test func waitingInLineCanBeStoppedButIsNoPCThatIsOn() {
        let waiting = state(["signedIn": .bool(true), "waiting": .bool(true)])
        #expect(!waiting.machineOn)
        #expect(waiting.allows(.stop) && !waiting.allows(.start) && !waiting.allows(.showStream))
        #expect(waiting.title(for: .stop) == "Stop Waiting…")
    }

    @Test func aStreamCanBeRecordedStoppedAndShown() {
        let live = state(["signedIn": .bool(true), "machineOn": .bool(true), "streaming": .bool(true)])
        #expect(!live.allows(.start))
        #expect(live.allows(.stop) && live.allows(.record) && live.allows(.screenshot))
        #expect(live.allows(.showStream) && live.allows(.sendClipboard))
        #expect(!live.allows(.pause))
        #expect(live.title(for: .record) == "Start Recording")
    }

    @Test func recordingItemsFollowTheRecording() {
        var live = state(["streaming": .bool(true), "recording": .string("Recording")])
        #expect(live.title(for: .record) == "Stop Recording")
        #expect(live.title(for: .pause) == "Pause Recording")
        live.recording = .paused
        #expect(live.title(for: .pause) == "Resume Recording")
        #expect(live.allows(.pause))
        live.recording = .finalizing
        #expect(!live.allows(.record) && !live.allows(.pause))
    }

    @Test func aParkedStreamIsReturnedTo() {
        let kept = state(["signedIn": .bool(true), "machineOn": .bool(true), "kept": .bool(true)])
        #expect(kept.allows(.showStream) && kept.allows(.stop))
        #expect(!kept.allows(.record))
        #expect(kept.title(for: .showStream) == "Return to Stream")
    }

    @Test func theSmallStreamOnlyWorksWithALiveStreamAndCarriesItsTick() {
        let live = state(["signedIn": .bool(true), "streaming": .bool(true), "mini": .bool(true)])
        #expect(live.allows(.smallStream))
        #expect(live.title(for: .smallStream) == "Small Stream")
        #expect(live.mini)
        #expect(!MenuCommand.smallStream.needsWindow)
        #expect(!state(["signedIn": .bool(true), "kept": .bool(true)]).allows(.smallStream))
        #expect(!state(["signedIn": .bool(true)]).allows(.smallStream))
    }

    @Test func theSaveReplayItemFollowsTheLiveStreamLikeTheScreenshot() {
        let live = state(["signedIn": .bool(true), "streaming": .bool(true)])
        #expect(live.allows(.saveReplay))
        #expect(live.allows(.saveReplay) == live.allows(.screenshot))
        #expect(live.title(for: .saveReplay) == "Save Instant Replay")
        #expect(MenuCommand.saveReplay.rawValue == "save-replay")
        #expect(!MenuCommand.saveReplay.needsWindow)
        #expect(!state(["signedIn": .bool(true), "kept": .bool(true)]).allows(.saveReplay))
        #expect(!state(["signedIn": .bool(true)]).allows(.saveReplay))
    }

    @Test func oddPayloadsAreHarmless() {
        #expect(MenuState(payload: .null) == MenuState())
        #expect(state(["recording": .string("Exploding"), "machineOn": .string("yes")]) == MenuState())
    }
}
