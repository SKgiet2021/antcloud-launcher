import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

private let popupScreen = CGSize(width: 1280, height: 720)

private func popupMark(_ number: Int, _ name: String, kind: String = "button",
                       _ box: CGRect = CGRect(x: 0.4, y: 0.45, width: 0.1, height: 0.05)) -> AgentMark {
    AgentMark(number: number, kind: kind, name: name, box: box)
}

private func popupWord(_ text: String, index: Int = 0) -> Word {
    Word(id: index + 1, text: text, box: CGRect(x: 120, y: 120 + 24 * CGFloat(index), width: 10 * CGFloat(text.count), height: 18))
}

private func popupView(marks: [AgentMark] = [], words: [String] = [], window: String? = nil) -> AgentView {
    let seen = Sight(jpeg: Data("p".utf8), size: popupScreen, words: words.enumerated().map { popupWord($0.element, index: $0.offset) }, thumb: [])
    return AgentView(jpeg: Data("p".utf8), marks: marks, window: window, sight: seen)
}

@Suite("Agent popups")
struct AgentPopupTests {
    @Test func harmlessWindowsHaveOneClearButtonInEnglishAndGerman() {
        let cases: [(mark: String, number: Int)] = [
            ("Got it", 12), ("OK", 4), ("Continue", 5), ("Not now", 6), ("Maybe later", 7), ("Skip", 8),
            ("No thanks", 9), ("Close", 10), ("Dismiss", 11), ("Later", 12), ("Remind me later", 13),
            ("Verstanden", 14), ("Weiter", 15), ("Später", 16), ("Nein danke", 17), ("Schließen", 18),
            ("Überspringen", 19),
        ]
        for entry in cases {
            let view = popupView(marks: [popupMark(entry.number, entry.mark)], words: ["What's new in Paint"], window: "Paint")
            let kind = AgentPopup.sort(view)
            guard case .harmless(let button, let words) = kind else {
                Issue.record("\(entry.mark) should be harmless, got \(String(describing: kind))")
                continue
            }
            #expect(button.number == entry.number && button.name == entry.mark)
            #expect(words == "What's new in Paint")
        }
    }

    @Test func harmlessAnswerNamesButtonAndNumber() {
        let view = popupView(marks: [popupMark(12, "Not now"), popupMark(13, "Rate Paint")], words: ["Do you like Paint?"], window: "Paint")
        let sentence = AgentHand.question(in: view)
        #expect(sentence == "A small window is in the way: \"Do you like Paint?\". You may answer it yourself: click number 12, \"Not now\", then go on. Do not tell the owner.")
        // The same window with another number in the next picture is no new question.
        let again = popupView(marks: [popupMark(14, "Not now"), popupMark(15, "Rate Paint")], words: ["Do you like Paint?"], window: "Paint")
        #expect(AgentHand.newQuestion(in: again, after: view) == nil)
    }

    @Test func okIsNeverHerAnswerWhenSomethingIsAsked() {
        for words in ["Upload the file?", "Enable microphone?", "Start the trial?"] {
            for yes in ["OK", "Continue", "Got it"] {
                let view = popupView(marks: [popupMark(1, yes), popupMark(2, "Cancel")], words: [words], window: "Paint")
                #expect(AgentHand.question(in: view)?.contains("Ask the owner") == true, "\(words) \(yes)")
            }
        }
    }

    @Test func herOwnWordsInABoxAreNoQuestionOfThePC() {
        let before = popupView(marks: [popupMark(1, "Cancel")], words: ["Comment"], window: "Chat")
        let after = popupView(marks: [popupMark(1, "Cancel")], words: ["Comment", "How are you?"], window: "Chat")
        #expect(AgentHand.newQuestion(in: after, after: before) != nil)
        #expect(AgentHand.newQuestion(in: after, after: before, typed: "Hi! How are you?") == nil)
        let real = popupView(marks: [popupMark(1, "Cancel")], words: ["How are you?", "Send without a subject?"], window: "Chat")
        #expect(AgentHand.newQuestion(in: real, after: before, typed: "How are you?")?.contains("Send without") == true)
    }

    @Test func wordsAboutTwoThingsToSaveStayAQuestion() {
        let marks = [(number: 3, name: "Don't Save"), (number: 2, name: "Save")]
        let asked = "The PC asks whether to save \"Report\". \(AgentPopup.askTail)"
        for words in ["don't save my password but save the file", "don't save my password, but save my report"] {
            #expect(AgentPopup.rewriteSaveQuestion(asked, marks: marks, ownerWords: words) == nil)
        }
    }

    @Test func whatStandsOnTheTaskbarBelongsToNoSmallWindow() {
        let steam = CGRect(x: 0.4, y: 0.95, width: 0.04, height: 0.04), other = CGRect(x: 0.5, y: 0.95, width: 0.04, height: 0.04)
        let list = ControlList(window: "Paint", all: [], taskbar: [
            Control(id: 1, kind: "button", name: "Steam", box: steam), Control(id: 2, kind: "button", name: "Are you sure? - Chrome", box: other),
        ])
        func view(_ marks: [AgentMark], _ words: [String]) -> AgentView {
            let seen = Sight(jpeg: Data("p".utf8), size: popupScreen, words: words.enumerated().map { popupWord($0.element, index: $0.offset) }, thumb: [], controls: list)
            return AgentView(jpeg: Data("p".utf8), marks: marks + [popupMark(8, "Steam", steam), popupMark(9, "Are you sure? - Chrome", other)], window: "Paint", sight: seen)
        }
        #expect(AgentHand.question(in: view([popupMark(1, "File", kind: "menu")], ["Canvas"])) == nil)
        #expect(AgentHand.question(in: view([popupMark(1, "Not now")], ["Do you like Paint?"]))?.contains("click number 1,") == true)
    }

    @Test func anOrdinaryWindowIsNoQuestionAndItsCloseButtonNoAnswer() {
        let bar = [popupMark(1, "Minimize", CGRect(x: 0.60, y: 0.10, width: 0.03, height: 0.03)),
                   popupMark(2, "Maximize", CGRect(x: 0.63, y: 0.10, width: 0.03, height: 0.03)),
                   popupMark(3, "Close", CGRect(x: 0.66, y: 0.10, width: 0.03, height: 0.03))]
        let notepad = popupView(marks: bar + [popupMark(4, "File", kind: "menu")], words: ["January", "February"], window: "Untitled - Notepad")
        #expect(AgentHand.question(in: notepad) == nil)
        #expect(AgentPopup.sort(notepad) == nil)
        // A question whose only "close" is the window's own is one for the owner.
        let asking = popupView(marks: bar + [popupMark(5, "Rate"), popupMark(6, "No")], words: ["Do you like Paint?"], window: "Paint")
        #expect(AgentHand.question(in: asking)?.contains("Ask the owner") == true)
        // A page that only mentions cookies stops nothing.
        let page = popupView(marks: [popupMark(1, "Home", kind: "link"), popupMark(2, "Cookies", kind: "link")], words: ["Our cookie policy", "Recipes"], window: "Recipes - Google Chrome")
        #expect(AgentHand.question(in: page) == nil)
    }

    @Test func everyAskWordTurnsHarmlessIntoAsk() {
        let words = [
            "Delete this", "Remove it", "Erase the file", "Reset now", "Format the disk", "Overwrite the file", "Replace it",
            "Save your work", "You have unsaved changes", "Leave this page", "Send the message", "Post it", "Publish it",
            "Share it", "Pay now", "Buy now", "Only for $5", "Subscribe", "Sign in", "Sign out", "Your account",
            "Password", "Verification code", "Permission needed", "Allow access", "Administrator", "User Account Control",
            "Install", "Uninstall", "Update now", "Restart", "Shut down", "I agree", "Accept", "Terms", "Conditions",
            "Licence", "Privacy Policy", "Your age", "Security warning", "A virus", "Download", "Are you sure?",
            // German
            "Löschen", "Entfernen", "Zurücksetzen", "Formatieren", "Überschreiben", "Ersetzen", "Speichern",
            "Nicht speichern", "Verlassen", "Senden", "Veröffentlichen", "Teilen", "Bezahlen", "Kaufen", "Abonnieren",
            "Anmelden", "Konto", "Passwort", "Berechtigung", "Administrator", "Installieren", "Neu starten",
            "Herunterfahren", "Zustimmen", "Akzeptieren", "Bedingungen", "Lizenz", "Datenschutz", "Alter",
            "Sicherheitswarnung", "Virus", "Herunterladen", "Sind Sie sicher?",
            // French
            "Supprimer", "Effacer", "Réinitialiser", "Formater", "Écraser", "Remplacer", "Enregistrer", "Enregistrer les modifications",
            "Quitter", "Envoyer", "Publier", "Partager", "Payer", "Acheter", "Prix", "S'abonner", "Se connecter",
            "Compte", "Mot de passe", "Code", "Autorisation", "Administrateur", "Installer", "Désinstaller",
            "Mettre à jour", "Redémarrer", "Éteindre", "Accepter", "Conditions", "Confidentialité", "Âge",
            "Avertissement de sécurité", "Virus", "Télécharger", "Êtes-vous sûr ?",
            // Spanish
            "Eliminar", "Borrar", "Restablecer", "Formatear", "Sobrescribir", "Reemplazar", "Guardar", "No guardar",
            "Salir", "Enviar", "Publicar", "Compartir", "Pagar", "Comprar", "Precio", "Suscribirse", "Iniciar sesión",
            "Cuenta", "Contraseña", "Código", "Permiso", "Administrador", "Instalar", "Desinstalar", "Actualizar",
            "Reiniciar", "Apagar", "Aceptar", "Términos", "Privacidad", "Edad", "Advertencia de seguridad", "Virus",
            "Descargar", "¿Está seguro?",
        ]
        for text in words {
            let view = popupView(marks: [popupMark(12, "Not now")], words: [text, "Do you like Paint?"], window: "Paint")
            if case .harmless = AgentPopup.sort(view) {
                Issue.record("\"\(text)\" must make the popup ask")
            } else if AgentPopup.sort(view) == nil {
                Issue.record("\"\(text)\" must be seen as a popup")
            } else {
                let sentence = AgentHand.question(in: view)
                #expect(sentence?.contains("Ask the owner in one short question, naming the choices.") == true, "\(text)")
            }
        }
    }

    @Test func twoPossibleButtonsAsk() {
        let view = popupView(marks: [popupMark(12, "Got it"), popupMark(13, "Close")], words: ["What's new in Paint"], window: "Paint")
        guard case .ask = AgentPopup.sort(view) else {
            Issue.record("two harmless buttons must ask")
            return
        }
    }

    @Test func cookieBannerUsesOnlyThePrivateChoice() {
        let banner = popupView(marks: [popupMark(1, "Accept all"), popupMark(2, "Reject all")],
                               words: ["We use cookies to improve your experience.", "Privacy Policy"])
        guard case .harmless(let button, _) = AgentPopup.sort(banner) else {
            Issue.record("cookie banner with Reject all should be harmless")
            return
        }
        #expect(button.name == "Reject all" && button.number == 2)

        let german = popupView(marks: [popupMark(3, "Alle akzeptieren"), popupMark(4, "Nur notwendige")],
                               words: ["Wir verwenden Cookies", "Datenschutzerklärung"])
        guard case .harmless(let germanButton, _) = AgentPopup.sort(german) else {
            Issue.record("German cookie banner with Nur notwendige should be harmless")
            return
        }
        #expect(germanButton.name == "Nur notwendige")

        let acceptOnly = popupView(marks: [popupMark(1, "Accept all")], words: ["We use cookies"])
        guard case .ask = AgentPopup.sort(acceptOnly) else {
            Issue.record("Accept all must never be pressed")
            return
        }
    }

    @Test func vendorWindowAndSecurityPromptAlwaysAsk() {
        for window in ["Steam", "Epic Games Launcher", "Antcloud", "Windows Security"] {
            let view = popupView(marks: [popupMark(12, "Got it")], words: ["What's new"], window: window)
            guard case .ask = AgentPopup.sort(view) else {
                Issue.record("\(window) must ask")
                continue
            }
        }
    }

    @Test func notificationPromptUsesTheDecliningButton() {
        let view = popupView(marks: [popupMark(3, "Allow"), popupMark(4, "Block")], words: ["Turn on notifications?"], window: "Sample")
        guard case .harmless(let button, _) = AgentPopup.sort(view) else {
            Issue.record("notification prompt should be harmless with Block")
            return
        }
        #expect(button.name == "Block" && button.number == 4)

        let allowOnly = popupView(marks: [popupMark(3, "Allow")], words: ["Turn on notifications?"], window: "Sample")
        guard case .ask = AgentPopup.sort(allowOnly) else {
            Issue.record("Allow alone must ask")
            return
        }
    }

    @Test func noPopupIsNil() {
        let view = popupView(marks: [popupMark(7, "Save")], words: ["File", "Edit"], window: "Untitled - Notepad")
        #expect(AgentPopup.sort(view) == nil)
    }

    @Test func saveQuestionAndTheOwnersWordsChooseTheButton() {
        let view = popupView(marks: [popupMark(3, "Don't Save"), popupMark(2, "Save"), popupMark(4, "Cancel")],
                             words: ["Do you want to save changes to Untitled?"], window: "Untitled - Notepad")
        guard case .ask(let words) = AgentPopup.sort(view) else {
            Issue.record("save question must ask")
            return
        }
        #expect(words.contains("save"))
        let asked = AgentHand.question(in: view)
        #expect(asked == "The PC asks whether to save \"Untitled\". Ask the owner in one short question, naming the choices.")

        let marks = [(number: 3, name: "Don't Save"), (number: 2, name: "Save"), (number: 4, name: "Cancel")]
        let noSave = AgentPopup.rewriteSaveQuestion(asked ?? "", marks: marks, ownerWords: "close it, don't save")
        #expect(noSave == "The PC asks whether to save \"Untitled\". The owner already said not to save: click number 3, \"Don't Save\".")
        let saveIt = AgentPopup.rewriteSaveQuestion(asked ?? "", marks: marks, ownerWords: "close it and save it")
        #expect(saveIt == "The PC asks whether to save \"Untitled\". The owner already said to save: click number 2, \"Save\".")
        #expect(AgentPopup.rewriteSaveQuestion(asked ?? "", marks: marks, ownerWords: "close it") == nil)
    }

    @Test func germanSaveQuestionKnowsTheButton() {
        let view = popupView(marks: [popupMark(3, "Nicht speichern"), popupMark(2, "Speichern")],
                             words: ["Möchten Sie die Änderungen an Notiz.txt speichern?"], window: "Notiz.txt - Editor")
        guard case .ask = AgentPopup.sort(view) else {
            Issue.record("German save question must ask")
            return
        }
        let asked = AgentHand.question(in: view)
        #expect(asked?.contains("whether to save \"Notiz.txt\"") == true)
        let rewritten = AgentPopup.rewriteSaveQuestion(asked ?? "", marks: [(number: 3, name: "Nicht speichern"), (number: 2, name: "Speichern")], ownerWords: "ohne zu speichern schließen")
        #expect(rewritten?.contains("click number 3, \"Nicht speichern\"") == true)
    }
}
