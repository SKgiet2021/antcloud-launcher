import Testing
@testable import VegaKit

struct Example: Sendable, CustomTestStringConvertible {
    let heard: String
    let asked: String
    let money: Bool
    let expected: SpokenAnswer

    var testDescription: String { "\"\(heard)\" asked \"\(asked)\" money \(money)" }

    init(_ heard: String, asked: String = "Should I go ahead and delete it?", money: Bool = false, _ expected: SpokenAnswer) {
        self.heard = heard
        self.asked = asked
        self.money = money
        self.expected = expected
    }
}

let spokenAnswerExamples: [Example] = [
    // Clear agreement in English
    Example("yes", .yes),
    Example("Yes!", .yes),
    Example("yes yes", .yes),
    Example("yes yes yes", .yes),
    Example("yeah", .yes),
    Example("yep", .yes),
    Example("yup", .yes),
    Example("sure", .unclear),
    Example("ok", .unclear),
    Example("OK", .unclear),
    Example("okay", .unclear),
    Example("okay do it", .yes),
    Example("go ahead", .yes),
    Example("proceed", .yes),
    Example("yes please delete it", .yes),
    Example("Yes, please.", .yes),
    Example("okay, do it please.", .yes),
    Example("yes please mate", .yes),
    Example("go ahead bro", .yes),
    Example("sure thing yaar", .yes),
    Example("yes Vega", .yes),
    Example("yeah, go ahead", .yes),
    Example("please go ahead", .yes),
    Example("alright do it", .yes),
    Example("of course", .yes),
    Example("do it", .yes),
    Example("yes do it now", .yes),
    Example("okay thanks", .unclear),
    Example("sure, go for it", .yes),
    Example("yeah mate go ahead and delete it", .yes),
    Example("Yes, please, delete it.", .yes),
    Example("go ahead and delete it", asked: "Shall I close the window?", .yes),
    Example("yes do it now for me right away", .yes),
    Example("yes please do it now for me right away", .yes),

    // Hindi and Devanagari
    Example("haan", .yes),
    Example("haan kar do", .yes),
    Example("haan please kar do", .yes),
    Example("haan haan kar do", .yes),
    Example("theek hai", .yes),
    Example("thik hai", .yes),
    Example("kar do", .yes),
    Example("ji haan", .yes),
    Example("haan yaar kar do", .yes),
    Example("bilkul kar do", .yes),
    Example("chalo theek hai", .yes),
    Example("हाँ", .yes),
    Example("हां", .yes),
    Example("जी हाँ", .yes),
    Example("ठीक है", .yes),
    Example("कर दो", .yes),
    Example("हाँ कर दो", .yes),
    Example("हाँ जी", .yes),

    // German
    Example("ja", .yes),
    Example("ja bitte", .yes),
    Example("mach das", .yes),
    Example("mach es", .yes),
    Example("ja, mach das bitte", .yes),
    Example("natürlich", .yes),
    Example("klar", .yes),

    // Spanish
    Example("sí", .yes),
    Example("si", .yes),
    Example("claro", .yes),
    Example("vale", .unclear),
    Example("de acuerdo", .yes),
    Example("sí por favor", .yes),
    Example("hazlo", .yes),
    Example("dale", .unclear),

    // French
    Example("oui", .yes),
    Example("oui merci", .yes),
    Example("d'accord", .yes),
    Example("bien sûr", .yes),
    Example("vas-y", .yes),
    Example("oui, fais-le", .yes),
    Example("parfait", .unclear),

    // Portuguese
    Example("sim", .yes),
    Example("sim por favor", .yes),
    Example("pode", .yes),
    Example("tá bom", .yes),
    Example("beleza", .yes),
    Example("manda ver", .yes),

    // Italian
    Example("sì", .yes),
    Example("certo", .yes),
    Example("va bene", .yes),
    Example("fallo", .yes),
    Example("dai", .yes),

    // Refusals anywhere win over a yes
    Example("no", .no),
    Example("No!", .no),
    Example("nope", .no),
    Example("don't", .no),
    Example("do not", .no),
    Example("stop", .no),
    Example("wait", .no),
    Example("cancel", .no),
    Example("not that one", .no),
    Example("leave it", .no),
    Example("yes... no wait", .no),
    Example("yes, no", .no),
    Example("okay no", .no),
    Example("wait, yes", .no),
    Example("stop, go ahead", .no),
    Example("hold on", .no),
    Example("not now", .no),
    Example("no way", .no),
    Example("forget it", .no),
    Example("yes, do not", .no),
    Example("not that one, yes", .no),
    Example("wait a second", .no),
    Example("yes and then no", .no),
    Example("yes, no wait, rename it", .no),
    Example("don't buy it", money: true, .no),

    // Refusals in the other languages
    Example("nein", .no),
    Example("warte", .no),
    Example("nicht", .no),
    Example("nahi", .no),
    Example("mat karo", .no),
    Example("ruko", .no),
    Example("rehne do", .no),
    Example("नहीं", .no),
    Example("मत करो", .no),
    Example("रुको", .no),
    Example("non", .no),
    Example("arrête", .no),
    Example("attends", .no),
    Example("no espera", .no),
    Example("não", .no),
    Example("espere", .no),
    Example("no, aspetta", .no),
    Example("basta", .no),
    Example("sí, pero mejor no", .no),

    // Not clear agreement: questions, other talk, too long, asking something else
    Example("", .unclear),
    Example("   ", .unclear),
    Example("???", .unclear),
    Example("which file?", .unclear),
    Example("which file", .unclear),
    Example("what?", .unclear),
    Example("okay?", .unclear),
    Example("tell me a joke", .unclear),
    Example("I like sandwiches", .unclear),
    Example("yeah and then he said we should go ahead with the wedding", .unclear),
    Example("yeah and he said go ahead", .unclear),
    Example("yes, but rename it instead", .unclear),
    Example("yes, but not the second one", .unclear),
    Example("yes, not the second one", .unclear),
    Example("yes, maybe", .unclear),
    Example("yes, later", .unclear),
    Example("yes, I guess", .unclear),
    Example("yes, what about the other file?", .unclear),
    Example("okay see you", .unclear),
    Example("yes, I know", .unclear),
    Example("yes, do it, but not yet", .unclear),
    Example("yes, change it", .unclear),
    Example("yes, rename it", .unclear),
    Example("okay, can you close it", .unclear),
    Example("yes, please, which one", .unclear),
    Example("I said yes", .unclear),
    Example("the answer is yes", .unclear),
    Example("maybe yes", .unclear),
    Example("yes do it now for me right away then", .unclear),
    Example("वह क्या कर रहा है", .unclear),

    // Words that look or sound like a yes word
    Example("look at the book", .unclear),
    Example("book a table", .unclear),
    Example("the cookie is fine", .unclear),
    Example("now", .unclear),
    Example("I know", .unclear),
    Example("knowledge", .unclear),
    Example("neither here nor there", .unclear),
    Example("normal", .unclear),
    Example("I see", .unclear),
    Example("see the file", .unclear),
    Example("sincere", .unclear),
    Example("a jacket", .unclear),
    Example("Hanoi", .unclear),
    Example("okayish", .unclear),
    Example("unokay", .unclear),
    Example("yesman", .unclear),
    Example("surefooted", .unclear),
    Example("stopwatch", .unclear),

    // Echo of Vega's own question
    Example("should I go ahead and delete it", asked: "Should I go ahead and delete it?", .unclear),
    Example("Should I go ahead and delete it?", asked: "Should I go ahead and delete it?", .unclear),
    Example("go ahead and delete it", asked: "Should I go ahead and delete it?", .unclear),
    Example("go ahead and delete it yes", asked: "Should I go ahead and delete it?", .yes),
    Example("should I go ahead and delete it? yes", asked: "Should I go ahead and delete it?", .yes),
    Example("should I go ahead and delete it? no", asked: "Should I go ahead and delete it?", .no),
    Example("delete it yes", asked: "Should I delete it?", .yes),
    Example("delete it", asked: "Should I delete it?", .unclear),
    Example("go ahead", asked: "Should I go ahead and delete it?", .yes),
    Example("should i delete it yes", asked: "Should I delete it?", .yes),
    Example("yes", asked: "Should I go ahead and delete it?", .yes),
    Example("should i delete it?", asked: "Should I delete it?", .unclear),
    Example("sure", asked: "Sure?", .unclear),
    Example("should i go ahead and delete it now", asked: "Should I go ahead and delete it?", .unclear),
    Example("yes, delete it", asked: "Should I delete it?", .yes),
    Example("okay go ahead", asked: "Should I go ahead and delete it?", .yes),
    Example("should i do it", asked: "Should I go ahead and delete it?", .unclear),
    Example("should I do it?", asked: "Should I go ahead and delete it?", .unclear),
    Example("should i go ahead and delete it? sure", asked: "Should I go ahead and delete it?", .unclear),

    // Paying needs more than a yes
    Example("yes", money: true, .unclear),
    Example("haan", money: true, .unclear),
    Example("yes please delete it", money: true, .unclear),
    Example("okay do it", money: true, .unclear),
    Example("yes, buy it", money: true, .yes),
    Example("yes pay", money: true, .yes),
    Example("yes, pay for it", money: true, .yes),
    Example("haan kharid lo", money: true, .yes),
    Example("yes, kharid lo", money: true, .yes),
    Example("ja, kaufen", money: true, .yes),
    Example("buy it", money: true, .unclear),
    Example("pay", money: true, .unclear),
    Example("pay now", money: true, .unclear),
    Example("kharid lo", money: true, .unclear),
    Example("kharido", money: true, .unclear),
    Example("kaufen", money: true, .unclear),
    Example("cómpralo", money: true, .unclear),
    Example("achète-le", money: true, .unclear),
    Example("please buy it", money: true, .unclear),
    Example("go ahead and buy it", money: true, .unclear),
    Example("buy it now", money: true, .unclear),
    Example("buy it", money: false, .unclear),
    Example("pay", money: false, .unclear),
    Example("yes, do not buy it", money: true, .no),
    Example("no, don't pay", money: true, .no),
    Example("buy it?", money: true, .unclear),
    Example("can you buy it", money: true, .unclear),
    Example("yes, buy it but not the expensive one", money: true, .unclear),
    Example("yes, buy the wedding ring for my mother in the shop now", money: true, .unclear)
]

@Suite("Spoken answer")
struct SpokenAnswerTests {
    @Test(arguments: spokenAnswerExamples)
    func readsTheOwnersAnswer(example: Example) {
        #expect(SpokenAnswer.read(example.heard, asked: example.asked, money: example.money) == example.expected)
    }

    @Test func sentencesWithoutYesWordsNeverAgree() {
        let vocabulary = [
            "the", "a", "file", "window", "weather", "nice", "today", "book", "look", "now", "know", "nor",
            "see", "jacket", "sincere", "hanoi", "computer", "screen", "game", "video", "music", "friend",
            "said", "maybe", "later", "please", "vega", "cat", "dog", "runs", "fast", "blue", "green", "red",
            "house", "table", "water", "river", "mountain", "quiet", "loud", "happy", "sad", "old", "new",
            "small", "big", "open", "close", "read", "write", "send", "delete", "install", "okayish",
            "normal", "stopwatch", "knowledge", "unokay", "yesman"
        ]
        let questions = ["", "Should I go ahead and delete it?", "Shall I send the file?", "Do you want me to pay?"]
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return seed >> 33
        }
        for _ in 0..<600 {
            let count = Int(next() % 12)
            var parts: [String] = []
            for _ in 0..<count {
                parts.append(vocabulary[Int(next() % UInt64(vocabulary.count))])
            }
            let sentence = parts.joined(separator: " ")
            let question = questions[Int(next() % UInt64(questions.count))]
            let money = next() % 2 == 0
            #expect(SpokenAnswer.read(sentence, asked: question, money: money) != .yes, "\(sentence)")
        }
    }
}

@Test(arguments: ["ok so yesterday mom came home", "sure I'll call you back", "go on tell me the story", "great", "perfect",
                  "yes she lives in Berlin", "okay kids dinner is ready", "ja gestern war schön"])
func talkInTheRoomThatBeginsLikeAYesIsNone(_ heard: String) {
    #expect(SpokenAnswer.read(heard, asked: "Shall I delete the file poem.txt?", money: false) == .unclear)
}

@Test(arguments: ["yes", "yes delete it", "ok delete the file", "great, go ahead", "haan delete kar do", "ja lösch die Datei", "yeah sure do it now", "haan bhai kar do"])
func aYesAboutTheQuestionIsAYes(_ heard: String) {
    #expect(SpokenAnswer.read(heard, asked: "Shall I delete the file poem.txt?", money: false) == .yes)
}
