import Testing
@testable import VegaKit

private let notSavingQuestions = [
    "This throws away changes that are not saved.",
    "Close the window. This throws away changes that are not saved.",
]

@Suite("Spoken don't save")
struct SpokenDontSaveTests {
    @Test(arguments: [
        "yes, don't save it", "don't save it", "don't save", "no, don't save it", "no need to save",
        "without saving", "just close it, don't save", "dont save it", "do not save it", "no need to save it",
        "yes, without saving", "don't save it, close it", "yes, don't save",
        "ja, nicht speichern", "nicht speichern", "ohne zu speichern", "ohne speichern",
        "einfach schließen, nicht speichern", "nicht speichern und schließen", "nein, nicht speichern",
        "save mat karo", "haan, save mat karo", "save na karo", "save nahi karna", "bina save kiye band karo",
        "सेव मत करो", "हाँ, सेव मत करो", "हां, सेव मत करो", "सेव न करो", "बिना सेव किए बंद करो",
        "no guardar", "sí, no guardar", "cierra sin guardar", "sin guardar", "no lo guardes",
        "no guardes los cambios", "descartar los cambios",
        "ne pas enregistrer", "oui, ne pas enregistrer", "sans enregistrer", "ferme sans enregistrer",
        "ne l'enregistre pas", "sans sauvegarder",
        "não salvar", "sim, não salvar", "sem salvar", "fecha sem salvar", "não salve as alterações", "sem guardar",
        "non salvare", "sì, non salvare", "senza salvare", "chiudi senza salvare", "non salvare le modifiche",
        "scarta le modifiche",
    ])
    func namingTheActOfNotSavingIsAYes(heard: String) {
        for question in notSavingQuestions {
            #expect(SpokenAnswer.read(heard, asked: question, money: false) == .yes, "\"\(heard)\" asked \"\(question)\"")
        }
    }

    @Test(arguments: [
        "no", "no, save it", "wait", "stop", "don't close it", "don't", "don't do it", "yes, save it", "save it",
    ])
    func answersThatAreNotTheActAreNoYes(heard: String) {
        for question in notSavingQuestions {
            let answer = SpokenAnswer.read(heard, asked: question, money: false)
            #expect(answer != .yes, "\"\(heard)\" asked \"\(question)\" gave \(answer)")
        }
    }

    @Test(arguments: [
        "don't save it, wait", "wait, don't save it", "yes, don't save it, stop", "don't save it, cancel",
        "don't save it, no way", "haan, save mat karo, ruko", "ja, nicht speichern, warte", "no guardar, espera",
        "non salvare, aspetta",
    ])
    func aRefusalAnywhereWinsOverTheAct(heard: String) {
        for question in notSavingQuestions {
            #expect(SpokenAnswer.read(heard, asked: question, money: false) == .no, "\"\(heard)\" asked \"\(question)\"")
        }
    }

    @Test func dontSaveIsNeverAYesToAnotherQuestion() {
        let questions = [
            "Shall I delete the file poem.txt?",
            "Shall I send the message?",
            "Click Buy now. This can cost money.",
            "Should I pay ₹500?",
            "Shall I close the window?",
            "Do you want to save changes to Untitled?",
            "Discard draft?",
            "Should I overwrite report.pdf?",
        ]
        let answers = [
            "yes, don't save it", "don't save it", "don't save", "no, don't save it", "no need to save",
            "without saving", "just close it, don't save", "nicht speichern", "save mat karo",
            "no guardar", "ne pas enregistrer", "não salvar", "non salvare",
        ]
        for question in questions {
            for heard in answers {
                let answer = SpokenAnswer.read(heard, asked: question, money: false)
                #expect(answer != .yes, "\"\(heard)\" asked \"\(question)\" gave \(answer)")
            }
        }
    }

    @Test func exactTalkFromTheFaultIsAYes() {
        #expect(SpokenAnswer.read("Yes, don't save it.", asked: "Click \"Don't Save\". " + Guard.discardAsk, money: false) == .yes)
        #expect(SpokenAnswer.read("Yes, don't save it.", asked: "This throws away changes that are not saved.", money: false) == .yes)
        #expect(SpokenAnswer.read("Yes, don't save it.", asked: "Close the window. This throws away changes that are not saved.", money: false) == .yes)
        #expect(SpokenAnswer.read("don't save it, wait", asked: "Close the window. This throws away changes that are not saved.", money: false) == .no)
        #expect(SpokenAnswer.read("yes, save it", asked: "Close the window. This throws away changes that are not saved.", money: false) != .yes)
    }

    @Test func localNotSavingQuestionsAreRecognised() {
        for heard in ["ja, nicht speichern", "haan, save mat karo", "हाँ, सेव मत करो", "sí, no guardar", "oui, ne pas enregistrer", "sim, não salvar", "sì, non salvare"] {
            #expect(SpokenAnswer.read(heard, asked: "Close Notepad. " + Guard.discardAsk, money: false) == .yes, "\(heard)")
        }
    }

    /// A typed text, a title or typing into the window that asks about saving: "don't save it" is no yes to those.
    @Test func wordsInsideTheQuestionDoNotMakeItAboutNotSaving() {
        for asked in ["Type \"Don't save it\" and press Enter. This sends something in your name.",
                      "Type \"hello\" and press Enter. A question about unsaved changes is open, and typing would answer it.",
                      "Close \"This throws away changes that are not saved.\". This closes a window.",
                      "Delete \"unsaved changes.txt\". This can delete something."] {
            for heard in ["no, don't save it", "don't save it", "nahi, save mat karo"] {
                #expect(SpokenAnswer.read(heard, asked: asked, money: false) != .yes, "\(heard) to \(asked)")
            }
        }
    }
}
