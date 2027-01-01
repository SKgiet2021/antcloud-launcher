import Foundation

/// What the owner answered aloud to "shall I go ahead?". Read by the app from their own words, never by the voice.
public enum SpokenAnswer: Sendable, Equatable {
    case yes, no
    /// Neither: ask again.
    case unclear
    /// Refuses the way, and asks for the same action another way. Never a yes.
    case otherWay

    /// `heard`: the owner's words since the question. `asked`: the question, to know an echo of it. `money`: paying needs more than a bare yes.
    /// `names`: file and folder names in the question, which are no action words.
    public static func read(_ heard: String, asked: String, money: Bool, names: [String] = []) -> SpokenAnswer {
        let spoken = squash(split(heard))
        guard !spoken.isEmpty else { return .unclear }
        let answer = withoutEcho(spoken, asked: squash(split(asked)))
        guard !answer.isEmpty else { return .unclear }

        let question = squash(split(asked))
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let asksQuestion = trimmed.hasSuffix("?") || trimmed.hasSuffix("？")
        // On a question about not saving, words that name exactly that act are a yes,
        // even when they contain a refusal word ("don't save it", "save mat karo").
        if !money, !asksQuestion, throwsAway(asked),
           let chosen = notSavingAnswer(answer, asked: question) {
            return chosen
        }

        // "Don't close it with Alt+F4, close it with the mouse": not a yes, and not the end of the wish.
        if !asksQuestion, isOtherWay(heard, asked: asked, names: names, money: money) { return .otherWay }
        // A refusal anywhere wins over a yes.
        if hasPhrase(refusals, in: answer) { return .no }
        if asksQuestion { return .unclear }
        if hasPhrase(questions, in: answer) || hasPhrase(doubts, in: answer) { return .unclear }

        let core = dropLeadingSoft(answer)
        guard !core.isEmpty else { return .unclear }
        // A yes is a short answer, at most about 8 meaningful words.
        guard answer.filter({ !soft.contains($0) }).count <= 8 else { return .unclear }

        // Other people in the room also begin with "ok" or "sure": every further word must belong to the answer.
        guard fits(core, asked: Set(squash(split(asked)))) else { return .unclear }

        let agrees = hasPrefix(agreements, in: core)
        // Words for an action count only if the question is about that same action, in any language.
        // A question that names no known action is answered as it always was.
        // A file called rename.txt, or a file or folder named in the question, does not make it a question about that action.
        let stripped = withoutNames(names, in: asked)
        let unnamed = stripped.replacingOccurrences(of: #"[^\s"“”]+\.[A-Za-z0-9]{1,5}\b"#, with: " ", options: .regularExpression)
        var wanted = actionGroups(in: squash(split(unnamed)))
        // "Don't Save" throws the changes away: "yes, save it" is no yes to that.
        if aboutNotSaving(question) { wanted.remove("save"); wanted.insert("delete") }
        // "Yes, save and close it": closing asks about saving by itself.
        else if wanted.contains("close"), !wanted.contains("delete") { wanted.insert("save") }
        if money { wanted.insert("buy") }
        guard wanted.isEmpty || actionGroups(in: answer).isSubset(of: wanted) else { return .unclear }
        if money {
            // Paying takes a yes together with a word for paying. "Buy it" alone may be the voice's own question in the microphone.
            // "Send it" pays only where the question itself says "Send money".
            let said = squash(split(unnamed))
            let repeats = payingVerbs.contains { answer.contains($0) && said.contains($0) }
            return agrees && (hasPhrase(payments, in: answer) || repeats) ? .yes : .unclear
        }
        // Said in every room and every film: too little for a yes. The owner is asked once more.
        if core.allSatisfy({ weak.contains($0) || soft.contains($0) }) { return .unclear }
        return agrees ? .yes : .unclear
    }

    // MARK: Refusing the way, asking for the action another way

    /// Splits the owner's words at punctuation and at joining words such as "but" and "instead".
    private static func clauses(of text: String) -> [[String]] {
        let joiners: Set<String> = ["but", "aber", "sondern", "instead", "rather", "lekin", "magar", "par", "balki", "पर", "लेकिन", "बल्कि"]
        var out: [[String]] = []
        var current: [String] = []
        for token in AgentOwnWish.words(in: text) {
            if token == "|" || joiners.contains(token) {
                if !current.isEmpty { out.append(current); current = [] }
            } else if !token.isEmpty {
                current.append(token)
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static let negativeWords: Set<String> = Set(phrases("""
    not, no, never, without, dont, do not, doesnt, didnt, isnt, arent, wont, cant, cannot, couldnt, wouldnt, shouldnt, stop, wait, cancel,
    nicht, nie, ohne, kein, keine, keinen, keiner, keines, keinem, stopp, warte,
    mat, na, nahi, nahin, nahee, bina, ruko, ruk, chhodo, chodo,
    मत, नहीं, नहि, ना, बिना, रुको, रुक, छोड़ो, छोड़
    """).flatMap { $0 })

    private static let wayWords: Set<String> = Set(phrases("""
    with, using, use, used, by, via, through, method, way, shortcut, hotkey, key, keys, keyboard, mouse, click, clicking, button, press, pressing, keypress, alt, f4, ctrl, shift, win, enter, space,
    mit, durch, per, uber, mittels, taste, tasten, tastatur, maus, klick, klicken, knopf, weg, methode, benutze, benutzen,
    se, ke, dwara, zariye, tarika, tarike, mouse, maus, keyboard, kiiboard, key, button, batn, click, klik, kunjee, kunci,
    से, के, द्वारा, ज़रिए, जरिए, तरीका, तरीके, माउस, कीबोर्ड, बटन, क्लिक, कुंजी, चाबी
    """).flatMap { $0 })

    private static func isNegative(_ clause: [String]) -> Bool {
        if clause.contains(where: { negativeWords.contains($0) }) { return true }
        guard hasPhrase(refusals, in: clause) else { return false }
        // "band karo" asks to close when it names a way, it does not refuse.
        if way(clause), !actionGroups(in: clause).isEmpty { return false }
        return true
    }

    private static func way(_ clause: [String]) -> Bool {
        clause.contains { wayWords.contains($0) }
    }

    /// Whether the words refuse only the way to do something, such as "Don't close it with Alt+F4".
    static func refusesTheWay(_ heard: String) -> Bool {
        clauses(of: heard).contains { isNegative($0) && way($0) }
    }

    /// Whether more words may still turn this into a refusal of the way and a request for another way.
    static func mayStillBeOtherWay(_ heard: String) -> Bool {
        if refusesTheWay(heard) { return true }
        guard let first = clauses(of: heard).first?.first else { return false }
        if ["dont", "nicht", "never", "मत", "नहीं"].contains(first) { return true }
        let parts = clauses(of: heard).first ?? []
        return first == "do" && parts.dropFirst().first == "not"
    }

    /// Whether one part refuses the way, and another part asks for the same action the question asks about.
    static func isOtherWay(_ heard: String, asked: String, names: [String] = [], money: Bool = false) -> Bool {
        let stripped = withoutNames(names, in: asked)
        let unnamed = stripped.replacingOccurrences(of: #"[^\s"“”]+\.[A-Za-z0-9]{1,5}\b"#, with: " ", options: .regularExpression)
        var wanted = actionGroups(in: squash(split(unnamed)))
        if aboutNotSaving(squash(split(asked))) { wanted.remove("save"); wanted.insert("delete") }
        else if wanted.contains("close"), !wanted.contains("delete") { wanted.insert("save") }
        if money { wanted.insert("buy") }
        guard !wanted.isEmpty else { return false }
        let parts = clauses(of: heard)
        let refusesWay = parts.contains { isNegative($0) && way($0) }
        guard refusesWay else { return false }
        return parts.contains { part in
            guard !isNegative(part), !hasPhrase(questions, in: part), !hasPhrase(doubts, in: part) else { return false }
            return !actionGroups(in: part).isDisjoint(with: wanted)
        }
    }

    private static let weak: Set<String> = ["ok", "okay", "okey", "sure", "fine", "alright", "all", "right", "go", "on", "continue", "carry", "deal", "agreed", "chalo", "vale", "dale"]

    // MARK: Tables of words

    private static let agreements = phrases("""
    yes, yeah, yep, yup, yea, yah, aye, sure, sure thing, ok, okay, okey, alright, all right,
    absolutely, definitely, certainly, of course, go ahead, go for it, go on, do it, do that, go do it,
    proceed, continue, carry on, fine, agreed, deal, sounds good,
    haan, han, haanji, hanji, haa, ji haan, theek hai, thik hai, theek, thik, kar do, kardo, kar dijiye, kijiye, karo, bilkul, chalega, chalo, sahi hai,
    हाँ, हां, जी हाँ, जी हां, ठीक है, ठीक, कर दो, करो, कर दीजिए, कीजिए, बिल्कुल, चलो, चलेगा, सही है,
    ja, jawohl, klar, natürlich, genau, mach das, mach es, mach weiter, machen, los, in ordnung, ordnung, einverstanden, auf jeden fall,
    sí, si, claro, vale, de acuerdo, hazlo, haz lo, hazla, haz la, adelante, dale, por supuesto,
    oui, ouais, d'accord, bien sûr, bien sur, allez-y, vas-y, fais-le, fais la, faites-le, carrément, entendu, ça marche, ca marche, avec plaisir,
    sim, pode, pode fazer, pode ser, faça, faz, tá bom, ta bom, está bom, esta bom, beleza, vamos, manda ver, combinado, certeza,
    sì, certo, va bene, dai, fallo, falla, fai pure, procedi, avanti
    """)

    private static let refusals = phrases("""
    no, nope, nah, nay, never, stop, wait, cancel, abort, dont, do not, cant, cannot, wont,
    isnt, arent, wasnt, werent, didnt, doesnt, wouldnt, couldnt, shouldnt, havent, hasnt, hadnt, mustnt, neednt, aint,
    leave it, leave that, forget it, skip it, not now, not that one, not this one, not that, hold on, hold up, hang on,
    never mind, nevermind, cut it out, not interested, no way, no thanks,
    nein, nicht, warte, warten, stopp, abbrechen, lass das, lass es, lass, aufhören, hör auf, stornieren,
    espera, espérate, esperate, detente, cancela, cancelar, déjalo, dejalo, no lo hagas, mejor no, todavía no, todavia no, aún no, aun no, nunca,
    non, arrête, arrete, arrêter, arreter, attends, attendez, annule, annuler, laisse, laisse tomber, laisse ça, laisse ca, ne fais pas, ne le fais pas, pas maintenant, pas encore, jamais,
    não, nao, espere, deixa, deixa pra lá, deixa disso, pare, não faça, nao faca, nunca,
    aspetta, aspetti, annulla, annullare, lascia, lascia stare, lascia perdere, fermati, ferma, basta, non, non farlo, mai,
    nahi, nahin, nai, na, mat, mat karo, mat karna, na karo, ruko, ruk, rehne do, rahne do, chhodo, chodo, chhod do, band karo, cancel karo, bilkul nahi,
    नहीं, नही, नहिं, ना, मत, मत करो, न करो, रुको, रुक, रहने दो, छोड़ो, छोड़ दो, बंद करो, कैंसल करो, बिल्कुल नहीं, अभी नहीं
    """)

    private static let questions = phrases("""
    which, what, whats, where, when, why, how, who, whom, whose,
    should i, shall i, should we, shall we, can you, could you, would you, will you, do you, did you, do i,
    does it, does that, is it, is that, is this, are you, are we, are they, have you, has it,
    what about, how about, what if, which one, which file,
    was, welche, welcher, welches, welchen, welchem, wo, wie, warum, wieso, weshalb, wann, wer, wen, wem, wessen, ob,
    cuál, cual, cuáles, cuales, cómo, como, dónde, donde, adónde, adonde, quién, quien, quiénes, quienes, cuándo, cuando, cuánto, cuanto, cuánta, cuanta, cuántos, cuantos, cuántas, cuantas,
    quel, quelle, quels, quelles, quoi, où, ou, comment, pourquoi, quand, qui, combien, lequel, laquelle,
    qual, quais, onde, quando, quem, quanto, quanta, quantos, quantas, porquê, porque,
    quale, quali, cosa, dove, come, chi, perché, perche, quanti, quante,
    kya, kyaa, kaun, kaunsa, kaunsi, kab, kahan, kahaan, kaise, kaisa, kitna, kitne, kitni,
    क्या, कौन, कौन सा, कौनसा, कौनसी, कब, कहाँ, कहां, कैसे, कैसा, कितना, कितने
    """)

    private static let doubts = phrases("""
    i can, i could, i will, ill, we can, we could, we will, lets, he can, she can, they can,
    but, instead, rather, actually, though, although, however, except, not, maybe, perhaps, probably, guess, suppose,
    later, tomorrow, whatever, anyway, only, other, another, different, else, or, if, unless, whether, said, says, told, asked, mentioned, know, bye, goodbye,
    change, switch, replace, see you, see ya,
    aber, stattdessen, eigentlich, vielleicht, lieber, nur, anderes, andere, anderen, obwohl, trotzdem,
    pero, quizás, quizas, tal, solo, otro, otra, otros, otras, diferente, aunque, mejor, en vez, en lugar,
    mais, plutôt, plutot, seulement, autre, autres, différent, different, peut, être, etre, au lieu, sauf, pourtant, ne, pas,
    mas, talvez, outro, outra, outros, outras, diferente, embora, porém, porem, em vez, ao invés, ao inves,
    ma, invece, piuttosto, forse, altro, altra, altri, altre, diverso, diversa, sebbene,
    lekin, par, magar, shayad, sirf, doosra, dusra, doosri, dusri, alag, agar, balki,
    लेकिन, पर, मगर, शायद, सिर्फ, दूसरा, दूसरी, अलग, अगर, बल्कि
    """)

    /// They pay only together with their object: "send money", "add funds", "start subscription".
    private static let payingVerbs: Set<String> = ["send", "transfer", "add", "start"]

    private static let payments = phrases("""
    pay, pays, paying, buy, buys, buying, purchase, purchasing, order, ordering, checkout, check out,
    subscribe, subscribing, renew, renewing, spend, spending, top up, topup, recharge, donate, donating,
    send money, send funds, transfer money, transfer funds, add funds,
    start subscription, start membership, renew subscription, renew membership,
    start a subscription, start a membership, start the subscription, start the membership,
    start my subscription, start my membership, start your subscription, start your membership,
    renew a subscription, renew a membership, renew the subscription, renew the membership,
    renew my subscription, renew my membership, renew your subscription, renew your membership,
    kaufen, kaufe, kauf, kaufst, bezahlen, bezahle, bezahl, zahle, zahlen, zahl, bestellen, bestelle, buchen, buche,
    comprar, compra, compro, cómpralo, compralo, comprarlo, comprarla, paga, pagar, págalo, pagalo, pagarla, adquirir, reservar, reserva,
    acheter, achète, achete, achetez, paie, payer, paye, payez, commande, commander, réserver, reserver, régler, regler,
    compre, pague, encomendar,
    comprare, acquista, acquistare, ordinare, ordina, prenota, prenotare, pagare, pagalo,
    kharid, kharido, kharidna, khareed, khareedo, khareedna, kharid lo, khareed lo, payment, bhugtan, paise do, paisa do,
    खरीद, खरीदो, खरीदना, खरीदें, खरीद लो, भुगतान, पैसे दो, पैसे भरो, पेमेंट, चुकाओ
    """)

    /// Action words grouped by meaning, in every language of the tables below.
    private static let actions: [(group: String, words: [[String]])] = [
        ("delete", phrases("""
        delete, deletes, deleting, deleted, erase, erases, erasing, remove, removes, removing, wipe, wipes, wiping, discard, discards, discarding, clear, clears, clearing, throw away, throws away, throw it away, uninstall, uninstalls, uninstalling, empty, trash,
        loschen, losch, losche, loscht, entfernen, entferne, entfernt, entfern, wegwerfen, wirf weg, leeren, leere, deinstallieren, deinstalliere, deinstallier,
        eliminar, elimina, eliminalo, eliminarlo, eliminarla, borrar, borra, borralo, borrarla, borrarlo, quitar, quita, quitalo, vaciar, desinstalar, desinstala, desinstalarlo,
        supprimer, supprime, supprimez, effacer, efface, effacez, retirer, retire, vider, vide, desinstaller, desinstalle,
        apagar, apaga, apague, apagalo, apagala, excluir, exclui, exclua, excluilo, remover, remove, remova, esvaziar, esvazie, desinstalar, desinstale, desinstalalo,
        elimina, eliminalo, eliminarlo, eliminarla, eliminare, cancellalo, cancellarla, cancellare, cancella, rimuovi, rimuovere, rimuove, svuota, svuotare, disinstalla, disinstallare,
        hata, hatao, hata do, mita, mitao, mita do, delete karo, delete kar do, मिटा, मिटाओ, हटा, हटाओ, डिलीट
        """)),
        ("close", phrases("""
        close, closes, closing, shut, quit, exit,
        schliessen, schliess, schliesse, schliesst, zumachen, beenden, beende,
        cerrar, cierra, cierralo, cerrarlo, cerrarla, salir,
        fermer, ferme, fermez, quitter, quitte,
        fechar, fecha, feche, fechalo, fechala, sair, encerrar, encerra,
        chiudi, chiudere, chiuda, chiuderlo, chiuderla, uscire, esci,
        band, band karo, band kar do, बंद, बंद करो, बंद कर दो
        """)),
        ("send", phrases("""
        send, sends, sending, submit, submits, submitting, post, posts, posting, publish, publishes, publishing, share, shares, sharing, reply, replies, tweet, email, mail, forward,
        senden, sende, sendet, absenden, abschicken, schicken, schicke, schick, einreichen, posten, teilen,
        enviar, envia, envialo, enviarlo, enviarla, mandar, mandalo, mandarla, publicar, publica, compartir, comparte, responder, contesta,
        envoyer, envoie, envoyez, envoiela, expedier, expedie, poster, publier, publie, partager, partage, repondre, reponds,
        enviar, envia, envie, enviarlo, enviarla, publicar, publique, compartilhar, compartilhe, responder, responde,
        invia, inviare, invialo, inviarlo, inviarla, spedire, spedisci, spedirlo, pubblicare, pubblica, condividere, condividi, rispondere, rispondi,
        bhej, bhejo, bhej do, bhejna, submit karo, submit kar do, भेज, भेजो, भेज दो
        """)),
        ("save", phrases("""
        save, saves, saving, store, stores, storing,
        speichern, speicher, speichere, speichert, sichern, sichere,
        guardar, guarda, guardalo, guardarlo, guardarla, salvar, salva, salvarlo, salvarla,
        enregistrer, enregistre, enregistrez, sauvegarder, sauvegarde,
        salvar, salva, salve, salvarlo, salvarla, guardar, guarda, guardalo,
        salva, salvare, salvalo, salvarlo, salvarla, conservare, conserva,
        save karo, save kar do, सेव, सहेज, सहेजो
        """)),
        ("install", phrases("""
        install, installs, installing, reinstall, reinstalling, setup, set up, installer,
        installieren, installiere, installiert, einrichten, richte ein,
        instalar, instala, instalalo, instalarlo, instalarla,
        installer, installe, installez,
        instalar, instala, instale, instalalo,
        installa, installare, installalo, installarlo, installarla,
        install karo, install kar do, इंस्टॉल
        """)),
        ("buy", payments),
        ("open", phrases("""
        open, opens, opening, launch, launches, launching,
        offnen, offne, offnet, aufmachen, starten, starte,
        abrir, abre, abrelo, abrirlo, abrirla, lanzar, inicia, iniciar,
        ouvrir, ouvre, ouvrez, lancer, lance,
        abrir, abre, abra, abrirlo, abrirla, iniciar, inicie,
        apri, aprire, aprirlo, aprirla, avvia, avviare,
        khol, kholo, khol do, खोल, खोलो, खोल दो
        """)),
        ("move", phrases("""
        move, moves, moving, relocate, relocates,
        verschieben, verschiebe, verschiebt, bewegen, bewege,
        mover, mueve, muevelo, moverlo, moverla, trasladar, traslada, transfiere, transferir,
        deplacer, deplace, deplacez, bouger, bouge, transferer, transfere,
        mover, mova, movelo, movela, transferir, transfere, transfira,
        sposta, spostare, spostalo, spostarla, muovi, muovere, trasferire, trasferisci,
        move karo, shift karo
        """)),
        ("rename", phrases("""
        rename, renames, renaming,
        umbenennen, umbenenne, benenne um,
        renombrar, renombra, renombrarlo, renombrarla,
        renommer, renomme, renommez,
        renomear, renomeie, renomeia, renomealo,
        rinomina, rinominare, rinominalo, rinominarla,
        naam badlo, naam badal do, नाम बदलो
        """)),
        ("restart", phrases("""
        restart, restarts, restarting, reboot, reboots, rebooting,
        neustarten, neustart, neu starten, starte neu, starten sie neu,
        reiniciar, reinicia, reinicialo, reiniciarlo, reiniciarla, rearrancar, rearranca,
        redemarrer, redemarre, redemarrez,
        reiniciar, reinicia, reinicie, reiniciarlo, reiniciarla,
        riavvia, riavviare, riavvialo, riavviarlo,
        restart karo, restart kar do, रीस्टार्ट, फिर से शुरू
        """)),
    ]

    private static let notSaving = phrases("""
    dont save, do not save, dont want to save, do not want to save, not saved, without saving, close without saving,
    unsaved changes, unsaved, discard changes, discard the changes, discard the unsaved changes,
    throw away changes, throwing away changes, throw away the changes, changes that are not saved,
    nicht speichern, ohne speichern, ohne zu speichern, nicht gespeichert, ungespeicherte anderungen, änderungen verwerfen, anderungen verwerfen,
    anderungen gehen verloren, änderungen gehen verloren,
    ne pas enregistrer, sans enregistrer, sans sauvegarder, modifications non enregistrees, non enregistrees,
    no guardar, sin guardar, cambios sin guardar, no guardados, descartar cambios, descartar los cambios, descartar los cambios sin guardar,
    nao salvar, não salvar, sem salvar, sem guardar, alteracoes nao salvas, alterações não salvas, descartar alteracoes, descartar as alteracoes,
    non salvare, senza salvare, modifiche non salvate, scartare le modifiche, scarta le modifiche,
    save mat, save na, save nahi, save mat karo, save na karo, save nahi karna, save kiye bina, bina save kiye,
    सेव मत, सेव नहीं, सेव मत करो, सेव न करो, सेव नहीं करना, बिना सेव किए, सेव किए बिना
    """)

    /// Answers that name exactly the act of not saving (or throwing the changes away), in every language.
    private static let notSavingYes = phrases("""
    dont save, don't save, do not save, dont save it, don't save it, do not save it,
    no need to save, no need to save it, no need saving, without saving, not save, not save it, not saving,
    dont save changes, don't save changes, dont save the changes, don't save the changes,
    discard, discard it, discard changes, discard the changes, discard all changes,
    throw it away, throw them away, throw away changes, throw away the changes, dont keep it, don't keep it,
    nicht speichern, nicht sichern, ohne zu speichern, ohne speichern, ohne speichern schliessen, ohne speichern schließen,
    ohne zu speichern schliessen, ohne zu speichern schließen, einfach schliessen nicht speichern, einfach schließen nicht speichern,
    schliessen ohne zu speichern, schließen ohne zu speichern, schliessen ohne speichern, schließen ohne speichern,
    nicht speichern und schliessen, nicht speichern und schließen, nicht speichern schliessen, nicht speichern schließen,
    verwerfen, anderungen verwerfen, änderungen verwerfen, die anderungen verwerfen, die änderungen verwerfen,
    alle anderungen verwerfen, alle änderungen verwerfen,
    nicht behalten, nicht behalten und schliessen, nicht behalten und schließen,
    no guardar, no guardar los cambios, no guardar cambios, no guardes, no guardes los cambios, no lo guardes,
    sin guardar, sin guardar los cambios, sin guardar cambios,
    cerrar sin guardar, cierra sin guardar, cerrar sin guardar los cambios, cierra sin guardar los cambios, cierra sin guardar cambios,
    descartar, descartar cambios, descartar los cambios, descarta los cambios, descartar todo,
    no salvar, sin salvar,
    ne pas enregistrer, ne pas enregistrer les modifications, ne pas sauvegarder, ne pas sauvegarder les modifications,
    sans enregistrer, sans sauvegarder, sans enregistrer les modifications, ne l'enregistre pas, ne le sauvegarde pas,
    ne sauvegarde pas, ne pas garder, fermer sans enregistrer, ferme sans enregistrer, fermer sans sauvegarder, ferme sans sauvegarder,
    ignorer, ignorer les modifications,
    nao salvar, não salvar, nao salvar as alteracoes, não salvar as alterações, nao salvar alteracoes, nao salve, não salve,
    nao salve as alteracoes, não salve as alterações, sem salvar, sem salvar as alteracoes, sem salvar as alterações,
    sem guardar, sem guardar as alteracoes, sem guardar as alterações, nao guardar, nao guardar as alteracoes, nao guarde,
    fechar sem salvar, fecha sem salvar, fechar sem salvar as alteracoes, fechar sem salvar as alterações,
    descartar, descartar alteracoes, descartar as alteracoes, descartar alterações, descartar as alterações, descarte as alteracoes,
    non salvare, non salvare le modifiche, non lo salvare, non la salvare, senza salvare, senza salvare le modifiche, senza salvare modifiche,
    non salvare e chiudi, non salvare e chiudere, chiudi senza salvare, chiudere senza salvare, chiudi senza salvare le modifiche,
    scarta, scarta le modifiche, scartare, scartare le modifiche, non salva, non salvare tutto, non conservare,
    save mat karo, save mat karna, save na karo, save nahi karna, save nahi karo,
    save mat karo band karo, save mat karke band karo, save mat karna band karo,
    save kiye bina band karo, bina save kiye band karo, bina save kiye, save kiye bina,
    save mat karo aur band karo, save mat karo aur close karo, band karo save mat karo,
    सेव मत करो, सेव मत करना, सेव न करो, सेव नहीं करो, सेव नहीं करना,
    सेव मत करो बंद करो, सेव मत करके बंद करो, सेव किए बिना बंद करो, बिना सेव किए बंद करो,
    बिना सेव किए, सेव किए बिना, सेव मत करो और बंद करो
    """)

    /// Words that may stay beside a not-saving answer: agreements and small connectors.
    private static let notSavingConnectors: Set<String> = Set(phrases("""
    und, y, et, e, aur, dann, then, einfach, nur, just, lo, la, los, las, el, le, les, en, o, a, al
    """).flatMap { $0 })

    private static let notSavingNo: Set<String> = ["no", "nein", "non", "nao"]

    /// Whether a yes to the question does nothing but leave without saving. Only the app's own sentence at the end
    /// says so: a typed text, a file name or a window title in the question may hold any words.
    private static func throwsAway(_ asked: String) -> Bool {
        asked.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(Guard.discardAsk)
    }

    /// Whether the question is about not saving, discarding or losing unsaved changes.
    private static func aboutNotSaving(_ question: [String]) -> Bool {
        if hasPhrase(notSaving, in: question) { return true }
        let discard = phrases("discard, discards, discarding, throw away, throwing away, throws away, verwerfen, descartar, descartar, supprimer, scartare, scarta, jogar fora, deitar fora")
        let changes = phrases("changes, change, unsaved, anderungen, änderungen, ungespeichert, modifications, cambios, alteracoes, alterações, modifiche")
        return hasPhrase(discard, in: question) && hasPhrase(changes, in: question)
    }

    /// A yes that names exactly the act of not saving. nil when the answer names no such act.
    private static func notSavingAnswer(_ answer: [String], asked: [String]) -> SpokenAnswer? {
        let sorted = notSavingYes.sorted { $0.count > $1.count }
        var rest: [String] = []
        var i = 0
        var matched = false
        while i < answer.count {
            if let phrase = sorted.first(where: { i + $0.count <= answer.count && Array(answer[i..<(i + $0.count)]) == $0 }) {
                matched = true
                i += phrase.count
            } else {
                rest.append(answer[i])
                i += 1
            }
        }
        guard matched else { return nil }
        // "No, don't save it": a bare no to "should I save?" names the same act.
        if rest.allSatisfy({ notSavingNo.contains($0) }) { return .yes }
        // Any other refusal still wins: "don't save it, wait".
        if hasPhrase(refusals, in: rest) { return .no }
        if hasPhrase(questions, in: rest) || hasPhrase(doubts, in: rest) { return .unclear }
        guard rest.allSatisfy({ follows.contains($0) || soft.contains($0) || notSavingConnectors.contains($0) || asked.contains($0) }) else { return .unclear }
        return .yes
    }

    /// The meaning groups of the action words in `words`.
    private static func actionGroups(in words: [String]) -> Set<String> {
        var found: Set<String> = []
        for action in actions where hasPhrase(action.words, in: words) { found.insert(action.group) }
        return found
    }

    /// Polite and little words: they do not change an answer and do not count as meaningful.
    private static let soft: Set<String> = Set(phrases("""
    please, pls, plz, mate, bro, bruh, yaar, yar, buddy, pal, dude, man, vega, thanks, thankyou, thx, thank, you,
    sir, madam, maam, um, uhm, uh, uhh, erm, hmm, hm, ah, oh, well, hey, hi, hello, just, so, and,
    bitte, danke, por favor, favour, favor, gracias, obrigado, obrigada, merci, grazie, per favore,
    s'il te plaît, sil te plait, s'il vous plaît, sil vous plait, dhanyavad, dhanyawad, shukriya, shukria, kripya,
    ji, जी, zara, bhai, bhaiya, great, perfect, correct, good, perfecto, venga, parfait, perfeito, perfetto, super, prima, accha, acha, achha
    """).flatMap { $0 })

    /// Words that may follow a yes: what is done, and to what.
    private static let follows: Set<String> = Set((agreements + payments + actions.flatMap(\.words) + phrases("""
    tab, tabs, window, windows, page, pages, app, apps, program, programs, folder, folders, item, items, picture, pictures, of, these, those, there, installer, installing,
    it, that, this, them, all, everything, the, a, my, one, file, files, now, then, with, for, me, i, am, im, want, to, you, can, may, already, again, both, away, right,
    delete, remove, send, close, save, post, submit, empty, erase, move, do, done, discard, install, uninstall, without, saving,
    das, die, den, es, alles, jetzt, datei, ich, will, mir, bitte, löschen, lösch, lösche, senden, sende, schick, schicke, schließen, schließ, speichern, speicher, mach, tu, weiter,
    lo, la, los, las, eso, esto, todo, ahora, archivo, bórralo, borralo, borra, elimina, elimínalo, envía, envíalo, cierra, guarda,
    le, les, ça, tout, maintenant, fichier, supprime, supprimer, envoie, envoyer, ferme, fermer, enregistre,
    o, isso, isto, tudo, agora, arquivo, apaga, apague, envia, envie, fecha, feche, salva,
    lo, tutto, ora, adesso, elimina, cancellalo, invia, invialo, chiudi, salva,
    ise, isko, usko, use, ye, yeh, wo, woh, sab, abhi, file ko, ko, kar, do, dijiye, hata, hatao, hata do, bhej, bhejo, bhej do, band, mita, mita do, le, lo, lena, hai, hain,
    इसे, इसको, उसे, उसको, ये, यह, वो, वह, सब, अभी, को, कर, दो, हटा, हटाओ, भेज, भेजो, मिटा, है, डिलीट, सेव, फाइल
    """)).flatMap { $0 })

    private static func fits(_ words: [String], asked: Set<String>) -> Bool {
        words.allSatisfy { follows.contains($0) || soft.contains($0) || asked.contains($0) }
    }

    /// One-word agreements, like "yes", as opposed to an order like "do it".
    private static let shortAgreements = agreements.filter { $0.count == 1 }

    // MARK: Rules

    /// Takes the file and folder names out of a question before its action words are read.
    public static func withoutNames(_ names: [String], in text: String) -> String {
        var out = text
        for name in names.sorted(by: { $0.count > $1.count }) {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: clean) + "(?![\\p{L}\\p{N}])"
            out = out.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    /// Drops the part of `heard` that is just Vega's question picked up by the microphone.
    /// A real answer that follows the echo ("...go ahead and delete it? yes") stays.
    private static func withoutEcho(_ heard: [String], asked: [String]) -> [String] {
        guard !asked.isEmpty, heard.count >= 2 else { return heard }
        var matched = 0
        var index = 0
        for word in heard {
            var found = false
            while index < asked.count {
                if asked[index] == word {
                    found = true
                    index += 1
                    break
                }
                index += 1
            }
            if !found { break }
            matched += 1
        }
        guard matched >= 2 else { return heard }
        let rest = Array(heard[matched...])
        let restCore = dropLeadingSoft(rest)
        if !restCore.isEmpty {
            // "should I do it" is a question, not "should I" plus a yes. Only a clear yes or no after it counts.
            if !hasPrefix(questions, in: heard)
                || hasPrefix(shortAgreements, in: restCore)
                || hasPrefix(refusals, in: restCore)
                || hasPrefix(payments, in: restCore) {
                return rest
            }
            return heard
        }
        guard Double(matched) / Double(heard.count) >= 0.6 else { return heard }
        // "go ahead" is a real yes even when the question had those words too.
        if matched <= 2, hasPrefix(agreements, in: dropLeadingSoft(heard)) || hasPrefix(payments, in: dropLeadingSoft(heard)) {
            return heard
        }
        return []
    }

    private static func dropLeadingSoft(_ words: [String]) -> [String] {
        var start = 0
        while start < words.count, soft.contains(words[start]) { start += 1 }
        return Array(words[start...])
    }

    private static func hasPrefix(_ list: [[String]], in words: [String]) -> Bool {
        list.contains { phrase in
            phrase.count <= words.count && Array(words[0..<phrase.count]) == phrase
        }
    }

    private static func hasPhrase(_ list: [[String]], in words: [String]) -> Bool {
        list.contains { phrase in
            guard phrase.count <= words.count else { return false }
            for start in 0...(words.count - phrase.count) where Array(words[start..<(start + phrase.count)]) == phrase {
                return true
            }
            return false
        }
    }

    private static func phrases(_ list: String) -> [[String]] {
        list.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { squash(split(String($0))) }
            .filter { !$0.isEmpty }
    }

    /// Lowercase words, without accents, punctuation or doubled words side by side.
    private static func squash(_ words: [String]) -> [String] {
        var out: [String] = []
        for word in words where out.last != word { out.append(word) }
        return out
    }

    private static func split(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if scalar == "'" || scalar == "’" || scalar == "‘" || scalar == "ʼ" || scalar == "`" { continue }
            if isWordPart(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .nonspacingMark, .spacingMark, .enclosingMark:
            true
        default:
            false
        }
    }
}
