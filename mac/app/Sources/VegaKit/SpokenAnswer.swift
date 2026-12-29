import Foundation

/// What the owner answered aloud to "shall I go ahead?". Read by the app from their own words, never by the voice.
public enum SpokenAnswer: Sendable, Equatable {
    case yes, no
    /// Neither: ask again.
    case unclear

    /// `heard`: the owner's words since the question. `asked`: the question, to know an echo of it. `money`: paying needs more than a bare yes.
    public static func read(_ heard: String, asked: String, money: Bool) -> SpokenAnswer {
        let spoken = squash(split(heard))
        guard !spoken.isEmpty else { return .unclear }
        let answer = withoutEcho(spoken, asked: squash(split(asked)))
        guard !answer.isEmpty else { return .unclear }

        // A refusal anywhere wins over a yes.
        if hasPhrase(refusals, in: answer) { return .no }

        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") { return .unclear }
        if hasPhrase(questions, in: answer) || hasPhrase(doubts, in: answer) { return .unclear }

        let core = dropLeadingSoft(answer)
        guard !core.isEmpty else { return .unclear }
        // A yes is a short answer, at most about 8 meaningful words.
        guard answer.filter({ !soft.contains($0) }).count <= 8 else { return .unclear }

        // Other people in the room also begin with "ok" or "sure": every further word must belong to the answer.
        guard fits(core, asked: Set(squash(split(asked)))) else { return .unclear }

        let agrees = hasPrefix(agreements, in: core)
        if money {
            // Paying takes a yes together with a word for paying. "Buy it" alone may be the voice's own question in the microphone.
            return agrees && hasPhrase(payments, in: answer) ? .yes : .unclear
        }
        // Said in every room and every film: too little for a yes. The owner is asked once more.
        if core.allSatisfy({ weak.contains($0) || soft.contains($0) }) { return .unclear }
        return agrees ? .yes : .unclear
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
    rename, change, switch, replace, see you, see ya,
    aber, stattdessen, eigentlich, vielleicht, lieber, nur, anderes, andere, anderen, obwohl, trotzdem,
    pero, quizás, quizas, tal, solo, otro, otra, otros, otras, diferente, aunque, mejor, en vez, en lugar,
    mais, plutôt, plutot, seulement, autre, autres, différent, different, peut, être, etre, au lieu, sauf, pourtant, ne, pas,
    mas, talvez, outro, outra, outros, outras, diferente, embora, porém, porem, em vez, ao invés, ao inves,
    ma, invece, piuttosto, forse, altro, altra, altri, altre, diverso, diversa, sebbene,
    lekin, par, magar, shayad, sirf, doosra, dusra, doosri, dusri, alag, agar, balki,
    लेकिन, पर, मगर, शायद, सिर्फ, दूसरा, दूसरी, अलग, अगर, बल्कि
    """)

    private static let payments = phrases("""
    pay, pays, paying, buy, buys, buying, purchase, purchasing, order, ordering, checkout, check out,
    subscribe, subscribing, renew, renewing, spend, spending, top up, recharge, donate, donating,
    kaufen, kaufe, kauf, kaufst, bezahlen, bezahle, bezahl, zahle, zahlen, zahl, bestellen, bestelle, buchen, buche,
    comprar, compra, compro, cómpralo, compralo, comprarlo, comprarla, paga, pagar, págalo, pagalo, pagarla, adquirir, reservar, reserva,
    acheter, achète, achete, achetez, paie, payer, paye, payez, commande, commander, réserver, reserver, régler, regler,
    compre, pague, encomendar,
    comprare, acquista, acquistare, ordinare, ordina, prenota, prenotare, pagare, pagalo,
    kharid, kharido, kharidna, khareed, khareedo, khareedna, kharid lo, khareed lo, payment, bhugtan, paise do, paisa do,
    खरीद, खरीदो, खरीदना, खरीदें, खरीद लो, भुगतान, पैसे दो, पैसे भरो, पेमेंट, चुकाओ
    """)

    /// Polite and little words: they do not change an answer and do not count as meaningful.
    private static let soft: Set<String> = Set(phrases("""
    please, pls, plz, mate, bro, bruh, yaar, yar, buddy, pal, dude, man, vega, thanks, thankyou, thx, thank, you,
    sir, madam, maam, um, uhm, uh, uhh, erm, hmm, hm, ah, oh, well, hey, hi, hello, just, so, and,
    bitte, danke, por favor, favour, favor, gracias, obrigado, obrigada, merci, grazie, per favore,
    s'il te plaît, sil te plait, s'il vous plaît, sil vous plait, dhanyavad, dhanyawad, shukriya, shukria, kripya,
    ji, जी, zara, bhai, bhaiya, great, perfect, correct, good, perfecto, venga, parfait, perfeito, perfetto, super, prima, accha, acha, achha
    """).flatMap { $0 })

    /// Words that may follow a yes: what is done, and to what.
    private static let follows: Set<String> = Set((agreements + payments + phrases("""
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
