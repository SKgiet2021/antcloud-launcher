import Foundation

/// The languages to expect from the owner, from the Mac's languages and region.
/// Speech recognition writes noise down as words of any language, so words in an unexpected writing are not yet a wish.
public struct Tongue: Sendable {
    /// Told to the voice with its instructions.
    public let hint: String
    private let known: NSRegularExpression?

    public init(languages: [String] = Locale.preferredLanguages, region: String? = Locale.current.region?.identifier) {
        var scripts: Set<String> = ["Latn"]
        func add(_ language: Locale.Language) {
            if let script = Locale.Language(identifier: language.maximalIdentifier).script { scripts.insert(script.identifier) }
        }
        for language in languages { add(Locale.Language(identifier: language)) }
        if let region {
            for one in Locale.availableIdentifiers {
                let locale = Locale(identifier: one)
                if locale.region?.identifier == region { add(locale.language) }
            }
        }
        // Some names stand for several writings, or for a style of one.
        let parts: [String: [String]] = [
            "Kore": ["Hang", "Hani"], "Jpan": ["Hira", "Kana", "Hani"], "Hans": ["Hani"], "Hant": ["Hani"], "Aran": ["Arab"],
        ]
        let sets = Set(scripts.flatMap { parts[$0] ?? [$0] }).sorted()
            .map { "\\p{Script=\($0)}" }
            .filter { (try? NSRegularExpression(pattern: "[\($0)]")) != nil }
        known = try? NSRegularExpression(pattern: "[" + sets.joined() + "\\p{Script=Common}\\p{Script=Inherited}]")

        let english = Locale(identifier: "en")
        let names = languages.compactMap { english.localizedString(forLanguageCode: Locale(identifier: $0).language.languageCode?.identifier ?? "") }
        var seen = Set<String>()
        let first = names.filter { seen.insert($0).inserted }.joined(separator: ", ")
        let place = region.flatMap { english.localizedString(forRegionCode: $0) }
        hint = "The owner's Mac is set to \(first.isEmpty ? "English" : first)" + (place.map { ", in \($0)" } ?? "")
            + ". Expect that language, the usual languages of that place, or a mix of them. Words that seem to be in another language are most likely noise or misheard."
    }

    /// The writings in the text that nobody expects here, when they are most of it. Empty when all is well.
    func strange(in text: String) -> Set<String> {
        guard let known else { return [] }
        var letters = 0, foreign = 0
        var names = Set<String>()
        for character in text where character.isLetter {
            letters += 1
            let one = String(character)
            guard known.firstMatch(in: one, range: NSRange(one.startIndex..., in: one)) == nil else { continue }
            foreign += 1
            // "HANGUL SYLLABLE GA": the first word names the writing.
            if let name = character.unicodeScalars.first?.properties.name?.split(separator: " ").first { names.insert(String(name)) }
        }
        return foreign * 2 > letters ? names : []
    }
}
