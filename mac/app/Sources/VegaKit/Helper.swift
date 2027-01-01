import Foundation
import Security

/// One thing the helper on the PC can do, as the model asked for it.
public struct Command: Sendable, Equatable {
    /// The acts the helper knows. Kept here so reading, rules and the guard agree.
    public static let acts = ["open_app", "open_game", "show_window", "open_folder", "list_folder", "open_setting", "open_web", "set_volume", "mute", "dark_mode", "place_window"]
    /// Where place_window can put a window.
    public static let places = ["left", "right", "top_left", "top_right", "bottom_left", "bottom_right", "full", "normal", "minimize"]
    public let act: String
    public let name: String?
    public let page: String?
    public let url: String?
    public let percent: Int?
    public let on: Bool?
    public let place: String?
    public let folder: String?
    public let to: String?
    /// The file's identity as find_file gave it, for a change that must hit the same file.
    public let id: String?
    /// What the Recycle Bin held when the owner was asked.
    public let items: Int?
    public let bytes: Int?
    /// What the helper last saw in the Recycle Bin, sent back so it can refuse a different bin.
    public let snapshot: String?

    public init(act: String, name: String? = nil, page: String? = nil, url: String? = nil, percent: Int? = nil, on: Bool? = nil, place: String? = nil, folder: String? = nil, to: String? = nil,
                id: String? = nil, items: Int? = nil, bytes: Int? = nil, snapshot: String? = nil) {
        self.act = act; self.name = name; self.page = page; self.url = url; self.percent = percent; self.on = on; self.place = place
        self.folder = folder; self.to = to; self.id = id; self.items = items; self.bytes = bytes; self.snapshot = snapshot
    }

    /// nil when "do" is not a helper act. Throws in words the model can act on.
    public static func read(_ raw: [String: Any]) throws -> Command? {
        func text(_ key: String) -> String? {
            guard let words = (raw[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return nil }
            return words
        }
        guard let act = (text("do") ?? text("act"))?.lowercased(), acts.contains(act) else { return nil }
        func needed(_ key: String) throws -> String {
            guard let value = text(key) else { throw PilotError.brain("Add \"\(key)\" to \"\(act)\", for example {\"do\":\"\(act)\",\"\(key)\":\"...\"}.") }
            return value
        }
        switch act {
        case "open_app", "open_game", "show_window", "open_folder", "list_folder":
            return Command(act: act, name: try needed("name"))
        case "place_window":
            let place = try needed("where").lowercased().replacingOccurrences(of: " ", with: "_")
            guard places.contains(place) else { throw PilotError.brain("\"where\" must be one of: \(places.joined(separator: ", ")).") }
            // Without a name it is the window in front.
            return Command(act: act, name: text("name"), place: place)
        case "open_setting":
            return Command(act: act, page: SettingsPage.name(try needed("page")))
        case "open_web":
            return Command(act: act, url: try needed("url"))
        case "set_volume":
            guard let number = (raw["percent"] as? NSNumber)?.doubleValue ?? (raw["percent"] as? String).flatMap(Double.init), number.isFinite else {
                throw PilotError.brain("\"set_volume\" needs \"percent\" from 0 to 100, like 30.")
            }
            guard let percent = Int(exactly: number), (0...100).contains(percent) else {
                throw PilotError.brain("\"percent\" must be a whole number from 0 to 100, like 30.")
            }
            return Command(act: act, percent: percent)
        case "mute", "dark_mode":
            let value: Bool
            if let flag = raw["on"] as? Bool { value = flag }
            else if let words = text("on")?.lowercased(), ["true", "on", "yes"].contains(words) { value = true }
            else if let words = text("on")?.lowercased(), ["false", "off", "no"].contains(words) { value = false }
            else { throw PilotError.brain("\"\(act)\" needs \"on\" as true or false.") }
            return Command(act: act, on: value)
        default:
            return nil
        }
    }

    public var json: [String: Any] {
        var body: [String: Any] = ["act": act]
        if let name { body["name"] = name }
        if let page { body["page"] = page }
        if let url { body["url"] = url }
        if let percent { body["percent"] = percent }
        if let on { body["on"] = on }
        if let place { body["where"] = place }
        if let folder { body["folder"] = folder }
        if let to { body["to"] = to }
        if let id { body["id"] = id }
        if let items { body["items"] = items }
        if let bytes { body["bytes"] = bytes }
        if let snapshot { body["snapshot"] = snapshot }
        return body
    }
    public var body: Data { (try? JSONSerialization.data(withJSONObject: json)) ?? Data() }

    /// For the model's memory, like `open_app "Steam"`.
    public var text: String {
        if let place { return "\(act) \(name.map { "\"\($0)\" " } ?? "")\(place)" }
        var parts = [act]
        if let name { parts.append("\"\(name)\"") }
        if let folder { parts.append("in \"\(folder)\"") }
        if let to { parts.append("to \"\(to)\"") }
        if let page { parts.append("\"\(page)\"") }
        if let url { parts.append("\"\(url)\"") }
        if let percent { parts.append("\(percent)") }
        if let on { parts.append("\(on)") }
        return parts.joined(separator: " ")
    }
}

/// The pages of Windows Settings, as Microsoft lists them under "Launch Windows Settings" (learn.microsoft.com, read on 2026-12-25).
/// For a page it does not have, Windows opens Settings somewhere else and reports no error, so wrong names are caught here.
public enum SettingsPage {
    private static func names(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Listed without a limit to one Windows. Some need certain hardware or a later update.
    /// Left out: the six that Microsoft marks as gone since Windows 10, version 1809.
    static let listed = names("""
    about activation apps-volume appsfeatures appsfeatures-app appsforwebsites assignedaccess autoplay batterysaver batterysaver-settings
    batterysaver-usagedetails bluetooth clipboard colors connecteddevices controlcenter crossdevice dateandtime defaultapps delivery-optimization
    delivery-optimization-activity delivery-optimization-advanced developers deviceencryption devices-touch devices-touchpad devicestyping-hwkbtextsuggestions
    deviceusage disksandvolumes display display-advancedgraphics display-advancedgraphics-default easeofaccess-audio easeofaccess-closedcaptioning
    easeofaccess-colorfilter easeofaccess-colorfilter-adaptivecolorlink easeofaccess-colorfilter-bluelightlink easeofaccess-cursor easeofaccess-display
    easeofaccess-eyecontrol easeofaccess-highcontrast easeofaccess-keyboard easeofaccess-magnifier easeofaccess-mouse easeofaccess-mousepointer
    easeofaccess-narrator easeofaccess-narrator-isautostartenabled easeofaccess-speechrecognition easeofaccess-visualeffects emailandaccounts extras
    family-group findmydevice fonts gaming-fullscreen gaming-gamebar gaming-gamedvr gaming-gamemode holographic-audio holographic-headset holographic-management
    holographic-startupandesktop keyboard keyboard-advanced lockscreen maps maps-downloadmaps mobile-devices mobile-devices-addphone
    mobile-devices-addphone-direct mousetouchpad multitasking multitasking-sgupdate network-advancedsettings network-airplanemode network-cellular
    network-dialup network-directaccess network-ethernet network-mobilehotspot network-proxy network-status network-vpn network-wifi network-wifisettings
    nightlight notifications optionalfeatures otherusers pen pen-button personalization personalization-background personalization-colors
    personalization-lighting personalization-start personalization-start-places personalization-textinput personalization-textinput-copilot-hardwarekey
    personalization-touchkeyboard powersleep printers privacy privacy-accountinfo privacy-activityhistory privacy-appdiagnostics privacy-automaticfiledownloads
    privacy-backgroundspatialperception privacy-broadfilesystemaccess privacy-calendar privacy-callhistory privacy-contacts privacy-customdevices
    privacy-documents privacy-downloadsfolder privacy-email privacy-eyetracker privacy-feedback privacy-general privacy-graphicscaptureprogrammatic
    privacy-graphicscapturewithoutborder privacy-holographic-environment privacy-location privacy-messaging privacy-microphone privacy-motion
    privacy-musiclibrary privacy-notifications privacy-phonecalls privacy-pictures privacy-radios privacy-speech privacy-speechtyping privacy-tasks
    privacy-videos privacy-voiceactivation privacy-webcam project provisioning proximity quiethours quietmomentsgame quietmomentspresentation
    quietmomentsscheduled recovery regionformatting regionlanguage regionlanguage-bpmfime regionlanguage-cangjieime regionlanguage-chsime-pinyin
    regionlanguage-chsime-pinyin-domainlexicon regionlanguage-chsime-pinyin-keyconfig regionlanguage-chsime-pinyin-udp regionlanguage-chsime-wubi
    regionlanguage-chsime-wubi-udp regionlanguage-jpnime regionlanguage-korime regionlanguage-quickime remotedesktop savelocations screenrotation search
    search-moredetails search-permissions signinoptions signinoptions-dynamiclock signinoptions-launchfaceenrollment signinoptions-launchfingerprintenrollment
    signinoptions-launchpinenrollment signinoptions-launchsecuritykeyenrollment sound sound-defaultinputproperties sound-defaultoutputproperties sound-devices
    sound-properties speech startupapps storagepolicies storagerecommendations storagesense sync taskbar themes troubleshoot typing usb videoplayback wheel
    wifi-provisioning windowsanywhere windowsdefender windowsinsider windowsinsider-optin windowsupdate windowsupdate-action windowsupdate-activehours
    windowsupdate-history windowsupdate-optionalupdates windowsupdate-options windowsupdate-restartoptions windowsupdate-seekerondemand workplace
    workplace-provisioning workplace-repairtoken yourinfo
    """)
    /// Microsoft marks these as gone on Windows 11, which opens another page for them.
    static let only10 = names("backup defaultbrowsersettings display-advanced privacy-backgroundapps tabletmode")
    /// Microsoft marks these as new with Windows 11.
    static let only11 = names("camera easeofaccess-hearingaids energyrecommendations presence")

    /// Names that sound right but do not exist, and the page they mean.
    static let meant: [String: String] = [
        "accessibility": "easeofaccess-display", "easeofaccess": "easeofaccess-display", "textsize": "easeofaccess-display", "magnifier": "easeofaccess-magnifier", "narrator": "easeofaccess-narrator",
        "accounts": "yourinfo", "account": "yourinfo", "email": "emailandaccounts", "apps": "appsfeatures", "installedapps": "appsfeatures", "startup": "startupapps",
        "audio": "sound", "volume": "sound", "volumemixer": "apps-volume", "background": "personalization-background", "wallpaper": "personalization-background", "start": "personalization-start",
        "color": "colors", "darkmode": "colors", "theme": "themes", "screen": "display", "resolution": "display", "scale": "display", "advanceddisplay": "display-advanced", "refreshrate": "display-advanced",
        "graphics": "display-advancedgraphics", "date": "dateandtime", "time": "dateandtime", "datetime": "dateandtime", "language": "regionlanguage", "region": "regionformatting",
        "focusassist": "quiethours", "donotdisturb": "quiethours", "notification": "notifications", "gamemode": "gaming-gamemode", "gamebar": "gaming-gamebar",
        "mouse": "mousetouchpad", "touchpad": "mousetouchpad", "devices": "bluetooth", "printer": "printers", "network": "network-status", "internet": "network-status", "wifi": "network-wifi",
        "ethernet": "network-ethernet", "vpn": "network-vpn", "proxy": "network-proxy", "airplanemode": "network-airplanemode", "hotspot": "network-mobilehotspot",
        "power": "powersleep", "sleep": "powersleep", "powerandsleep": "powersleep", "storage": "storagesense", "update": "windowsupdate", "security": "windowsdefender", "windowssecurity": "windowsdefender",
        "microphone": "privacy-microphone", "location": "privacy-location", "privacycamera": "privacy-webcam", "troubleshooting": "troubleshoot", "reset": "recovery",
    ]

    /// "ms-settings:Night light" is nightlight. A name nobody knows stays as it is, only in the small letters the helper takes.
    static func name(_ raw: String) -> String {
        var text = raw.lowercased()
        if text.hasPrefix("ms-settings:") { text.removeFirst("ms-settings:".count) }
        let parts = text.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
        guard !parts.isEmpty else { return raw }
        let page = parts.joined(separator: "-"), flat = parts.joined()
        if known(page) { return page }
        return meant[flat] ?? (known(flat) ? flat : page)
    }

    static func known(_ page: String) -> Bool { listed.contains(page) || only10.contains(page) || only11.contains(page) }

    /// What the model has to hear when the page may not be the one that opened.
    static func doubt(_ page: String) -> String? {
        if only10.contains(page) { return "Only Windows 10 has this page, Windows 11 opens another one." }
        if only11.contains(page) { return "Only Windows 11 has this page. On Windows 10 look for it with the search field in Settings." }
        return known(page) ? nil : "But Microsoft lists no page with that name, so Settings may show something else. Look, and use the search field there."
    }
}

/// What the helper knows about the PC, for the model and for choosing names.
public struct HelperLists: Sendable, Codable, Equatable {
    public var apps: [String], games: [String], windows: [String], folders: [String]
    /// 10 or 11 when the helper says which Windows the PC runs; nil when it does not.
    public var version: Int?
    /// How each window stands: full, left, right, a quarter, minimized or normal. nil: an older helper, which can't place windows either.
    public var states: [WindowState]?
    /// What else the helper can do, like "files". nil: an older helper that does not say.
    public var can: [String]?

    public init(apps: [String] = [], games: [String] = [], windows: [String] = [], folders: [String] = [], version: Int? = nil, states: [WindowState]? = nil, can: [String]? = nil) {
        self.apps = apps; self.games = games; self.windows = windows; self.folders = folders; self.version = version; self.states = states; self.can = can
    }

    private enum CodingKeys: String, CodingKey {
        case apps, games, windows, folders, version, can
        case states = "window_states"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = try c.decodeIfPresent([String].self, forKey: .apps) ?? []
        games = try c.decodeIfPresent([String].self, forKey: .games) ?? []
        windows = (try? c.decodeIfPresent([String].self, forKey: .windows)) ?? []
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)).flatMap { $0 }.flatMap(Self.clean)
        states = try? c.decodeIfPresent([WindowState].self, forKey: .states)
        can = try? c.decodeIfPresent([String].self, forKey: .can)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(apps, forKey: .apps)
        try c.encode(games, forKey: .games)
        try c.encode(windows, forKey: .windows)
        try c.encode(folders, forKey: .folders)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(states, forKey: .states)
        try c.encodeIfPresent(can, forKey: .can)
    }

    /// The helper sends 10 or 11, or the build number.
    static func clean(_ number: Int) -> Int? {
        if number == 10 || number == 11 { return number }
        if number >= 22000 { return 11 }
        if number >= 10240 { return 10 }
        return nil
    }
}

/// One open window of the PC and how it stands.
public struct WindowState: Sendable, Codable, Equatable {
    public let title: String, state: String
    public let front: Bool?
    public init(title: String, state: String, front: Bool? = nil) { self.title = title; self.state = state; self.front = front }
}

/// One file that find_file found.
public struct HelperFile: Sendable, Codable, Equatable {
    public let folder: String, name: String
    public let dir: Bool
    /// Opaque identity of the file from the helper, when it sends one.
    public let id: String?
    public init(folder: String, name: String, dir: Bool = false, id: String? = nil) {
        self.folder = folder; self.name = name; self.dir = dir; self.id = id
    }
}

/// What the helper answers for its file commands: find_file, the changes and the Recycle Bin.
public struct FileAnswer: Sendable, Equatable {
    public let say: String
    public let files: [HelperFile]
    public let done: Bool?
    public let count: Int?
    /// The total size of the items in the Recycle Bin, when the helper says.
    public let bytes: Int?
    /// What the helper sees in the Recycle Bin, when it says.
    public let snapshot: String?

    public init(say: String = "", files: [HelperFile] = [], done: Bool? = nil, count: Int? = nil, bytes: Int? = nil, snapshot: String? = nil) {
        self.say = say; self.files = files; self.done = done; self.count = count; self.bytes = bytes; self.snapshot = snapshot
    }

    init?(json: [String: Any]?) {
        guard let json else { return nil }
        say = (json["say"] as? String) ?? (json["error"] as? String) ?? ""
        files = (json["files"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            let id = (entry["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return HelperFile(folder: entry["folder"] as? String ?? "", name: name, dir: entry["dir"] as? Bool ?? false, id: id)
        }
        if let flag = json["done"] as? Bool { done = flag }
        else if let words = (json["done"] as? String)?.lowercased() { done = ["true", "yes", "1"].contains(words) }
        else { done = nil }
        if let number = json["count"] as? NSNumber { count = number.intValue }
        else if let text = json["count"] as? String { count = Int(text) }
        else { count = nil }
        if let number = json["bytes"] as? NSNumber { bytes = number.intValue }
        else if let text = json["bytes"] as? String { bytes = Int(text) }
        else { bytes = nil }
        if let text = json["snapshot"] as? String, !text.isEmpty { snapshot = text } else { snapshot = nil }
    }
}

/// What the helper answers for a form action or a button press.
public struct FormAnswer: Sendable, Equatable {
    public let say: String
    public let done: Bool?
    public let match: Bool?
    /// True when the program does not let the helper do it directly, so the mouse is next.
    public let unsupported: Bool
    /// The entries a list shows when the wanted entry is missing. nil when the answer has none.
    public let options: [String]?

    public init(say: String = "", done: Bool? = nil, match: Bool? = nil, unsupported: Bool = false, options: [String]? = nil) {
        self.say = say; self.done = done; self.match = match; self.unsupported = unsupported; self.options = options
    }

    init?(json: [String: Any]?) {
        guard let json, json["done"] != nil || json["match"] != nil || json["unsupported"] != nil || json["options"] != nil || json["error"] != nil else { return nil }
        say = (json["say"] as? String) ?? (json["error"] as? String) ?? ""
        if let flag = json["done"] as? Bool { done = flag }
        else if let words = (json["done"] as? String)?.lowercased() { done = ["true", "yes", "1"].contains(words) }
        else { done = json["error"] != nil ? false : nil }
        match = json["match"] as? Bool
        if let flag = json["unsupported"] as? Bool { unsupported = flag }
        else if let words = (json["unsupported"] as? String)?.lowercased() { unsupported = ["true", "yes", "1"].contains(words) }
        else { unsupported = false }
        options = (json["options"] as? [Any]).map { $0.compactMap { $0 as? String } }
    }
}

/// The helper on the PC: does small things at once, without looking or typing.
/// A window that opened on the PC.
public struct NewWindow: Sendable, Equatable {
    public let title: String
    /// The program it belongs to, like "notepad", or empty.
    public let program: String
    /// True for a small window that belongs to another one, like a question.
    public let dialog: Bool
    public let front: Bool
    public init(title: String, program: String = "", dialog: Bool, front: Bool) {
        self.title = title; self.program = program; self.dialog = dialog; self.front = front
    }
}

public struct WindowNews: Sendable, Equatable {
    /// Give it back to hear only what came after.
    public let mark: Int
    public let opened: [NewWindow]
    public init(mark: Int, opened: [NewWindow]) { self.mark = mark; self.opened = opened }

    /// Reads the helper's answer: bad items are skipped, titles are cleaned and cut to 120 characters.
    init?(json data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let markNumber = root["mark"] as? NSNumber else { return nil }
        let value = markNumber.doubleValue
        guard value.isFinite, value == value.rounded(), let mark = Int(exactly: value) else { return nil }
        var opened: [NewWindow] = []
        for item in root["opened"] as? [Any] ?? [] {
            guard let item = item as? [String: Any], let rawTitle = item["title"] as? String else { continue }
            let title = AgentEyes.cleanName(rawTitle, limit: 120)
            guard !title.isEmpty else { continue }
            let program = String((item["program"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))
            opened.append(NewWindow(title: title, program: program, dialog: item["dialog"] as? Bool ?? false, front: item["front"] as? Bool ?? false))
        }
        self.init(mark: mark, opened: opened)
    }
}

public protocol Helper: Sendable {
    /// Waits, up to about 20 seconds, until a window opens. `since` nil: only asks where to begin.
    func windowNews(since: Int?) async throws -> WindowNews
    func lists() async throws -> HelperLists
    func run(_ command: Command) async throws -> String
    func controls() async throws -> ControlList?
    func fileCommand(_ command: Command) async throws -> FileAnswer
    func fillField(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer
    func pickOption(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer
    func setTick(x: Double, y: Double, window: String, on: Bool) async throws -> FormAnswer
    /// The same acts with the helper control's own name and kind, when the mark came from its list.
    func fillField(x: Double, y: Double, window: String, text: String, name: String?, kind: String?) async throws -> FormAnswer
    func pickOption(x: Double, y: Double, window: String, text: String, name: String?, kind: String?) async throws -> FormAnswer
    func setTick(x: Double, y: Double, window: String, on: Bool, name: String?, kind: String?) async throws -> FormAnswer
    func pressControl(x: Double, y: Double, window: String, name: String, kind: String) async throws -> FormAnswer
}

public extension Helper {
    func windowNews(since: Int?) async throws -> WindowNews { throw PilotError.cant("This helper does not tell of new windows.") }
    func controls() async throws -> ControlList? { nil }
    func fileCommand(_ command: Command) async throws -> FileAnswer {
        throw PilotError.cant("This helper cannot work with files. Use the mouse and keyboard.")
    }
    func fillField(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer {
        throw PilotError.cant("This helper cannot fill in boxes. Use the mouse and keyboard.")
    }
    func pickOption(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer {
        throw PilotError.cant("This helper cannot pick from lists. Use the mouse and keyboard.")
    }
    func setTick(x: Double, y: Double, window: String, on: Bool) async throws -> FormAnswer {
        throw PilotError.cant("This helper cannot set ticks. Use the mouse and keyboard.")
    }
    func fillField(x: Double, y: Double, window: String, text: String, name: String?, kind: String?) async throws -> FormAnswer {
        try await fillField(x: x, y: y, window: window, text: text)
    }
    func pickOption(x: Double, y: Double, window: String, text: String, name: String?, kind: String?) async throws -> FormAnswer {
        try await pickOption(x: x, y: y, window: window, text: text)
    }
    func setTick(x: Double, y: Double, window: String, on: Bool, name: String?, kind: String?) async throws -> FormAnswer {
        try await setTick(x: x, y: y, window: window, on: on)
    }
    func pressControl(x: Double, y: Double, window: String, name: String, kind: String) async throws -> FormAnswer {
        FormAnswer(done: false, unsupported: true)
    }
}

/// Talks to the helper service on 127.0.0.1, which Antcloud's own link leads to the PC.
public struct PCHelper: Helper {
    public enum State: Sendable, Equatable { case absent, unpaired, ready }
    static let down = "The helper on the PC does not answer. Use the mouse and keyboard."
    let key: String, base: URL, session: URLSession
    private let newsSetup: URLSessionConfiguration?
    private let old = Old()
    private let oldPress = Old()

    /// Remember each missing feature separately for this connection.
    private final class Old: @unchecked Sendable {
        private let lock = NSLock()
        private var seen = false
        var isOld: Bool { lock.withLock { seen } }
        func mark() { lock.withLock { seen = true } }
    }

    public init(key: String, base: URL = URL(string: "http://127.0.0.1:47812")!) {
        self.key = key; self.base = base
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 3
        newsSetup = nil
        session = URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// For tests with a URL stub, so requests stay off the network.
    init(key: String, base: URL, configuration: URLSessionConfiguration) {
        self.key = key; self.base = base
        self.newsSetup = configuration
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// 32 random bytes as base64url without padding. Throws rather than crash without randomness.
    public static func newKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer -> Int32 in
            guard let start = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, start)
        }
        guard status == errSecSuccess else { throw PilotError.cant("This Mac gave no secure random bytes for a key.") }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// The key of this Mac, made once. It opens nothing until the person said yes to it on the PC.
    public static func savedKey(in folder: URL = .applicationSupportDirectory.appending(path: "Antcloud")) throws -> String {
        let file = folder.appending(path: "vega-helper-key"), manager = FileManager.default
        // Only a key of the exact form newKey makes is kept, and it belongs to the owner alone.
        if let old = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), old.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil {
            if (try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)) != nil { return old }
        }
        let key = try newKey()
        // The folder belongs to the whole app; make it only when missing and leave its permissions alone.
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try? manager.removeItem(at: file)
        guard manager.createFile(atPath: file.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600]) else { throw PilotError.cant("The key for the helper could not be saved.") }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return key
    }

    private func request(_ path: String, keyed: Bool, timeout: Double) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path))
        request.timeoutInterval = timeout
        request.setValue("1", forHTTPHeaderField: "X-Antcloud-Link")
        if keyed { request.setValue(key, forHTTPHeaderField: "X-Antcloud-Key") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PilotError.cant(Self.down)
        }
    }

    /// Whether the helper is there and knows this Mac. The PC also starts reading its list of apps now. Never throws: absent is a normal answer.
    public func state() async -> State {
        guard let got = try? await send(request("pc/about", keyed: true, timeout: 3)), got.1 == 200,
              let about = try? JSONSerialization.jsonObject(with: got.0) as? [String: Any] else { return .absent }
        return about["yours"] as? Bool == true ? .ready : .unpaired
    }

    public func lists() async throws -> HelperLists {
        let got = try await send(request("pc/lists", keyed: true, timeout: 12))
        guard got.1 == 200, let lists = try? JSONDecoder().decode(HelperLists.self, from: got.0) else { throw PilotError.cant(Self.down) }
        return lists
    }

    public func controls() async throws -> ControlList? {
        if old.isOld { return nil }
        let got = try await send(request("pc/controls", keyed: true, timeout: 1.5))
        switch got.1 {
        case 404:
            old.mark()
            return nil
        case 200:
            guard let list = try? ControlList.read(got.0) else { throw PilotError.cant(Self.down) }
            return list
        default:
            throw PilotError.cant(Self.down)
        }
    }

    /// Waits up to 20 s on the PC for a new window. Only for a helper that says it can ("news" in `can`).
    public func windowNews(since: Int?) async throws -> WindowNews {
        try Task.checkCancellation()
        let lists: HelperLists
        do {
            lists = try await self.lists()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            // Only slow or away for a moment: asked again.
            throw PilotError.cant(Self.down)
        }
        guard lists.can?.contains("news") == true else {
            throw PilotError.cant("This helper does not tell of new windows.")
        }
        try Task.checkCancellation()
        // The server waits up to 20 s, so use a separate session and task with its own 25 s limit.
        let setup: URLSessionConfiguration
        if let newsSetup {
            setup = newsSetup.copy() as? URLSessionConfiguration ?? newsSetup
        } else {
            setup = URLSessionConfiguration.ephemeral
        }
        setup.timeoutIntervalForRequest = 25
        setup.timeoutIntervalForResource = 30
        let newsSession = URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
        defer { newsSession.finishTasksAndInvalidate() }
        let baseNews = base.appending(path: "pc/news")
        let url = since.map { baseNews.appending(queryItems: [URLQueryItem(name: "since", value: String($0))]) } ?? baseNews
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("1", forHTTPHeaderField: "X-Antcloud-Link")
        request.setValue(key, forHTTPHeaderField: "X-Antcloud-Key")
        let data: Data
        let code: Int
        do {
            let (answer, response) = try await newsSession.data(for: request)
            data = answer
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw PilotError.cant(Self.down)
        }
        try Task.checkCancellation()
        guard code == 200, let news = WindowNews(json: data) else { throw PilotError.cant(Self.down) }
        return news
    }

    public func run(_ command: Command) async throws -> String {
        var request = request("pc/do", keyed: true, timeout: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = command.body
        let got = try await send(request)
        let said = ((try? JSONSerialization.jsonObject(with: got.0)) as? [String: Any])?["say"] as? String
        guard got.1 == 200 else {
            throw PilotError.cant(said.flatMap { $0.isEmpty ? nil : $0 } ?? "The helper could not do that.")
        }
        return Self.answer(said.flatMap { $0.isEmpty ? nil : $0 } ?? "Done.", to: command)
    }

    public func fileCommand(_ command: Command) async throws -> FileAnswer {
        // Emptying a full bin takes Windows a while, and so does moving to another drive.
        // Sending to the Mac first copies the whole file on the PC.
        var request = request("pc/do", keyed: true, timeout: command.act == "empty_bin" ? 75 : command.act == "send_to_mac" ? 300 : 40)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = command.body
        let got = try await send(request)
        let object = (try? JSONSerialization.jsonObject(with: got.0)) as? [String: Any]
        let said = Self.words(object)
        guard got.1 == 200 else {
            throw PilotError.cant(said ?? "The helper could not do that.")
        }
        guard let answer = FileAnswer(json: object) else { throw PilotError.cant(Self.down) }
        return answer
    }

    /// The helper's own sentence for a failure, from "say" or the newer "error".
    private static func words(_ object: [String: Any]?) -> String? {
        for key in ["say", "error"] {
            if let text = (object?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return nil
    }

    private func postForm(_ body: [String: Any], timeout: Double) async throws -> (Data, Int) {
        var request = request("pc/do", keyed: true, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(request)
    }

    private func form(_ body: [String: Any]) async throws -> FormAnswer {
        let got = try await postForm(body, timeout: 25)
        let object = (try? JSONSerialization.jsonObject(with: got.0)) as? [String: Any]
        if got.1 == 200, let answer = FormAnswer(json: object) { return answer }
        if got.1 != 200 {
            if let answer = FormAnswer(json: object), answer.done != true { return answer }
            let fallback = got.1 == 409 ? "The box there is another one now. Look again." : "The helper could not do that."
            return FormAnswer(say: Self.words(object) ?? fallback, done: false)
        }
        let said = Self.words(object)
        throw PilotError.cant(said ?? Self.down)
    }

    public func fillField(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer {
        try await fillField(x: x, y: y, window: window, text: text, name: nil, kind: nil)
    }

    public func fillField(x: Double, y: Double, window: String, text: String, name: String?, kind: String?) async throws -> FormAnswer {
        var body: [String: Any] = ["act": "fill_field", "x": x, "y": y, "window": window, "text": text]
        if let name { body["name"] = name }
        if let kind { body["kind"] = kind }
        return try await form(body)
    }

    public func pickOption(x: Double, y: Double, window: String, text: String) async throws -> FormAnswer {
        try await pickOption(x: x, y: y, window: window, text: text, name: nil, kind: nil)
    }

    public func pickOption(x: Double, y: Double, window: String, text: String, name: String?, kind: String?) async throws -> FormAnswer {
        var body: [String: Any] = ["act": "pick_option", "x": x, "y": y, "window": window, "text": text]
        if let name { body["name"] = name }
        if let kind { body["kind"] = kind }
        return try await form(body)
    }

    public func setTick(x: Double, y: Double, window: String, on: Bool) async throws -> FormAnswer {
        try await setTick(x: x, y: y, window: window, on: on, name: nil, kind: nil)
    }

    public func setTick(x: Double, y: Double, window: String, on: Bool, name: String?, kind: String?) async throws -> FormAnswer {
        var body: [String: Any] = ["act": "set_tick", "x": x, "y": y, "window": window, "on": on]
        if let name { body["name"] = name }
        if let kind { body["kind"] = kind }
        return try await form(body)
    }

    public func pressControl(x: Double, y: Double, window: String, name: String, kind: String) async throws -> FormAnswer {
        let unsupported = FormAnswer(done: false, unsupported: true)
        if oldPress.isOld { return unsupported }
        let (data, status) = try await postForm(["act": "press_control", "x": x, "y": y, "window": window,
                                                 "name": name, "kind": kind], timeout: 6)
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if status == 400 {
            let said = Self.words(object) ?? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if said == "I do not know that action." {
                oldPress.mark()
                return unsupported
            }
        }
        // A missing answer cannot authorize a second press.
        if let answer = FormAnswer(json: object), object?["done"] as? Bool != nil || answer.unsupported { return answer }
        if status == 401 { return unsupported }
        if status == 409 { throw PilotError.cant(Self.words(object) ?? "The box there is another one now. Look again.") }
        throw PilotError.cant(Self.down)
    }

    /// The helper says "Opened" for every settings page, also for one that this Windows does not have.
    static func answer(_ said: String, to command: Command) -> String {
        guard command.act == "open_setting", let page = command.page, let doubt = SettingsPage.doubt(page) else { return said }
        return said + " " + doubt
    }

    /// Asks the person on the PC to accept the key. Waits, because they have to read and say yes.
    public func pair(name: String) async throws {
        var request = request("pc/pair", keyed: false, timeout: 70)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["key": key, "name": name])
        let got = try await send(request)
        switch got.1 {
        case 200: return
        case 403: throw PilotError.cant("The owner said no to the helper.")
        case 409: throw PilotError.cant("The helper is already asking on the PC.")
        case 429: throw PilotError.cant("The owner just said no. Wait a minute before asking again.")
        default:
            let said = ((try? JSONSerialization.jsonObject(with: got.0)) as? [String: Any])?["say"] as? String
            throw PilotError.cant(said.flatMap { $0.isEmpty ? nil : $0 } ?? "The helper could not be paired (\(got.1)).")
        }
    }
}
