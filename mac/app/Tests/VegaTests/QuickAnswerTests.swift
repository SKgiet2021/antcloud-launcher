import Foundation
import Testing
import VegaKit
@testable import Vega

@Test func aQuickAnswerComesFromThePagesWords() throws {
    let page = Data(#"{"title":"You have 3 h left","text":"Until 30 Dec.","buttons":["Start PC"]}"#.utf8)
    let answer = try JSONDecoder().decode(QuickAnswer.self, from: page)
    #expect(answer == QuickAnswer(title: "You have 3 h left", text: "Until 30 Dec.", buttons: ["Start PC"]))
}
