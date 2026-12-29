import Foundation

/// From a spoken name to the exact thing on the PC or on the web.
enum QuickNames {
    /// An app or a game: open_app or open_game with the exact name from the lists.
    static func program(_ spoken: String, in lists: HelperLists) -> QuickMatch<Command> {
        let entries = lists.apps.map { Entry(name: $0, game: false) } + lists.games.map { Entry(name: $0, game: true) }
        return named(spoken, entries: entries, severalLimit: 5, folder: false)
    }

    static func folder(_ spoken: String, in lists: HelperLists) -> QuickMatch<Command> {
        named(spoken, entries: lists.folders.map { Entry(name: $0, game: false) }, severalLimit: 5, folder: true)
    }

    /// The full title of an open window.
    static func window(_ spoken: String, in lists: HelperLists) -> QuickMatch<String> {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let form = normalized(raw)
        guard !form.isEmpty else { return .none }
        var titles: [String] = [], seen = Set<String>()
        for item in lists.windows {
            let title = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, seen.insert(title).inserted { titles.append(title) }
        }
        guard !titles.isEmpty else { return .none }

        struct Win {
            let title: String
            let program: Trust?
            let part: Trust?
        }
        for group in formGroups(form) {
            var windows: [Win] = []
            for title in titles {
                let parts = splitTitle(title)
                let programForm = normalized(parts.last ?? title)
                let program = programForm.isEmpty ? nil : bestLevel(group, programForm)
                var partBest: Trust?
                for text in parts + [title] {
                    let part = normalized(text)
                    guard !part.isEmpty, let level = bestLevel(group, part) else { continue }
                    if partBest == nil || level < partBest ?? .typo { partBest = level }
                }
                windows.append(Win(title: title, program: program, part: partBest))
            }

            let pool: [(String, Trust)]
            let withProgram = windows.filter { $0.program != nil }
            if !withProgram.isEmpty {
                let best = withProgram.compactMap(\.program).min() ?? .typo
                pool = withProgram.filter { $0.program == best }.map { ($0.title, best) }
            } else {
                let withPart = windows.filter { $0.part != nil }
                guard let best = withPart.compactMap(\.part).min() else { continue }
                pool = withPart.filter { $0.part == best }.map { ($0.title, best) }
            }
            guard let level = pool.first?.1 else { continue }
            var names = pool.map(\.0)
            let literal = raw.lowercased()
            let exact = names.filter { $0.lowercased() == literal }
            if exact.count == 1 { names = exact }
            if level == .typo && names.count != 1 { return .none }
            return names.count == 1 ? .one(names[0]) : .several(Array(names.prefix(5)))
        }
        return .none
    }

    /// Whether the window belongs to the program that was named, and does not only show its name, like a page in a browser.
    static func isProgram(_ spoken: String, window title: String) -> Bool {
        let form = normalized(spoken)
        guard !form.isEmpty, let program = splitTitle(title).last.map(normalized), !program.isEmpty else { return false }
        return formGroups(form).contains { bestLevel($0, program) != nil }
    }

    /// What a spoken or typed site came to: an address of the site itself, or a web search for it.
    enum Found: Sendable, Equatable {
        /// The site's home page, a page on it, or its own search page.
        case address(String)
        /// A web search: the name is not listed, only an address is known, or the site has no search of its own.
        case search(String)

        var url: String {
            switch self {
            case .address(let url), .search(let url): return url
            }
        }
    }

    /// The https address of a website, or of a search on it. For an unknown name, a web search for it.
    static func address(_ site: String, search: String?) -> String? {
        self.site(site, search: search)?.url
    }

    /// Listed site first, then a real address; any other spoken name becomes a web search, never a guessed domain.
    static func site(_ site: String, search: String?) -> Found? {
        let raw = site.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 500, !hasControl(raw) else { return nil }
        let trimmedSearch = search?.trimmingCharacters(in: .whitespacesAndNewlines)
        let words: String? = if let trimmedSearch, !trimmedSearch.isEmpty { trimmedSearch } else { nil }
        let spoken = expandDots(raw)
        let scheme = schemeOf(spoken)
        if let scheme, scheme != "http" && scheme != "https" { return nil }
        if scheme == nil {
            if let known = siteByName(spoken) { return result(for: known, search: words) }
            if spoken.contains(".") {
                guard let parsed = parseHTTPS("https://" + spoken) else { return nil }
                return from(parsed, search: words)
            }
            // A spoken name that is no address: never guess its domain, search the web for it instead.
            let flat = spoken.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !flat.contains("@"), !flat.contains("/"), !flat.contains("\\"),
                  !localNames.contains(flat.lowercased()) else { return nil }
            return webSearch(flat, search: words)
        }
        guard let parsed = parseHTTPS(spoken) else { return nil }
        return from(parsed, search: words)
    }

    private static func from(_ parsed: Parsed, search: String?) -> Found? {
        if let known = byHost[stripWWW(parsed.host)] {
            if let search { return result(for: known, search: search) }
            return within(parsed.isBare ? known.home : parsed.url).map { .address($0) }
        }
        if let search { return siteSearch(parsed.host, search) }
        return within(parsed.url).map { .address($0) }
    }

    /// Names that point inside a home or office network, never on the web.
    static let localNames: Set<String> = ["localhost", "intranet", "local", "localdomain"]
}

// MARK: - Names on the PC

private extension QuickNames {
    enum Trust: Int, Comparable {
        case exact = 0, words = 1, joined = 2, typo = 3

        static func < (left: Trust, right: Trust) -> Bool { left.rawValue < right.rawValue }
    }

    struct NameForm: Sendable, Equatable {
        let tokens: [String]
        let compact: String
        var folded: String { tokens.joined(separator: " ") }
        var isEmpty: Bool { tokens.isEmpty }
    }

    struct Entry {
        let name: String
        let game: Bool
        let form: NameForm

        init(name: String, game: Bool) {
            self.name = name
            self.game = game
            form = QuickNames.normalized(name)
        }
    }

    static let suffixes: Set<String> = ["app", "game", "launcher", "folder", "window"]
    static let junkWords: Set<String> = ["uninstall", "uninstaller", "help", "readme", "website"]

    /// Folding for names: case, accents, punctuation, ™ ®, "the", and a trailing app/game/launcher/folder/window.
    static func normalized(_ text: String) -> NameForm {
        let cleaned = text
            .replacingOccurrences(of: "™", with: "")
            .replacingOccurrences(of: "®", with: "")
            .replacingOccurrences(of: "℠", with: "")
            .replacingOccurrences(of: "©", with: "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        var tokens: [String] = [], current = ""
        for character in cleaned {
            if character == "'" || character == "’" || character == "‘" || character == "`" { continue }
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        tokens = tokens.filter { $0 != "the" }
        while tokens.count > 1, let last = tokens.last, suffixes.contains(last) { tokens.removeLast() }
        return NameForm(tokens: tokens, compact: tokens.joined())
    }

    /// Known short names, only used when a matching entry exists in the list.
    static let aliases: [String: [NameForm]] = {
        let table: [(String, [String])] = [
            ("vs code", ["visual studio code"]), ("vscode", ["visual studio code"]),
            ("ps", ["photoshop"]), ("photoshop", ["photoshop"]), ("photo shop", ["photoshop"]),
            ("cod", ["call of duty"]),
            ("gta", ["grand theft auto"]),
            ("csgo", ["counter strike global offensive", "counter strike"]),
            ("cs go", ["counter strike global offensive", "counter strike"]),
            ("cs2", ["counter strike 2", "counter strike"]),
            ("cs 2", ["counter strike 2", "counter strike"]),
            ("word", ["word"]), ("excel", ["excel"]), ("powerpoint", ["powerpoint"]), ("power point", ["powerpoint"]),
            ("explorer", ["file explorer"]), ("files", ["file explorer"]),
            ("settings", ["settings"]), ("calculator", ["calculator"]), ("paint", ["paint"]),
            ("task manager", ["task manager"]), ("taskmanager", ["task manager"]),
        ]
        var map: [String: [NameForm]] = [:]
        for (key, targets) in table {
            let form = normalized(key)
            let values = targets.map(normalized).filter { !$0.isEmpty }
            guard !values.isEmpty else { continue }
            for name in [form.folded, form.compact] where !name.isEmpty { map[name] = values }
        }
        return map
    }()

    static func formGroups(_ spoken: NameForm) -> [[NameForm]] {
        guard let targets = aliases[spoken.folded] ?? aliases[spoken.compact] else { return [[spoken]] }
        return targets.contains(spoken) ? [targets] : [targets, [spoken]]
    }

    static func bestMatches(_ forms: [NameForm], entries: [Entry]) -> (Trust, [Entry])? {
        var best: Trust?
        var matched: [(entry: Entry, level: Trust)] = []
        for entry in entries {
            guard let level = bestLevel(forms, entry.form) else { continue }
            matched.append((entry, level))
            if best == nil || level < best ?? .typo { best = level }
        }
        guard let best else { return nil }
        return (best, matched.filter { $0.level == best }.map(\.entry))
    }

    static func bestLevel(_ forms: [NameForm], _ target: NameForm) -> Trust? {
        var best: Trust?
        for form in forms {
            guard let level = matchLevel(form, target) else { continue }
            if best == nil || level < best ?? .typo { best = level }
        }
        return best
    }

    static func matchLevel(_ spoken: NameForm, _ entry: NameForm) -> Trust? {
        guard !spoken.isEmpty, !entry.isEmpty else { return nil }
        if spoken.tokens == entry.tokens { return .exact }
        if Set(spoken.tokens).isSubset(of: Set(entry.tokens)) { return .words }
        if spoken.compact == entry.compact { return .joined }
        if typoMatches(spoken.compact, entry.compact) { return .typo }
        return nil
    }

    static func typoMatches(_ spoken: String, _ entry: String) -> Bool {
        let length = spoken.count
        let limit: Int
        if length >= 9 { limit = 2 } else if length >= 5 { limit = 1 } else { return false }
        if abs(entry.count - length) > limit { return false }
        if digits(spoken) != digits(entry) { return false }
        return spoken != entry && editDistance(spoken, entry) <= limit
    }

    static func digits(_ text: String) -> String {
        String(text.filter { $0.isNumber })
    }

    static func editDistance(_ left: String, _ right: String) -> Int {
        let a = Array(left), b = Array(right)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost))
            }
            previous = current
        }
        return previous[b.count]
    }

    static func allowed(_ entry: Entry, spoken: NameForm) -> Bool {
        let markers = entry.form.tokens.filter { junkWords.contains($0) || $0.hasPrefix("uninstall") }
        guard !markers.isEmpty else { return true }
        let said = Set(spoken.tokens)
        for marker in markers {
            if said.contains(marker) || spoken.compact.contains(marker) { return true }
            if marker.hasPrefix("uninstall"), said.contains(where: { $0.hasPrefix("uninstall") }) || spoken.compact.contains("uninstall") { return true }
        }
        return false
    }

    static func named(_ spoken: String, entries: [Entry], severalLimit: Int, folder: Bool) -> QuickMatch<Command> {
        let raw = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let form = normalized(raw)
        guard !form.isEmpty else { return .none }
        let usable = entries.filter { !$0.form.isEmpty && allowed($0, spoken: form) }
        for group in formGroups(form) {
            guard let (best, chosen) = bestMatches(group, entries: usable) else { continue }
            var picked = chosen
            let literal = raw.lowercased()
            let exact = picked.filter { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == literal }
            if exact.count == 1 { picked = exact }

            var unique: [Entry] = []
            for entry in picked {
                if let index = unique.firstIndex(where: { $0.form.folded == entry.form.folded }) {
                    if entry.game && !unique[index].game { unique[index] = entry }
                } else {
                    unique.append(entry)
                }
            }
            if best == .typo && unique.count != 1 { return .none }
            if unique.count == 1 {
                let entry = unique[0]
                let act = folder ? "open_folder" : (entry.game ? "open_game" : "open_app")
                return .one(Command(act: act, name: entry.name))
            }
            return .several(Array(unique.map(\.name).prefix(severalLimit)))
        }
        return .none
    }

    static func splitTitle(_ title: String) -> [String] {
        var parts = [title]
        for separator in [" - ", " – ", " — "] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        let clean = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return clean.isEmpty ? [title] : clean
    }
}

// MARK: - Websites

private extension QuickNames {
    struct Site: Sendable {
        let domain: String
        let home: String
        let search: String?
        let names: [String]
        let hosts: [String]
    }

    static let sites: [Site] = [
        Site(domain: "youtube.com", home: "https://www.youtube.com", search: "https://www.youtube.com/results?search_query=",
             names: ["YouTube", "You Tube"], hosts: ["youtube.com", "youtu.be"]),
        Site(domain: "music.youtube.com", home: "https://music.youtube.com", search: "https://music.youtube.com/search?q=",
             names: ["YouTube Music", "YT Music"], hosts: ["music.youtube.com"]),
        Site(domain: "google.com", home: "https://www.google.com", search: "https://www.google.com/search?q=",
             names: ["Google", "Google Search"], hosts: ["google.com"]),
        Site(domain: "maps.google.com", home: "https://www.google.com/maps", search: "https://www.google.com/maps/search/?api=1&query=",
             names: ["Google Maps", "Google Map", "Maps"], hosts: ["maps.google.com"]),
        Site(domain: "images.google.com", home: "https://images.google.com", search: "https://www.google.com/search?tbm=isch&q=",
             names: ["Google Images", "Google Image", "Image Search"], hosts: ["images.google.com"]),
        Site(domain: "gmail.com", home: "https://mail.google.com", search: nil,
             names: ["Gmail", "Google Mail"], hosts: ["gmail.com", "mail.google.com"]),
        Site(domain: "drive.google.com", home: "https://drive.google.com", search: "https://drive.google.com/drive/search?q=",
             names: ["Google Drive", "GDrive", "Drive"], hosts: ["drive.google.com"]),
        Site(domain: "bing.com", home: "https://www.bing.com", search: "https://www.bing.com/search?q=",
             names: ["Bing", "Bing Search"], hosts: ["bing.com"]),
        Site(domain: "duckduckgo.com", home: "https://duckduckgo.com", search: "https://duckduckgo.com/?q=",
             names: ["DuckDuckGo", "Duck Duck Go", "DDG"], hosts: ["duckduckgo.com"]),
        Site(domain: "wikipedia.org", home: "https://www.wikipedia.org", search: "https://en.wikipedia.org/w/index.php?search=",
             names: ["Wikipedia", "Wiki"], hosts: ["wikipedia.org", "en.wikipedia.org"]),
        Site(domain: "reddit.com", home: "https://www.reddit.com", search: "https://www.reddit.com/search/?q=",
             names: ["Reddit"], hosts: ["reddit.com"]),
        Site(domain: "x.com", home: "https://x.com", search: "https://x.com/search?q=",
             names: ["X", "Twitter", "X Twitter", "X/Twitter"], hosts: ["x.com", "twitter.com"]),
        Site(domain: "instagram.com", home: "https://www.instagram.com", search: nil,
             names: ["Instagram", "Insta", "IG"], hosts: ["instagram.com"]),
        Site(domain: "facebook.com", home: "https://www.facebook.com", search: "https://www.facebook.com/search/top?q=",
             names: ["Facebook", "FB"], hosts: ["facebook.com"]),
        Site(domain: "whatsapp.com", home: "https://web.whatsapp.com", search: nil,
             names: ["WhatsApp Web", "WhatsApp", "Web WhatsApp"], hosts: ["web.whatsapp.com", "whatsapp.com"]),
        Site(domain: "discord.com", home: "https://discord.com", search: nil,
             names: ["Discord"], hosts: ["discord.com", "discord.gg"]),
        Site(domain: "twitch.tv", home: "https://www.twitch.tv", search: "https://www.twitch.tv/search?term=",
             names: ["Twitch"], hosts: ["twitch.tv"]),
        Site(domain: "netflix.com", home: "https://www.netflix.com", search: "https://www.netflix.com/search?q=",
             names: ["Netflix"], hosts: ["netflix.com"]),
        Site(domain: "primevideo.com", home: "https://www.primevideo.com", search: nil,
             names: ["Prime Video", "Amazon Prime Video", "Prime"], hosts: ["primevideo.com"]),
        Site(domain: "hotstar.com", home: "https://www.hotstar.com", search: nil,
             names: ["Hotstar", "JioHotstar", "Jio Hotstar", "Disney+ Hotstar"], hosts: ["hotstar.com", "jiohotstar.com"]),
        Site(domain: "spotify.com", home: "https://open.spotify.com", search: "https://open.spotify.com/search/",
             names: ["Spotify"], hosts: ["spotify.com", "open.spotify.com"]),
        Site(domain: "amazon.in", home: "https://www.amazon.in", search: "https://www.amazon.in/s?k=",
             names: ["Amazon", "Amazon India"], hosts: ["amazon.in"]),
        Site(domain: "flipkart.com", home: "https://www.flipkart.com", search: "https://www.flipkart.com/search?q=",
             names: ["Flipkart"], hosts: ["flipkart.com"]),
        Site(domain: "store.steampowered.com", home: "https://store.steampowered.com", search: "https://store.steampowered.com/search/?term=",
             names: ["Steam Store", "Steam Shop", "Steam"], hosts: ["store.steampowered.com", "steampowered.com"]),
        Site(domain: "epicgames.com", home: "https://store.epicgames.com", search: nil,
             names: ["Epic Games", "Epic Games Store", "Epic Store", "Epic"], hosts: ["epicgames.com", "store.epicgames.com"]),
        Site(domain: "battle.net", home: "https://shop.battle.net", search: nil,
             names: ["Battle.net Shop", "Battle.net Store", "Battle.net", "Blizzard Shop", "Battle Net"],
             hosts: ["shop.battle.net", "battle.net", "us.shop.battle.net"]),
        Site(domain: "github.com", home: "https://github.com", search: "https://github.com/search?q=",
             names: ["GitHub"], hosts: ["github.com"]),
        Site(domain: "stackoverflow.com", home: "https://stackoverflow.com", search: "https://stackoverflow.com/search?q=",
             names: ["Stack Overflow", "StackOverflow"], hosts: ["stackoverflow.com"]),
        Site(domain: "chatgpt.com", home: "https://chatgpt.com", search: nil,
             names: ["ChatGPT", "Chat GPT", "OpenAI ChatGPT"], hosts: ["chatgpt.com", "chat.openai.com"]),
        Site(domain: "gemini.google.com", home: "https://gemini.google.com", search: nil,
             names: ["Gemini", "Google Gemini", "Bard"], hosts: ["gemini.google.com"]),
        Site(domain: "claude.ai", home: "https://claude.ai", search: nil,
             names: ["Claude", "Claude AI", "Anthropic Claude"], hosts: ["claude.ai"]),
        Site(domain: "linkedin.com", home: "https://www.linkedin.com", search: nil,
             names: ["LinkedIn", "Linked In"], hosts: ["linkedin.com"]),
        Site(domain: "imdb.com", home: "https://www.imdb.com", search: "https://www.imdb.com/find/?q=",
             names: ["IMDb"], hosts: ["imdb.com"]),
        Site(domain: "espncricinfo.com", home: "https://www.espncricinfo.com", search: nil,
             names: ["ESPN Cricinfo", "Cricinfo", "ESPN Cricket", "ESPN"], hosts: ["espncricinfo.com"]),
        Site(domain: "speedtest.net", home: "https://www.speedtest.net", search: nil,
             names: ["Speedtest", "Speed Test", "Ookla Speedtest", "Ookla"], hosts: ["speedtest.net"]),
        Site(domain: "steamdb.info", home: "https://steamdb.info", search: nil,
             names: ["SteamDB", "Steam DB"], hosts: ["steamdb.info"]),
        Site(domain: "nexusmods.com", home: "https://www.nexusmods.com", search: nil,
             names: ["Nexus Mods", "NexusMods", "Nexus"], hosts: ["nexusmods.com"]),
        Site(domain: "gitlab.com", home: "https://gitlab.com", search: "https://gitlab.com/search?search=",
             names: ["GitLab", "Git Lab"], hosts: ["gitlab.com"]),
        Site(domain: "stackexchange.com", home: "https://stackexchange.com", search: "https://stackexchange.com/search?q=",
             names: ["Stack Exchange", "StackExchange"], hosts: ["stackexchange.com"]),
        Site(domain: "developer.mozilla.org", home: "https://developer.mozilla.org", search: "https://developer.mozilla.org/en-US/search?q=",
             names: ["MDN", "MDN Web Docs", "Mozilla Developer Network"], hosts: ["developer.mozilla.org"]),
        Site(domain: "npmjs.com", home: "https://www.npmjs.com", search: "https://www.npmjs.com/search?q=",
             names: ["npm", "NPM"], hosts: ["npmjs.com"]),
        Site(domain: "pypi.org", home: "https://pypi.org", search: "https://pypi.org/search/?q=",
             names: ["PyPI", "Python Package Index"], hosts: ["pypi.org"]),
        Site(domain: "hub.docker.com", home: "https://hub.docker.com", search: "https://hub.docker.com/search?q=",
             names: ["Docker Hub", "DockerHub", "Docker"], hosts: ["hub.docker.com"]),
        Site(domain: "leetcode.com", home: "https://leetcode.com", search: "https://leetcode.com/problemset/?search=",
             names: ["LeetCode", "Leet Code"], hosts: ["leetcode.com"]),
        Site(domain: "aws.amazon.com", home: "https://aws.amazon.com", search: nil,
             names: ["AWS", "Amazon Web Services"], hosts: ["aws.amazon.com"]),
        Site(domain: "azure.microsoft.com", home: "https://azure.microsoft.com", search: nil,
             names: ["Azure", "Microsoft Azure"], hosts: ["azure.microsoft.com"]),
        Site(domain: "cloud.google.com", home: "https://cloud.google.com", search: nil,
             names: ["Google Cloud", "Google Cloud Platform", "GCP"], hosts: ["cloud.google.com"]),
        Site(domain: "archive.org", home: "https://archive.org", search: "https://archive.org/search?query=",
             names: ["Internet Archive", "Archive.org", "Wayback Machine"], hosts: ["archive.org", "web.archive.org"]),
        Site(domain: "wolframalpha.com", home: "https://www.wolframalpha.com", search: "https://www.wolframalpha.com/input?i=",
             names: ["Wolfram Alpha", "WolframAlpha", "Wolfram"], hosts: ["wolframalpha.com"]),
        Site(domain: "scholar.google.com", home: "https://scholar.google.com", search: "https://scholar.google.com/scholar?q=",
             names: ["Google Scholar", "Scholar"], hosts: ["scholar.google.com"]),
        Site(domain: "news.google.com", home: "https://news.google.com", search: "https://news.google.com/search?q=",
             names: ["Google News"], hosts: ["news.google.com"]),
        Site(domain: "play.google.com", home: "https://play.google.com", search: "https://play.google.com/store/search?q=",
             names: ["Google Play", "Play Store", "Google Play Store"], hosts: ["play.google.com"]),
        Site(domain: "medium.com", home: "https://medium.com", search: nil,
             names: ["Medium"], hosts: ["medium.com"]),
        Site(domain: "quora.com", home: "https://www.quora.com", search: nil,
             names: ["Quora"], hosts: ["quora.com"]),
        Site(domain: "pinterest.com", home: "https://www.pinterest.com", search: "https://www.pinterest.com/search/pins/?q=",
             names: ["Pinterest"], hosts: ["pinterest.com"]),
        Site(domain: "tiktok.com", home: "https://www.tiktok.com", search: "https://www.tiktok.com/search?q=",
             names: ["TikTok", "Tik Tok"], hosts: ["tiktok.com"]),
        Site(domain: "telegram.org", home: "https://web.telegram.org", search: nil,
             names: ["Telegram Web", "Telegram", "Web Telegram"], hosts: ["web.telegram.org", "telegram.org"]),
        Site(domain: "microsoft.com", home: "https://www.microsoft.com", search: nil,
             names: ["Microsoft"], hosts: ["microsoft.com"]),
        Site(domain: "xbox.com", home: "https://www.xbox.com", search: nil,
             names: ["Xbox"], hosts: ["xbox.com"]),
        Site(domain: "playstation.com", home: "https://www.playstation.com", search: nil,
             names: ["PlayStation"], hosts: ["playstation.com"]),
        Site(domain: "nintendo.com", home: "https://www.nintendo.com", search: nil,
             names: ["Nintendo"], hosts: ["nintendo.com"]),
        Site(domain: "apple.com", home: "https://www.apple.com", search: nil,
             names: ["Apple"], hosts: ["apple.com"]),
        Site(domain: "yahoo.com", home: "https://www.yahoo.com", search: "https://search.yahoo.com/search?p=",
             names: ["Yahoo", "Yahoo Search"], hosts: ["yahoo.com", "search.yahoo.com"]),
        Site(domain: "ebay.com", home: "https://www.ebay.com", search: "https://www.ebay.com/sch/i.html?_nkw=",
             names: ["eBay", "Ebay"], hosts: ["ebay.com"]),
        Site(domain: "etsy.com", home: "https://www.etsy.com", search: "https://www.etsy.com/search?q=",
             names: ["Etsy"], hosts: ["etsy.com"]),
        Site(domain: "walmart.com", home: "https://www.walmart.com", search: "https://www.walmart.com/search?q=",
             names: ["Walmart"], hosts: ["walmart.com"]),
        Site(domain: "target.com", home: "https://www.target.com", search: "https://www.target.com/s?searchTerm=",
             names: ["Target"], hosts: ["target.com"]),
        Site(domain: "aliexpress.com", home: "https://www.aliexpress.com", search: nil,
             names: ["AliExpress", "Ali Express"], hosts: ["aliexpress.com"]),
        Site(domain: "alibaba.com", home: "https://www.alibaba.com", search: nil,
             names: ["Alibaba"], hosts: ["alibaba.com"]),
        Site(domain: "myntra.com", home: "https://www.myntra.com", search: nil,
             names: ["Myntra"], hosts: ["myntra.com"]),
        Site(domain: "bbc.com", home: "https://www.bbc.com", search: "https://www.bbc.co.uk/search?q=",
             names: ["BBC", "BBC News"], hosts: ["bbc.com", "bbc.co.uk"]),
        Site(domain: "cnn.com", home: "https://www.cnn.com", search: "https://www.cnn.com/search?q=",
             names: ["CNN"], hosts: ["cnn.com"]),
        Site(domain: "theguardian.com", home: "https://www.theguardian.com", search: nil,
             names: ["The Guardian", "Guardian"], hosts: ["theguardian.com"]),
        Site(domain: "reuters.com", home: "https://www.reuters.com", search: nil,
             names: ["Reuters"], hosts: ["reuters.com"]),
        Site(domain: "ndtv.com", home: "https://www.ndtv.com", search: nil,
             names: ["NDTV"], hosts: ["ndtv.com"]),
        Site(domain: "timesofindia.indiatimes.com", home: "https://timesofindia.indiatimes.com", search: nil,
             names: ["Times of India", "TOI"], hosts: ["timesofindia.indiatimes.com"]),
        Site(domain: "hindustantimes.com", home: "https://www.hindustantimes.com", search: nil,
             names: ["Hindustan Times"], hosts: ["hindustantimes.com"]),
        Site(domain: "zomato.com", home: "https://www.zomato.com", search: nil,
             names: ["Zomato"], hosts: ["zomato.com"]),
        Site(domain: "swiggy.com", home: "https://www.swiggy.com", search: nil,
             names: ["Swiggy"], hosts: ["swiggy.com"]),
        Site(domain: "irctc.co.in", home: "https://www.irctc.co.in", search: nil,
             names: ["IRCTC"], hosts: ["irctc.co.in"]),
        Site(domain: "makemytrip.com", home: "https://www.makemytrip.com", search: nil,
             names: ["MakeMyTrip", "Make My Trip"], hosts: ["makemytrip.com"]),
        Site(domain: "indeed.com", home: "https://www.indeed.com", search: "https://www.indeed.com/jobs?q=",
             names: ["Indeed"], hosts: ["indeed.com"]),
        Site(domain: "coursera.org", home: "https://www.coursera.org", search: "https://www.coursera.org/search?query=",
             names: ["Coursera"], hosts: ["coursera.org"]),
        Site(domain: "udemy.com", home: "https://www.udemy.com", search: "https://www.udemy.com/courses/search/?q=",
             names: ["Udemy"], hosts: ["udemy.com"]),
        Site(domain: "khanacademy.org", home: "https://www.khanacademy.org", search: "https://www.khanacademy.org/search?page_search_query=",
             names: ["Khan Academy"], hosts: ["khanacademy.org"]),
        Site(domain: "edx.org", home: "https://www.edx.org", search: "https://www.edx.org/search?q=",
             names: ["edX"], hosts: ["edx.org"]),
        Site(domain: "duolingo.com", home: "https://www.duolingo.com", search: nil,
             names: ["Duolingo"], hosts: ["duolingo.com"]),
        Site(domain: "crunchyroll.com", home: "https://www.crunchyroll.com", search: "https://www.crunchyroll.com/search?q=",
             names: ["Crunchyroll"], hosts: ["crunchyroll.com"]),
        Site(domain: "disneyplus.com", home: "https://www.disneyplus.com", search: nil,
             names: ["Disney+", "Disney Plus", "DisneyPlus"], hosts: ["disneyplus.com"]),
        Site(domain: "soundcloud.com", home: "https://soundcloud.com", search: "https://soundcloud.com/search?q=",
             names: ["SoundCloud", "Sound Cloud"], hosts: ["soundcloud.com"]),
        Site(domain: "vimeo.com", home: "https://vimeo.com", search: "https://vimeo.com/search?q=",
             names: ["Vimeo"], hosts: ["vimeo.com"]),
        Site(domain: "rottentomatoes.com", home: "https://www.rottentomatoes.com", search: "https://www.rottentomatoes.com/search?search=",
             names: ["Rotten Tomatoes"], hosts: ["rottentomatoes.com"]),
        Site(domain: "audible.com", home: "https://www.audible.com", search: "https://www.audible.com/search?keywords=",
             names: ["Audible"], hosts: ["audible.com"]),
        Site(domain: "roblox.com", home: "https://www.roblox.com", search: nil,
             names: ["Roblox"], hosts: ["roblox.com"]),
        Site(domain: "gog.com", home: "https://www.gog.com", search: "https://www.gog.com/en/games?query=",
             names: ["GOG", "GOG.com", "Good Old Games"], hosts: ["gog.com"]),
        Site(domain: "nvidia.com", home: "https://www.nvidia.com", search: nil,
             names: ["Nvidia", "NVIDIA"], hosts: ["nvidia.com"]),
        Site(domain: "samsung.com", home: "https://www.samsung.com", search: nil,
             names: ["Samsung"], hosts: ["samsung.com"]),
        Site(domain: "sony.com", home: "https://www.sony.com", search: nil,
             names: ["Sony"], hosts: ["sony.com"]),
        Site(domain: "booking.com", home: "https://www.booking.com", search: nil,
             names: ["Booking.com", "Booking"], hosts: ["booking.com"]),
        Site(domain: "airbnb.com", home: "https://www.airbnb.com", search: nil,
             names: ["Airbnb"], hosts: ["airbnb.com"]),
        Site(domain: "paypal.com", home: "https://www.paypal.com", search: nil,
             names: ["PayPal"], hosts: ["paypal.com"]),
    ]

    static let byName: [String: Site] = {
        var map: [String: Site] = [:]
        for site in sites {
            for name in site.names {
                let form = normalized(name)
                guard !form.isEmpty else { continue }
                for key in [form.folded, form.compact] where !key.isEmpty { if map[key] == nil { map[key] = site } }
            }
        }
        return map
    }()

    static let byHost: [String: Site] = {
        var map: [String: Site] = [:]
        for site in sites {
            for host in site.hosts {
                let key = host.lowercased()
                if map[key] == nil { map[key] = site }
            }
        }
        return map
    }()

    static func siteByName(_ text: String) -> Site? {
        let form = normalized(text)
        guard !form.isEmpty else { return nil }
        return byName[form.folded] ?? byName[form.compact]
    }

    static func result(for site: Site, search: String?) -> Found? {
        guard let search else { return within(site.home).map { .address($0) } }
        if let template = site.search { return within(template + percentEncode(search)).map { .address($0) } }
        return siteSearch(site.domain, search)
    }

    /// A web search limited to one site, for a site with no search of its own or no listed site at all.
    static func siteSearch(_ host: String, _ words: String) -> Found? {
        within("https://www.google.com/search?q=" + percentEncode("site:\(stripWWW(host)) \(words)")).map { .search($0) }
    }

    /// A web search for a spoken name that is not on the list, with its words when there are any.
    static func webSearch(_ name: String, search: String?) -> Found? {
        let query = if let search { "\(name) \(search)" } else { name }
        return within("https://www.google.com/search?q=" + percentEncode(query)).map { .search($0) }
    }

    static func within(_ url: String) -> String? {
        url.count <= 500 ? url : nil
    }

    /// Only letters, digits and -._~ stay; everything else is UTF-8 bytes percent-encoded.
    static func percentEncode(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func expandDots(_ text: String) -> String {
        guard !text.contains("://") else { return text }
        return text.replacingOccurrences(of: #"(?i)\s+dot\s+"#, with: ".", options: .regularExpression)
    }

    static func schemeOf(_ text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let prefix = String(text[..<colon])
        guard let first = prefix.first, first.isASCII, first.isLetter else { return nil }
        guard prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }) else { return nil }
        if prefix.contains(".") { return nil }
        return prefix.lowercased()
    }

    struct Parsed {
        let url: String
        let host: String
        let isBare: Bool
    }

    static func parseHTTPS(_ text: String) -> Parsed? {
        guard let range = text.range(of: "://") else { return nil }
        let after = text[range.upperBound...]
        let end = after.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? after.endIndex
        let authority = String(after[..<end])
        guard !authority.isEmpty, !authority.contains("@") else { return nil }
        guard let components = URLComponents(string: text) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard components.user == nil, components.password == nil else { return nil }
        guard let rawHost = components.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased()
        guard validHost(host) else { return nil }
        var out = components
        out.scheme = "https"
        out.host = host
        guard let url = out.string, url.count <= 500 else { return nil }
        let path = components.percentEncodedPath
        let bare = (path.isEmpty || path == "/") && components.percentEncodedQuery == nil && components.percentEncodedFragment == nil
        return Parsed(url: url, host: host, isBare: bare)
    }

    static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, host.contains(".") else { return false }
        if host.contains("xn--") || host == "localhost" || host.hasSuffix(".localhost") { return false }
        // Names used only inside a home or office network.
        for suffix in [".local", ".internal", ".lan", ".home", ".home.arpa", ".arpa", ".intranet"] where host == String(suffix.dropFirst()) || host.hasSuffix(suffix) {
            return false
        }
        if host.contains(":") || host.contains("[") || host.contains("]") || host.contains("%") { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            guard label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
            if label.first == "-" || label.last == "-" { return false }
        }
        if let last = labels.last, last.allSatisfy({ $0.isNumber }) { return false }
        return true
    }

    static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
