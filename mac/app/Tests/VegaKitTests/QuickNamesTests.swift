import Foundation
import Testing
@testable import VegaKit

private let office = HelperLists(
    apps: ["Google Chrome", "Notepad", "Café", "Steam™", "Battle.net"],
    games: ["Call of Duty: Warzone", "Counter-Strike 2"],
    windows: [],
    folders: []
)

// MARK: Names on the PC

@Test func programFoldsCaseAccentsPunctuationAndJoinedWords() {
    #expect(QuickNames.program("chrome", in: office) == .one(Command(act: "open_app", name: "Google Chrome")))
    #expect(QuickNames.program("note pad", in: office) == .one(Command(act: "open_app", name: "Notepad")))
    #expect(QuickNames.program("Notepad app", in: office) == .one(Command(act: "open_app", name: "Notepad")))
    #expect(QuickNames.program("cafe", in: office) == .one(Command(act: "open_app", name: "Café")))
    #expect(QuickNames.program("steam", in: office) == .one(Command(act: "open_app", name: "Steam™")))
    #expect(QuickNames.program("battle net", in: office) == .one(Command(act: "open_app", name: "Battle.net")))
}

@Test func programMatchesWholeWordsAndJoinedNames() {
    #expect(QuickNames.program("warzone", in: office) == .one(Command(act: "open_game", name: "Call of Duty: Warzone")))
    #expect(QuickNames.program("counter strike 2", in: office) == .one(Command(act: "open_game", name: "Counter-Strike 2")))
    #expect(QuickNames.program("counterstrike 2", in: office) == .one(Command(act: "open_game", name: "Counter-Strike 2")))
    #expect(QuickNames.program("duty", in: office) == .one(Command(act: "open_game", name: "Call of Duty: Warzone")))
}

@Test func programDigitsMustMatchExactly() {
    let lists = HelperLists(games: ["Call of Duty: Modern Warfare 2", "Call of Duty: Modern Warfare 3"])
    #expect(QuickNames.program("modern warfare 3", in: lists) == .one(Command(act: "open_game", name: "Call of Duty: Modern Warfare 3")))
    #expect(QuickNames.program("modern warfare 4", in: lists) == .none)
    #expect(QuickNames.program("modern warfare", in: lists) == .several(["Call of Duty: Modern Warfare 2", "Call of Duty: Modern Warfare 3"]))
}

@Test func programTypoNeedsOneFittingEntryAndEnoughLetters() {
    let lists = HelperLists(apps: ["Notepad", "Calculator", "Word"])
    #expect(QuickNames.program("notepaf", in: lists) == .one(Command(act: "open_app", name: "Notepad")))
    #expect(QuickNames.program("calculater", in: lists) == .one(Command(act: "open_app", name: "Calculator")))
    #expect(QuickNames.program("worf", in: lists) == .none)
    let close = HelperLists(apps: ["Telegram", "Telegrab"])
    #expect(QuickNames.program("telegraf", in: close) == .none)
}

@Test func programSeveralIsCappedAndExactWins() {
    let lists = HelperLists(
        apps: ["Chrome", "Google Chrome"],
        games: [
            "Grand Theft Auto V", "Grand Theft Auto: San Andreas", "Grand Theft Auto IV",
            "Grand Theft Auto III", "Grand Theft Auto: Vice City", "Grand Theft Auto: Chinatown Wars",
        ]
    )
    #expect(QuickNames.program("chrome", in: lists) == .one(Command(act: "open_app", name: "Chrome")))
    #expect(QuickNames.program("gta", in: lists) == .several([
        "Grand Theft Auto V", "Grand Theft Auto: San Andreas", "Grand Theft Auto IV",
        "Grand Theft Auto III", "Grand Theft Auto: Vice City",
    ]))
}

@Test func programPrefersTheGameWhenAppAndGameShareAName() {
    let lists = HelperLists(apps: ["Anker Launcher", "Steam", "Steam", "Valorant"], games: ["Anker Launcher", "Valorant"])
    #expect(QuickNames.program("anker", in: lists) == .one(Command(act: "open_game", name: "Anker Launcher")))
    #expect(QuickNames.program("valoran", in: lists) == .one(Command(act: "open_game", name: "Valorant")))
    #expect(QuickNames.program("steam", in: lists) == .one(Command(act: "open_app", name: "Steam")))
}

@Test func programShortNamesWorkOnlyWhenTheEntryIsListed() {
    let lists = HelperLists(
        apps: ["Visual Studio Code", "Adobe Photoshop 2024", "Microsoft Word", "Microsoft Excel", "Microsoft PowerPoint", "File Explorer", "Settings", "Calculator", "Paint", "Task Manager"],
        games: ["Counter-Strike 2", "Grand Theft Auto V", "Call of Duty: Warzone"]
    )
    #expect(QuickNames.program("vs code", in: lists) == .one(Command(act: "open_app", name: "Visual Studio Code")))
    #expect(QuickNames.program("ps", in: lists) == .one(Command(act: "open_app", name: "Adobe Photoshop 2024")))
    #expect(QuickNames.program("photoshop", in: lists) == .one(Command(act: "open_app", name: "Adobe Photoshop 2024")))
    #expect(QuickNames.program("cod", in: lists) == .one(Command(act: "open_game", name: "Call of Duty: Warzone")))
    #expect(QuickNames.program("gta", in: lists) == .one(Command(act: "open_game", name: "Grand Theft Auto V")))
    #expect(QuickNames.program("csgo", in: lists) == .one(Command(act: "open_game", name: "Counter-Strike 2")))
    #expect(QuickNames.program("cs2", in: lists) == .one(Command(act: "open_game", name: "Counter-Strike 2")))
    #expect(QuickNames.program("word", in: lists) == .one(Command(act: "open_app", name: "Microsoft Word")))
    #expect(QuickNames.program("excel", in: lists) == .one(Command(act: "open_app", name: "Microsoft Excel")))
    #expect(QuickNames.program("powerpoint", in: lists) == .one(Command(act: "open_app", name: "Microsoft PowerPoint")))
    #expect(QuickNames.program("explorer", in: lists) == .one(Command(act: "open_app", name: "File Explorer")))
    #expect(QuickNames.program("files", in: lists) == .one(Command(act: "open_app", name: "File Explorer")))
    #expect(QuickNames.program("settings", in: lists) == .one(Command(act: "open_app", name: "Settings")))
    #expect(QuickNames.program("calculator", in: lists) == .one(Command(act: "open_app", name: "Calculator")))
    #expect(QuickNames.program("paint", in: lists) == .one(Command(act: "open_app", name: "Paint")))
    #expect(QuickNames.program("task manager", in: lists) == .one(Command(act: "open_app", name: "Task Manager")))

    let bare = HelperLists(apps: ["Notepad"])
    #expect(QuickNames.program("vs code", in: bare) == .none)
    let literal = HelperLists(apps: ["VS Code"])
    #expect(QuickNames.program("vs code", in: literal) == .one(Command(act: "open_app", name: "VS Code")))
    #expect(QuickNames.program("gta", in: bare) == .none)
    #expect(QuickNames.program("cod", in: bare) == .none)
}

@Test func programSkipsJunkEntriesUnlessNamed() {
    let lists = HelperLists(apps: ["Uninstall Steam", "Steam Help", "Steam Readme", "Steam Website"])
    #expect(QuickNames.program("steam", in: lists) == .none)
    #expect(QuickNames.program("uninstall steam", in: lists) == .one(Command(act: "open_app", name: "Uninstall Steam")))
    #expect(QuickNames.program("steam help", in: lists) == .one(Command(act: "open_app", name: "Steam Help")))
}

@Test func folderMatchesNamesAndTrailingFolder() {
    let lists = HelperLists(folders: ["Downloads", "Documents", "File Explorer"])
    #expect(QuickNames.folder("downloads", in: lists) == .one(Command(act: "open_folder", name: "Downloads")))
    #expect(QuickNames.folder("download", in: lists) == .one(Command(act: "open_folder", name: "Downloads")))
    #expect(QuickNames.folder("downloads folder", in: lists) == .one(Command(act: "open_folder", name: "Downloads")))
    #expect(QuickNames.folder("documents", in: lists) == .one(Command(act: "open_folder", name: "Documents")))
    #expect(QuickNames.folder("files", in: lists) == .one(Command(act: "open_folder", name: "File Explorer")))
    #expect(QuickNames.folder("somewhere", in: lists) == .none)
}

@Test func windowPrefersTheProgramAtTheEndThenAnyTitlePart() {
    let lists = HelperLists(windows: [
        "Untitled - Notepad",
        "lofi - YouTube - Google Chrome",
        "project - Visual Studio Code",
    ])
    #expect(QuickNames.window("notepad", in: lists) == .one("Untitled - Notepad"))
    #expect(QuickNames.window("untitled", in: lists) == .one("Untitled - Notepad"))
    #expect(QuickNames.window("chrome", in: lists) == .one("lofi - YouTube - Google Chrome"))
    #expect(QuickNames.window("youtube", in: lists) == .one("lofi - YouTube - Google Chrome"))
    #expect(QuickNames.window("lofi", in: lists) == .one("lofi - YouTube - Google Chrome"))
    #expect(QuickNames.window("vs code", in: lists) == .one("project - Visual Studio Code"))
    #expect(QuickNames.window("calculator", in: lists) == .none)

    let two = HelperLists(windows: ["a.txt - Notepad", "b.txt - Notepad"])
    #expect(QuickNames.window("notepad", in: two) == .several(["a.txt - Notepad", "b.txt - Notepad"]))
}

// MARK: Addresses

@Test func addressFindsSitesByNameAndSearchesThem() {
    #expect(QuickNames.address("YouTube", search: "lofi hip hop") == "https://www.youtube.com/results?search_query=lofi%20hip%20hop")
    #expect(QuickNames.address("Google", search: "swift 6") == "https://www.google.com/search?q=swift%206")
    #expect(QuickNames.address("Wikipedia", search: "MacBook") == "https://en.wikipedia.org/w/index.php?search=MacBook")
    #expect(QuickNames.address("Amazon", search: "keyboard") == "https://www.amazon.in/s?k=keyboard")
    #expect(QuickNames.address("GitHub", search: "swift concurrency") == "https://github.com/search?q=swift%20concurrency")
    #expect(QuickNames.address("Spotify", search: "lofi beats") == "https://open.spotify.com/search/lofi%20beats")
}

@Test func addressFindsHomesAndKnownDomains() {
    #expect(QuickNames.address("YouTube", search: nil) == "https://www.youtube.com")
    #expect(QuickNames.address("YouTube Music", search: nil) == "https://music.youtube.com")
    #expect(QuickNames.address("YouTube Music", search: "lofi") == "https://music.youtube.com/search?q=lofi")
    #expect(QuickNames.address("Twitter", search: nil) == "https://x.com")
    #expect(QuickNames.address("Claude", search: nil) == "https://claude.ai")
    #expect(QuickNames.address("Battle.net shop", search: nil) == "https://shop.battle.net")
    #expect(QuickNames.address("youtube.com", search: nil) == "https://www.youtube.com")
    #expect(QuickNames.address("music.youtube.com", search: nil) == "https://music.youtube.com")
    #expect(QuickNames.address("gmail.com", search: nil) == "https://mail.google.com")
    #expect(QuickNames.address("github.com", search: "swift") == "https://github.com/search?q=swift")
    #expect(QuickNames.address("amazon.in", search: nil) == "https://www.amazon.in")
    #expect(QuickNames.address("youtube.com/watch?v=abc", search: nil) == "https://youtube.com/watch?v=abc")
}

@Test func addressAcceptsTypedAddressesAndDotWords() {
    #expect(QuickNames.address("example dot com", search: nil) == "https://example.com")
    #expect(QuickNames.address("http://example.com", search: nil) == "https://example.com")
    #expect(QuickNames.address("HTTPS://Example.COM/Path?x=1#top", search: nil) == "https://example.com/Path?x=1#top")
    #expect(QuickNames.address("example.com/a/b", search: nil) == "https://example.com/a/b")
    #expect(QuickNames.address("unknownsite.com", search: nil) == "https://unknownsite.com")
    #expect(QuickNames.address("youtube dot com", search: "lofi") == "https://www.youtube.com/results?search_query=lofi")
    #expect(QuickNames.address("youtube.com", search: "lofi") == "https://www.youtube.com/results?search_query=lofi")
}

@Test func addressRefusesUnsafeOrBrokenInput() {
    let bad = [
        "javascript:alert(1)", "file:///etc/passwd", "data:text/html,hi", "ms-settings:display",
        "ftp://example.com", "other://example.com", "https://user:pass@example.com", "user@example.com",
        "http://127.0.0.1", "http://192.168.1.1", "http://[::1]", "http://localhost", "localhost",
        "intranet", "exa mple.com", "http://exa mple.com", "https://xn--80ak6aa92e.com",
        "exa\tmple.com", String(repeating: "a", count: 500) + ".com",
        "printer.local", "http://printer.local", "nas.internal", "router.lan", "user@example",
        "LOCALHOST", "Intranet", "localhost/admin", "intranet/secret", "user@host",
    ]
    for site in bad { #expect(QuickNames.address(site, search: nil) == nil, "\(site)") }
    #expect(QuickNames.address("", search: "cats") == nil)
    // A user name is fine in a path, only not in the host.
    #expect(QuickNames.address("https://example.com/@handle", search: nil) == "https://example.com/@handle")
}

@Test func addressEncodesSearchStrictly() {
    #expect(QuickNames.address("YouTube", search: "a b+c/d?e=f&g%h") == "https://www.youtube.com/results?search_query=a%20b%2Bc%2Fd%3Fe%3Df%26g%25h")
    #expect(QuickNames.address("YouTube", search: "café 😀") == "https://www.youtube.com/results?search_query=caf%C3%A9%20%F0%9F%98%80")
    let hindi = QuickNames.address("Google", search: "नमस्ते")
    #expect(hindi == "https://www.google.com/search?q=%E0%A4%A8%E0%A4%AE%E0%A4%B8%E0%A5%8D%E0%A4%A4%E0%A5%87")
}

@Test func addressFallsBackToGoogleSiteSearchAndHonoursLimits() {
    #expect(QuickNames.address("Gmail", search: "login help") == "https://www.google.com/search?q=site%3Agmail.com%20login%20help")
    #expect(QuickNames.address("ChatGPT", search: "prompts") == "https://www.google.com/search?q=site%3Achatgpt.com%20prompts")
    #expect(QuickNames.address("ChatGPT", search: nil) == "https://chatgpt.com")
    #expect(QuickNames.address("YouTube", search: "   ") == "https://www.youtube.com")
    #expect(QuickNames.address("YouTube", search: String(repeating: "a", count: 600)) == nil)
}

// MARK: Unknown names and search on unlisted sites

@Test func siteSaysWhetherItFoundAnAddressOrASearch() {
    // Listed sites, their own search pages, and real addresses are addresses.
    #expect(QuickNames.site("YouTube", search: nil) == .address("https://www.youtube.com"))
    #expect(QuickNames.site("YouTube", search: "lofi") == .address("https://www.youtube.com/results?search_query=lofi"))
    #expect(QuickNames.site("GitHub", search: "swift") == .address("https://github.com/search?q=swift"))
    #expect(QuickNames.site("example.com", search: nil) == .address("https://example.com"))
    #expect(QuickNames.site("http://example.com/a", search: nil) == .address("https://example.com/a"))
    // A listed site without a search of its own falls back to a site-limited web search.
    #expect(QuickNames.site("Gmail", search: "login help") == .search("https://www.google.com/search?q=site%3Agmail.com%20login%20help"))
}

@Test func unknownSpokenNamesBecomeAWebSearchNeverAGuessedDomain() {
    #expect(QuickNames.site("HackerRank", search: nil) == .search("https://www.google.com/search?q=HackerRank"))
    #expect(QuickNames.address("HackerRank", search: nil) == "https://www.google.com/search?q=HackerRank")
    #expect(QuickNames.site("The Verge", search: nil) == .search("https://www.google.com/search?q=The%20Verge"))
    #expect(QuickNames.site("The Verge", search: "best phones") == .search("https://www.google.com/search?q=The%20Verge%20best%20phones"))
    #expect(QuickNames.address("some shop", search: nil) == "https://www.google.com/search?q=some%20shop")
    #expect(QuickNames.address("some shop", search: "cats") == "https://www.google.com/search?q=some%20shop%20cats")
    #expect(QuickNames.address("Café & Bar", search: nil) == "https://www.google.com/search?q=Caf%C3%A9%20%26%20Bar")
    #expect(QuickNames.address("HackerRank", search: String(repeating: "a", count: 600)) == nil)
    // Never http, even for a search.
    #expect(QuickNames.address("Nowhere Place", search: nil)?.hasPrefix("https://") == true)
}

@Test func searchInsideAnUnlistedAddressIsLimitedToThatSite() {
    #expect(QuickNames.site("example.com", search: "shoes") == .search("https://www.google.com/search?q=site%3Aexample.com%20shoes"))
    #expect(QuickNames.address("example.com", search: "shoes") == "https://www.google.com/search?q=site%3Aexample.com%20shoes")
    #expect(QuickNames.site("https://www.example.com/path?x=1", search: "shoes") == .search("https://www.google.com/search?q=site%3Aexample.com%20shoes"))
    #expect(QuickNames.address("http://example.com", search: "red shoes") == "https://www.google.com/search?q=site%3Aexample.com%20red%20shoes")
    // A listed domain still uses its own search.
    #expect(QuickNames.site("github.com", search: "issues") == .address("https://github.com/search?q=issues"))
}

@Test func newlyListedSitesOpenTheirHomesAndSearches() {
    let homes: [(String, String)] = [
        ("GitLab", "https://gitlab.com"), ("Stack Exchange", "https://stackexchange.com"),
        ("MDN", "https://developer.mozilla.org"), ("npm", "https://www.npmjs.com"),
        ("PyPI", "https://pypi.org"), ("Docker Hub", "https://hub.docker.com"),
        ("LeetCode", "https://leetcode.com"), ("AWS", "https://aws.amazon.com"),
        ("Azure", "https://azure.microsoft.com"), ("Google Cloud", "https://cloud.google.com"),
        ("Internet Archive", "https://archive.org"), ("Wolfram Alpha", "https://www.wolframalpha.com"),
        ("Google Scholar", "https://scholar.google.com"), ("Google News", "https://news.google.com"),
        ("Google Play", "https://play.google.com"), ("Medium", "https://medium.com"),
        ("Quora", "https://www.quora.com"), ("Pinterest", "https://www.pinterest.com"),
        ("TikTok", "https://www.tiktok.com"), ("Telegram", "https://web.telegram.org"),
        ("Microsoft", "https://www.microsoft.com"), ("Xbox", "https://www.xbox.com"),
        ("PlayStation", "https://www.playstation.com"), ("Nintendo", "https://www.nintendo.com"),
        ("Apple", "https://www.apple.com"), ("Yahoo", "https://www.yahoo.com"),
        ("eBay", "https://www.ebay.com"), ("Etsy", "https://www.etsy.com"),
        ("Walmart", "https://www.walmart.com"), ("Target", "https://www.target.com"),
        ("AliExpress", "https://www.aliexpress.com"), ("Alibaba", "https://www.alibaba.com"),
        ("Myntra", "https://www.myntra.com"), ("BBC", "https://www.bbc.com"),
        ("CNN", "https://www.cnn.com"), ("The Guardian", "https://www.theguardian.com"),
        ("Reuters", "https://www.reuters.com"), ("NDTV", "https://www.ndtv.com"),
        ("Times of India", "https://timesofindia.indiatimes.com"), ("Hindustan Times", "https://www.hindustantimes.com"),
        ("Zomato", "https://www.zomato.com"), ("Swiggy", "https://www.swiggy.com"),
        ("IRCTC", "https://www.irctc.co.in"), ("MakeMyTrip", "https://www.makemytrip.com"),
        ("Indeed", "https://www.indeed.com"), ("Coursera", "https://www.coursera.org"),
        ("Udemy", "https://www.udemy.com"), ("Khan Academy", "https://www.khanacademy.org"),
        ("edX", "https://www.edx.org"), ("Duolingo", "https://www.duolingo.com"),
        ("Crunchyroll", "https://www.crunchyroll.com"), ("Disney+", "https://www.disneyplus.com"),
        ("SoundCloud", "https://soundcloud.com"), ("Vimeo", "https://vimeo.com"),
        ("Rotten Tomatoes", "https://www.rottentomatoes.com"), ("Audible", "https://www.audible.com"),
        ("Roblox", "https://www.roblox.com"), ("GOG", "https://www.gog.com"),
        ("Nvidia", "https://www.nvidia.com"), ("Samsung", "https://www.samsung.com"),
        ("Sony", "https://www.sony.com"), ("Booking.com", "https://www.booking.com"),
        ("Airbnb", "https://www.airbnb.com"), ("PayPal", "https://www.paypal.com"),
    ]
    for (name, home) in homes {
        #expect(QuickNames.site(name, search: nil) == .address(home), "\(name)")
        #expect(home.hasPrefix("https://"), "\(name)")
    }
    let searches: [(String, String, String)] = [
        ("GitLab", "merge requests", "https://gitlab.com/search?search=merge%20requests"),
        ("Stack Exchange", "swift", "https://stackexchange.com/search?q=swift"),
        ("MDN", "fetch", "https://developer.mozilla.org/en-US/search?q=fetch"),
        ("npm", "zod", "https://www.npmjs.com/search?q=zod"),
        ("PyPI", "requests", "https://pypi.org/search/?q=requests"),
        ("Docker Hub", "nginx", "https://hub.docker.com/search?q=nginx"),
        ("LeetCode", "two sum", "https://leetcode.com/problemset/?search=two%20sum"),
        ("Internet Archive", "matrix", "https://archive.org/search?query=matrix"),
        ("Wolfram Alpha", "2+2", "https://www.wolframalpha.com/input?i=2%2B2"),
        ("Google Scholar", "swift concurrency", "https://scholar.google.com/scholar?q=swift%20concurrency"),
        ("Google News", "world", "https://news.google.com/search?q=world"),
        ("Google Play", "chess", "https://play.google.com/store/search?q=chess"),
        ("Pinterest", "cats", "https://www.pinterest.com/search/pins/?q=cats"),
        ("TikTok", "cats", "https://www.tiktok.com/search?q=cats"),
        ("Yahoo", "weather", "https://search.yahoo.com/search?p=weather"),
        ("eBay", "lamp", "https://www.ebay.com/sch/i.html?_nkw=lamp"),
        ("Etsy", "mug", "https://www.etsy.com/search?q=mug"),
        ("Walmart", "tv", "https://www.walmart.com/search?q=tv"),
        ("Target", "headphones", "https://www.target.com/s?searchTerm=headphones"),
        ("BBC", "weather", "https://www.bbc.co.uk/search?q=weather"),
        ("CNN", "weather", "https://www.cnn.com/search?q=weather"),
        ("Indeed", "developer", "https://www.indeed.com/jobs?q=developer"),
        ("Coursera", "python", "https://www.coursera.org/search?query=python"),
        ("Udemy", "python", "https://www.udemy.com/courses/search/?q=python"),
        ("Khan Academy", "algebra", "https://www.khanacademy.org/search?page_search_query=algebra"),
        ("edX", "python", "https://www.edx.org/search?q=python"),
        ("Crunchyroll", "naruto", "https://www.crunchyroll.com/search?q=naruto"),
        ("SoundCloud", "lofi", "https://soundcloud.com/search?q=lofi"),
        ("Vimeo", "film", "https://vimeo.com/search?q=film"),
        ("Rotten Tomatoes", "matrix", "https://www.rottentomatoes.com/search?search=matrix"),
        ("Audible", "harry", "https://www.audible.com/search?keywords=harry"),
        ("GOG", "witcher", "https://www.gog.com/en/games?query=witcher"),
    ]
    for (name, words, address) in searches {
        #expect(QuickNames.site(name, search: words) == .address(address), "\(name)")
    }
    // Hosts of new sites resolve too, and the removed site is no longer listed by name.
    #expect(QuickNames.address("gitlab.com", search: nil) == "https://gitlab.com")
    #expect(QuickNames.address("www.bbc.com", search: nil) == "https://www.bbc.com")
    #expect(QuickNames.address("bbc.co.uk", search: nil) == "https://www.bbc.com")
    #expect(QuickNames.site("Ankergames", search: nil) == .search("https://www.google.com/search?q=Ankergames"))
    #expect(QuickNames.site("Anker Games", search: nil) == .search("https://www.google.com/search?q=Anker%20Games"))
}
