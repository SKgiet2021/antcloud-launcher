import Foundation
import Testing
@testable import AntcloudKit

struct BarAnswerTests {
    private func long(_ count: Int) -> String {
        String(repeating: "a", count: count)
    }

    @Test func aFittingAnswerIsTaken() {
        let read = BarAnswer.read([
            "title": "You have 3 h left",
            "text": "Until 30 Dec.",
            "buttons": ["Start PC"],
        ])
        #expect(read == BarAnswer(title: "You have 3 h left", text: "Until 30 Dec.", buttons: ["Start PC"]))
    }

    @Test func textAndButtonsMayBeShort() {
        #expect(BarAnswer.read(["title": "Done", "buttons": []]) == BarAnswer(title: "Done"))
        #expect(BarAnswer.read(["title": "Done", "text": NSNull(), "buttons": []]) == BarAnswer(title: "Done"))
        #expect(BarAnswer.read(["title": "Done", "text": "", "buttons": ["OK", "Stop"]])
            == BarAnswer(title: "Done", text: "", buttons: ["OK", "Stop"]))
    }

    @Test func theTitleMustBeOneToTwoHundredCharacters() {
        #expect(BarAnswer.read(["title": "", "buttons": []]) == nil)
        #expect(BarAnswer.read(["title": long(200), "buttons": []])?.title.count == 200)
        #expect(BarAnswer.read(["title": long(201), "buttons": []]) == nil)
        #expect(BarAnswer.read(["title": 3, "buttons": []]) == nil)
    }

    @Test func theTextMayHaveAtMostSixHundredCharacters() {
        #expect(BarAnswer.read(["title": "T", "text": long(600), "buttons": []])?.text?.count == 600)
        #expect(BarAnswer.read(["title": "T", "text": long(601), "buttons": []]) == nil)
        #expect(BarAnswer.read(["title": "T", "text": 12, "buttons": []]) == nil)
    }

    @Test func thereAreAtMostTwoButtonsOfOneToFortyCharacters() {
        #expect(BarAnswer.read(["title": "T", "buttons": ["One", "Two"]])?.buttons == ["One", "Two"])
        #expect(BarAnswer.read(["title": "T", "buttons": ["One", "Two", "Three"]]) == nil)
        #expect(BarAnswer.read(["title": "T", "buttons": [long(40)]])?.buttons == [long(40)])
        #expect(BarAnswer.read(["title": "T", "buttons": [long(41)]]) == nil)
        #expect(BarAnswer.read(["title": "T", "buttons": [""]]) == nil)
        #expect(BarAnswer.read(["title": "T", "buttons": ["OK", 2]]) == nil)
        #expect(BarAnswer.read(["title": "T", "buttons": "OK"]) == nil)
        #expect(BarAnswer.read(["title": "T"]) == nil)
    }

    @Test func anythingElseIsNoAnswer() {
        #expect(BarAnswer.read(NSNull()) == nil)
        #expect(BarAnswer.read("You have 3 h left") == nil)
        #expect(BarAnswer.read(["You have 3 h left"]) == nil)
        #expect(BarAnswer.read(12) == nil)
        #expect(BarAnswer.read([:] as [String: Any]) == nil)
    }
}
