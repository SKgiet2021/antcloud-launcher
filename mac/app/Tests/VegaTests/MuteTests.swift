import AppKit
import Foundation
import Testing
import VegaKit
@testable import Vega

@Suite("Mute in a live talk") @MainActor
struct MuteTests {
    private static func makeModel() -> Model {
        let keys = VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let folder = base.appending(path: "antcloud-mute-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let supply = Supply(settings: VegaSettings(), keys: keys, routinesFile: folder.appending(path: "r.json"))
        return Model(supply: supply, notesFile: folder.appending(path: "n.json"))
    }

    private func waitUntil(_ timeout: Duration = .seconds(2), _ what: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return what()
    }

    @Test func theMuteButtonTogglesOnlyInALiveTalk() {
        let model = Self.makeModel()
        model.toggleMute()
        #expect(!model.muted)
        #expect(!model.muteShortcut)

        model.pretend(.idle, talk: TalkPretend(state: .listening))
        #expect(model.talkLine != nil)
        model.toggleMute()
        #expect(model.muted)
        model.toggleMute()
        #expect(!model.muted)
        model.endTalking()
        #expect(!model.muted)
    }

    @Test func aNewTalkStartsUnmutedAndEndingForgetsTheMute() async {
        let model = Self.makeModel()
        let first = PretendLine()
        model.beginTalking(first, web: nil, choice: LiveChoice(), alone: true)
        #expect(model.talkLine != nil)
        #expect(!model.muted)
        model.toggleMute()
        #expect(model.muted)
        model.toggleMute()
        #expect(!model.muted)
        model.toggleMute()
        #expect(model.muted)

        // Ending the talk, by the button or any other way, forgets the mute.
        model.endTalking()
        #expect(!model.muted)
        #expect(model.talkLine == nil)
        model.toggleMute()
        #expect(!model.muted)

        // A new talk begins with the microphone open again.
        let second = PretendLine()
        model.beginTalking(second, web: nil, choice: LiveChoice(), alone: true)
        #expect(!model.muted)
        model.toggleMute()
        #expect(model.muted)
        model.endTalking()
        #expect(!model.muted)
        await first.close()
        await second.close()
    }

    @Test func aReconnectInsideTheSameTalkKeepsTheMute() async throws {
        let model = Self.makeModel()
        model.pretend(.idle, talk: TalkPretend(state: .listening))
        let line = try #require(model.pretendLine)
        #expect(await waitUntil { model.talkLine?.state == .listening })
        model.toggleMute()
        #expect(model.muted)

        // The live line drops and comes back inside the same talk: the owner is still muted.
        line.push(.reconnecting)
        #expect(await waitUntil { model.talkLine?.state == .reconnecting })
        #expect(model.muted)
        #expect(model.talkLine != nil)

        line.push(.ready)
        #expect(await waitUntil { model.talkLine?.state == .listening })
        #expect(model.muted)
        #expect(model.talkLine != nil)

        model.endTalking()
        #expect(!model.muted)
    }

    @Test func theMuteShortcutExistsOnlyWhileALiveTalkIsOpen() {
        #expect(VegaController.muteShortcutNeeded(talkOpen: true, enabled: true, ended: false, shutDown: false))
        // No talk open: End was pressed, the talk failed, or none started yet.
        #expect(!VegaController.muteShortcutNeeded(talkOpen: false, enabled: true, ended: false, shutDown: false))
        // Settings off, Vega stopping everything, or the app quitting.
        #expect(!VegaController.muteShortcutNeeded(talkOpen: true, enabled: false, ended: false, shutDown: false))
        #expect(!VegaController.muteShortcutNeeded(talkOpen: true, enabled: true, ended: true, shutDown: false))
        #expect(!VegaController.muteShortcutNeeded(talkOpen: true, enabled: true, ended: false, shutDown: true))
    }

    @Test func theRowSaysWhenTheMicrophoneIsMutedAndWhenVegaNeedsAnAnswer() {
        #expect(TalkWords.status(muted: false, asking: false) == nil)
        #expect(TalkWords.status(muted: false, asking: true) == nil)
        #expect(TalkWords.status(muted: true, asking: false) == "Muted, I can't hear you")
        #expect(TalkWords.status(muted: true, asking: true) == "Muted. Unmute to answer her")

        let muted = TalkWords.line(speaking: false, said: "", state: .listening, heard: "open Steam", muted: true)
        #expect(muted.text == "Muted, I can't hear you")
        #expect(!muted.vega && muted.quiet)

        let reconnecting = TalkWords.line(speaking: false, said: "", state: .reconnecting, heard: "", muted: true)
        #expect(reconnecting.text == "Muted, I can't hear you")

        let asking = TalkWords.line(speaking: false, said: "", state: .listening, heard: "", muted: true, asking: true)
        #expect(asking.text == "Muted. Unmute to answer her")

        let listening = TalkWords.line(speaking: false, said: "", state: .listening, heard: "", muted: false)
        #expect(listening.text == "I'm listening")
        #expect(listening.quiet)

        let heard = TalkWords.line(speaking: false, said: "", state: .listening, heard: "open Steam", muted: false)
        #expect(heard.text == "open Steam")
        #expect(!heard.quiet)

        // What Vega says stays in sight while muted; the warm Unmute button says the rest.
        let speaking = TalkWords.line(speaking: true, said: "Sure.", state: .listening, heard: "", muted: true)
        #expect(speaking.text == "Sure.")
        #expect(speaking.vega)
    }

    @Test func theMuteButtonNamesItsKeyOnlyWhenMacOSGaveIt() {
        #expect(MuteWords.title(muted: false) == "Mute")
        #expect(MuteWords.title(muted: true) == "Unmute")
        #expect(MuteWords.symbol(muted: false) == "mic.fill")
        #expect(MuteWords.symbol(muted: true) == "mic.slash.fill")
        #expect(MuteWords.label(muted: false) == "Mute microphone")
        #expect(MuteWords.label(muted: true) == "Unmute microphone")
        #expect(MuteWords.help(muted: false, shortcut: true) == "Mute (Control-Option-M)")
        #expect(MuteWords.help(muted: true, shortcut: true) == "Unmute (Control-Option-M)")
        #expect(MuteWords.help(muted: false, shortcut: false) == "Mute")
        #expect(MuteWords.help(muted: true, shortcut: false) == "Unmute")
        #expect(MuteWords.announcement(muted: true) == "Microphone muted")
        #expect(MuteWords.announcement(muted: false) == "Microphone on")
        for name in [MuteWords.symbol(muted: false), MuteWords.symbol(muted: true)] {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }

    @Test func theMutedButtonStaysReadableAndBigEnoughToHit() {
        #expect(MuteButtonStyle.height >= 32)
        #expect(MuteButtonStyle.width >= 88)
        // Dark ink on the warm amber fill of the muted button, the same ink as the mint main button.
        let ink = Ink(0.02, 0.12, 0.12)
        #expect(ink.contrast(against: BarPalette.amberInk) >= 4.5)
        // The white word on the open microphone button over the dark backing, over a bright and a dark picture.
        for picture in [Ink(1, 1, 1), Ink(0, 0, 0)] {
            #expect(BarPalette.primaryInk.contrast(against: BarPalette.backing(over: picture)) >= 4.5)
        }
    }
}
