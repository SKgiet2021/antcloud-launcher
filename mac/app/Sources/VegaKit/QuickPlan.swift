import Foundation

public extension QuickPlan {
    /// The parameters of the voice's tool "quick_on_pc", and the JSON shape of "steps".
    static let parameters: [(name: String, description: String)] = [
        ("steps", "One to four small steps in order, as JSON objects with \"do\" and its values: open (an app or game: {\"do\":\"open\",\"name\":\"Notepad\"}); site (a website, with optional \"words\" to search there: {\"do\":\"site\",\"name\":\"YouTube\",\"words\":\"lofi\"}); folder ({\"do\":\"folder\",\"name\":\"Downloads\"}); show (an open window to the front: {\"do\":\"show\",\"name\":\"Notepad\"}); close ({\"do\":\"close\",\"name\":\"Steam\"}); volume with \"percent\" 0 to 100 ({\"do\":\"volume\",\"percent\":30}); mute ({\"do\":\"mute\"}); unmute ({\"do\":\"unmute\"}); type with \"words\" and optional \"enter\" ({\"do\":\"type\",\"words\":\"hello\",\"enter\":false}); press with \"keys\" like ctrl+t ({\"do\":\"press\",\"keys\":\"ctrl+t\"}); scroll_down and scroll_up with optional \"pages\" 1 to 10 ({\"do\":\"scroll_down\",\"pages\":1}); click and double_click a button, link, tab or menu entry by its \"words\" ({\"do\":\"click\",\"words\":\"Play\"}). Use these for small everyday jobs only; for anything else or longer jobs, use do_on_pc."),
        ("task", "The whole wish in English, complete, naming what every 'it' and 'that' means, for the assistant if the steps do not work."),
        ("sure", "\"yes\" only when the owner clearly said this to you and it is something to do on a computer. \"no\" when it may be people in the room talking to each other (food, family, going out, 'tell them'), a phone call, a video, noise, or words you may have misheard."),
    ]
    static let shapes: [String: String] = [
        "steps": #"""
        {
          "type": "array",
          "minItems": 1,
          "maxItems": 4,
          "description": "One to four small steps in order.",
          "items": {
            "type": "object",
            "properties": {
              "do": {
                "type": "string",
                "enum": ["open", "site", "folder", "show", "close", "volume", "mute", "unmute", "type", "press", "scroll_down", "scroll_up", "click", "double_click"],
                "description": "The action to do."
              },
              "name": {
                "type": "string",
                "description": "The app, game, website, folder or window name for open, site, folder, show and close."
              },
              "words": {
                "type": "string",
                "description": "The words to search for in site, the text to type in type, or the words on the button, link or menu entry in click and double_click."
              },
              "keys": {
                "type": "string",
                "description": "The key or keys to press in press, like ctrl+t or enter."
              },
              "enter": {
                "type": "boolean",
                "description": "In type: true to press Enter after the text."
              },
              "percent": {
                "type": "integer",
                "description": "The volume from 0 to 100 for volume."
              },
              "pages": {
                "type": "integer",
                "description": "How many pages to scroll from 1 to 10 for scroll_down and scroll_up."
              }
            },
            "required": ["do"]
          }
        }
        """#,
    ]

    /// Reads the arguments of the call. Throws PilotError.brain in words the voice can act on.
    static func read(_ arguments: [String: String]) throws -> QuickPlan {
        let items = try stepObjects(from: arguments["steps"] ?? "")
        guard !items.isEmpty else {
            throw PilotError.brain("steps needs at least one step, like [{\"do\":\"open\",\"name\":\"Notepad\"}].")
        }
        guard items.count <= 4 else {
            throw PilotError.brain("steps has \(items.count) steps; use do_on_pc for longer jobs.")
        }
        let steps = try items.enumerated().map { index, item in
            try act(from: item, number: index + 1)
        }
        let said = (arguments["task"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let task = said.isEmpty ? steps.map(\.fullText).joined(separator: ", ") : said
        return QuickPlan(steps: steps, task: task)
    }

    var text: String { steps.map(\.text).joined(separator: ", ") }

    private static let nameKeys = ["name", "app", "title", "target", "url"]
    private static let wordsKeys = ["words", "text", "query"]
    private static let keysKeys = ["keys", "key", "hotkey"]
    private static let actList = "open, site, folder, show, close, volume, mute, unmute, type, press, scroll_down, scroll_up, click or double_click"

    private static let synonyms: [String: String] = [
        "open_app": "open", "open_game": "open", "launch": "open", "launch_app": "open",
        "open_web": "site", "open_website": "site", "website": "site", "web": "site", "open_url": "site",
        "open_folder": "folder",
        "focus": "show", "show_window": "show",
        "quit": "close", "exit": "close", "close_app": "close", "close_window": "close",
        "key": "press", "hotkey": "press", "shortcut": "press",
        "write": "type", "type_text": "type",
        "doubleclick": "double_click", "scrolldown": "scroll_down", "scrollup": "scroll_up",
    ]

    private static func stepObjects(from raw: String) throws -> [Any] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw PilotError.brain("steps is missing; give steps like [{\"do\":\"open\",\"name\":\"Notepad\"}].")
        }
        if text.hasPrefix("```") {
            text.removeFirst(3)
            if text.lowercased().hasPrefix("json") { text.removeFirst(4) }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.hasSuffix("```") {
            text.removeLast(3)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw PilotError.brain("steps is not valid JSON; give an array like [{\"do\":\"open\",\"name\":\"Notepad\"}].")
        }
        if let json = root as? String { return try stepObjects(from: json) }
        if let list = root as? [Any] { return list }
        if let object = root as? [String: Any] {
            if let inner = value(in: object, keys: ["steps"]) {
                if let list = inner as? [Any] { return list }
                if let single = inner as? [String: Any] { return [single] }
                if let json = inner as? String { return try stepObjects(from: json) }
            }
            return [object]
        }
        throw PilotError.brain("steps must be a list of 1 to 4 steps, like [{\"do\":\"open\",\"name\":\"Notepad\"}].")
    }

    private static func act(from raw: Any, number: Int) throws -> QuickAct {
        guard let object = raw as? [String: Any] else {
            throw PilotError.brain("Step \(number): each step must be an object like {\"do\":\"open\",\"name\":\"Notepad\"}.")
        }
        guard let doRaw = value(in: object, keys: ["do"]),
              let doText = string(doRaw)?.trimmingCharacters(in: .whitespacesAndNewlines), !doText.isEmpty else {
            throw PilotError.brain("Step \(number): missing \"do\"; use \(actList).")
        }
        let kind = normalized(doText)
        switch kind {
        case "open":
            return .open(try name(object, act: "open", number: number, keys: nameKeys))
        case "site":
            let site = try name(object, act: "site", number: number, keys: nameKeys + ["site", "website", "domain"])
            return .site(site, search: optionalWords(object, keys: wordsKeys + ["search"]))
        case "folder":
            return .folder(try name(object, act: "folder", number: number, keys: nameKeys + ["folder", "path"]))
        case "show":
            return .show(try name(object, act: "show", number: number, keys: nameKeys + ["window"]))
        case "close":
            return .close(try name(object, act: "close", number: number, keys: nameKeys + ["window", "program", "game"]))
        case "volume":
            guard let percent = integer(value(in: object, keys: ["percent", "volume", "level", "value"])) else {
                throw PilotError.brain("Step \(number): volume needs a percent from 0 to 100.")
            }
            guard (0...100).contains(percent) else {
                throw PilotError.brain("Step \(number): volume percent must be from 0 to 100.")
            }
            return .volume(percent)
        case "mute":
            return .mute(true)
        case "unmute":
            return .mute(false)
        case "type":
            guard let rawWords = value(in: object, keys: ["words", "text", "query", "content"]),
                  let words = string(rawWords), !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PilotError.brain("Step \(number): type needs words to write.")
            }
            guard words.count <= 4000 else {
                throw PilotError.brain("Step \(number): typed text is longer than 4000 characters; shorten it.")
            }
            return .type(words, enter: boolean(value(in: object, keys: ["enter"])) ?? false)
        case "press":
            guard let rawKeys = string(value(in: object, keys: keysKeys + ["shortcut"]))?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawKeys.isEmpty else {
                throw PilotError.brain("Step \(number): press needs keys like ctrl+t or enter.")
            }
            guard let keys = KeyPress(rawKeys) else {
                throw PilotError.brain("Step \(number): \"\(rawKeys)\" is not a key combo I can press; use keys like ctrl+t or enter.")
            }
            return .press(keys)
        case "scroll_down", "scroll_up":
            let rawPages = value(in: object, keys: ["pages", "page", "count", "amount"])
            let pages: Int? = rawPages == nil ? 1 : integer(rawPages)
            guard let pages, (1...10).contains(pages) else {
                throw PilotError.brain("Step \(number): pages must be from 1 to 10.")
            }
            return .scroll(down: kind == "scroll_down", pages: pages)
        case "click", "double_click":
            let double = kind == "double_click"
            let actName = double ? "double_click" : "click"
            guard let rawWords = value(in: object, keys: wordsKeys + ["name", "label", "button", "link", "target"]),
                  let words = string(rawWords)?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else {
                throw PilotError.brain("Step \(number): \(actName) needs the words on the button, link or menu entry.")
            }
            return .click(words, double: double)
        default:
            throw PilotError.brain("Step \(number): unknown action \"\(doText)\"; use \(actList).")
        }
    }

    private static func name(_ object: [String: Any], act: String, number: Int, keys: [String]) throws -> String {
        guard let raw = value(in: object, keys: keys),
              let text = string(raw)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw PilotError.brain("Step \(number): \(act) needs a name.")
        }
        guard text.count <= 200 else {
            throw PilotError.brain("Step \(number): \(act) name is longer than 200 characters; shorten it.")
        }
        return text
    }

    private static func optionalWords(_ object: [String: Any], keys: [String]) -> String? {
        guard let raw = value(in: object, keys: keys),
              let text = string(raw)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func normalized(_ raw: String) -> String {
        let kind = raw.lowercased().split { $0.isWhitespace || $0 == "-" || $0 == "_" }.joined(separator: "_")
        return synonyms[kind] ?? kind
    }

    private static func value(in object: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let raw = object[key], !(raw is NSNull) { return raw }
        }
        let lowered = Dictionary(object.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        for key in keys {
            if let raw = lowered[key.lowercased()], !(raw is NSNull) { return raw }
        }
        return nil
    }

    private static func string(_ raw: Any?) -> String? {
        if let text = raw as? String { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    private static func integer(_ raw: Any?) -> Int? {
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let whole = Int(trimmed) { return whole }
            // A huge number has no Int, and must not stop the app.
            if let decimal = Double(trimmed) { return Int(exactly: decimal) }
            return nil
        }
        if let number = raw as? NSNumber { return Int(exactly: number.doubleValue) }
        return nil
    }

    private static func boolean(_ raw: Any?) -> Bool? {
        if raw == nil || raw is NSNull { return nil }
        if let flag = raw as? Bool { return flag }
        if let number = raw as? NSNumber { return number.boolValue }
        if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            switch text {
            case "true", "yes", "1", "on": return true
            case "false", "no", "0", "off": return false
            default: return nil
            }
        }
        return nil
    }
}

public extension QuickAct {
    /// Short plain English for logs and the bar.
    var text: String {
        if case let .type(words, enter) = self {
            return Self.typeText(String(words.prefix(40)), enter: enter)
        }
        return fullText
    }

    /// The same words without cutting typed text, for the task sent to the assistant.
    fileprivate var fullText: String {
        switch self {
        case .open(let name):
            return "Open \(name)"
        case let .site(name, search):
            if let search, !search.isEmpty { return "Search \(name) for \"\(search)\"" }
            return "Open \(name)"
        case .folder(let name):
            return "Open folder \(name)"
        case .show(let name):
            return "Show \(name)"
        case .close(let name):
            return "Close \(name)"
        case .volume(let percent):
            return "Set the volume to \(percent)%"
        case .mute(let on):
            return on ? "Mute the sound" : "Unmute the sound"
        case let .type(words, enter):
            return Self.typeText(words, enter: enter)
        case .press(let keys):
            return "Press \(Self.keysText(keys))"
        case let .scroll(down, pages):
            let way = down ? "down" : "up"
            return pages > 1 ? "Scroll \(way) \(pages) pages" : "Scroll \(way)"
        case let .click(words, double):
            return "\(double ? "Double-click" : "Click") \"\(words)\""
        }
    }

    private static func typeText(_ words: String, enter: Bool) -> String {
        enter ? "Type \"\(words)\" and press Enter" : "Type \"\(words)\""
    }

    private static func keysText(_ keys: KeyPress) -> String {
        let named = [
            "enter": "Enter", "escape": "Escape", "tab": "Tab", "space": "Space", "backspace": "Backspace",
            "delete": "Delete", "up": "Up", "down": "Down", "left": "Left", "right": "Right", "home": "Home",
            "end": "End", "pageup": "PageUp", "pagedown": "PageDown", "plus": "Plus", "minus": "Minus",
        ]
        return (keys.modifiers + [keys.key]).map { part in
            if let shown = named[part] { return shown }
            if part.count == 1 { return part.uppercased() }
            return String(part.prefix(1)).uppercased() + String(part.dropFirst())
        }.joined(separator: "+")
    }
}
