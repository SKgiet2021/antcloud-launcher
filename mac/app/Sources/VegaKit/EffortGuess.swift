import Foundation

extension Effort {
    /// The effort for a task that did not come through the live voice, guessed from its words.
    /// Whole words only, in English and common Hindi, also written in Latin letters.
    public static func guess(_ task: String) -> Effort {
        let lower = task.lowercased()
        let words = lower.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        let phrase = " " + words.joined(separator: " ") + " "

        // Over 220 letters is a long job.
        if task.filter({ $0.isLetter }).count > 220 { return .deep }

        // Three or more parts make a long job: "and then", semicolons or a numbered list.
        let andThen = words.indices.dropLast().filter { words[$0] == "and" && words[$0 + 1] == "then" }.count
        let semicolons = task.reduce(0) { $1 == ";" || $1 == "；" ? $0 + 1 : $0 }
        if 1 + andThen + semicolons >= 3 { return .deep }
        if numberedItems(lower) >= 3 { return .deep }

        if words.contains(where: { deepWords.contains($0) }) { return .deep }
        if deepPhrases.contains(where: { phrase.contains(" \($0) ") }) { return .deep }

        // Short, plain commands: up to six words, one of the everyday verbs, no "and".
        if !words.isEmpty, words.count <= 6,
           !words.contains("and"), !words.contains("aur"), !words.contains("और"),
           quickStarts.contains(words[0]) || words.contains(where: { quickHindi.contains($0) })
            || closeHindi(words) {
            return .quick
        }
        return .normal
    }

    /// "band karo" and its cousins, in both writings.
    private static func closeHindi(_ words: [String]) -> Bool {
        let auxiliaries: Set<String> = ["karo", "kar", "kardo", "do", "करो", "कर", "दो"]
        return words.indices.dropLast().contains { index in
            (words[index] == "band" || words[index] == "बंद") && auxiliaries.contains(words[index + 1])
        }
    }

    private static let deepWords: Set<String> = [
        // English
        "draw", "draws", "drawing", "drawings", "drawn", "sketch", "sketches", "sketching", "sketched",
        "paint", "paints", "painting", "paintings", "painted", "illustrate", "illustrates", "illustrating",
        "edit", "edits", "editing", "edited", "revise", "revises", "revising", "revised",
        "modify", "modifies", "modifying", "modified",
        "compare", "compares", "comparing", "compared", "comparison", "comparisons",
        "sort", "sorts", "sorting", "sorted", "spreadsheet", "spreadsheets",
        "setup", "configure", "configures", "configuring", "configured",
        "troubleshoot", "troubleshoots", "troubleshooting", "troubleshot",
        "diagnose", "diagnoses", "diagnosing",
        "careful", "carefully", "cautious", "cautiously",
        "think", "thinks", "thinking", "sochkar", "socho", "sochna", "tulna", "सोचकर", "सोचो", "तुलना",
    ]

    private static let deepPhrases: [String] = [
        "set up", "sets up", "setting up", "set it up", "set this up", "set that up", "set them up",
        "step by step", "dhyan se", "dhyaan se", "soch ke", "tulna karo", "theek karo",
        "ध्यान से", "सोच के", "तुलना करो", "ठीक करो",
    ]

    private static let quickStarts: Set<String> = [
        // English
        "open", "opens", "opening", "opened", "close", "closes", "closing", "closed",
        "start", "starts", "starting", "show", "shows", "showing", "shown",
        "mute", "mutes", "muting", "unmute", "unmutes", "pause", "pauses", "pausing",
        "play", "plays", "playing",
    ]

    /// Hindi verbs often come after the thing: "Notepad kholo". They can stand anywhere in a short task.
    private static let quickHindi: Set<String> = [
        // In Latin letters
        "kholo", "khol", "kholiye", "kholna", "chalao", "chala", "chalado",
        "chalu", "shuru", "dikhao", "dikha", "bajao", "baja",
        // In Devanagari
        "खोलो", "खोल", "खोलिए", "खोलना", "चलाओ", "चालू", "शुरू",
        "दिखाओ", "दिखा", "बजाओ", "बजा", "म्यूट", "पॉज़", "प्ले",
    ]

    /// How many items begin with a number like "1." or "2)".
    private static func numberedItems(_ lower: String) -> Int {
        let pattern = #"(?m)(?:^|[\s;,])\d{1,2}\s*[.)](?=\s|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        let range = NSRange(lower.startIndex..., in: lower)
        return regex.numberOfMatches(in: lower, range: range)
    }
}
