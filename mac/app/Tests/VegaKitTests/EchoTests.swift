import Foundation
import Testing
@testable import VegaKit

@Suite("Owner Echo")
struct OwnerEchoTests {
    private func said(_ text: String, ago: Duration = .seconds(1)) -> [OwnerEcho.Said] {
        [OwnerEcho.Said(text: text, ago: ago)]
    }

    @Test func dropsAFullEchoIgnoringCaseAndPunctuation() {
        let voice = said("Click the Save button now.")
        #expect(OwnerEcho.clean("click, THE save BUTTON now!", said: voice) == "")
        #expect(OwnerEcho.clean("Click the save button", said: voice) == "")
    }

    @Test func neverDropsAShortSentence() {
        let voice = said("Click the save button now")
        #expect(OwnerEcho.clean("Click the", said: voice) == "Click the")
        #expect(OwnerEcho.clean("Click the save", said: voice) == "Click the save")
        #expect(OwnerEcho.clean("Click the save button", said: [] ) == "Click the save button")
    }

    @Test func dropsAtEightyPercentAndKeepsTheRest() {
        let voice = said("click the save button")
        // Four of five words are Vega's: 80 percent.
        #expect(OwnerEcho.clean("click the save button now", said: voice) == "")
        // Only the beginning is an echo: the rest stays.
        #expect(OwnerEcho.clean("Click the save button, open the menu", said: voice) == "open the menu")
        #expect(OwnerEcho.clean("click the save button open the menu", said: voice) == "open the menu")
    }

    @Test func wordsMustComeInTheSameOrder() {
        let voice = said("now button save the click")
        #expect(OwnerEcho.clean("click the save button now", said: voice) == "click the save button now")
    }

    @Test func stopWordsAreNeverDropped() {
        let voice = said("click the save button stop")
        for stop in ["stop", "cancel", "no", "halt", "रुको", "नहीं"] {
            let text = "click the save button \(stop)"
            #expect(OwnerEcho.clean(text, said: voice + said(text)) == text)
        }
        #expect(OwnerEcho.clean("Click the save button. No!", said: voice) == "Click the save button. No!")
    }

    @Test func worksInAnyAlphabet() {
        let voice = said("मुझे सेटिंग्स खोलो अभी")
        #expect(OwnerEcho.clean("मुझे सेटिंग्स खोलो अभी", said: voice) == "")
        let moved = said("मुझे सेटिंग्स खोलो अभी")
        #expect(OwnerEcho.clean("मुझे सेटिंग्स खोलो अभी, फिर बंद करो", said: moved) == "फिर बंद करो")
    }

    @Test func onlyWordsSaidInTheLastTwelveSecondsCount() {
        #expect(OwnerEcho.clean("click the save button now", said: said("click the save button now", ago: .seconds(11))) == "")
        #expect(OwnerEcho.clean("click the save button now", said: said("click the save button now", ago: .seconds(13))) == "click the save button now")
    }

    @Test @MainActor func conversationDropsEchoAndKeepsTheRest() async throws {
        let line = FakeLine(), stub = Stub()
        let (conv, task) = try await connected(line, stub)
        defer { conv.end() }
        line.push(.said("Click the save button now"))
        try await until { conv.said == "Click the save button now" }
        line.push(.heard("Click, the save button, now!"))
        try await Task.sleep(for: .milliseconds(40))
        #expect(conv.heard.isEmpty && conv.requestWords.isEmpty)
        #expect(stub.starts.isEmpty)
        line.push(.heard("Click the save button now, open the menu"))
        try await until { conv.heard == "open the menu" }
        #expect(conv.requestWords == "open the menu")
        // A clear stop word is always kept.
        line.push(.heard("Click the save button now stop"))
        try await until { conv.heard == "open the menuClick the save button now stop" }
        conv.end()
        await task.value
    }
}
