import CoreGraphics
import Foundation

/// One thing to do on the PC, as the model answered it.
public enum Move: Sendable, Equatable {
    case click(CGPoint, MouseButton, count: Int, on: String)
    case longPress(CGPoint, seconds: Double, on: String)
    /// A long press with a button other than the left one.
    case longPressButton(CGPoint, button: MouseButton, seconds: Double, on: String)
    case hover(CGPoint, on: String)
    case drag(CGPoint, CGPoint, hold: Double)
    /// One drag through a path, with any button.
    case sweep(Sweep)
    /// Draws a whole picture in one go: strokes with the left button down and clicks.
    case draw(Drawing)
    case scroll(CGPoint, down: Bool, notches: Int)
    /// Scrolling left or right, or up and down with keys held.
    case scrollWays(CGPoint, direction: ScrollDirection, notches: Int)
    /// Scrolls page by page and reads on this Mac until these words are on the screen.
    case find(String, CGPoint, down: Bool)
    case type(String, enter: Bool)
    /// Selects exactly these words of a text on the screen with the mouse.
    case select(String)
    case press(KeyPress)
    case holdKey(KeyPress, seconds: Double)
    /// Moves the pointer by an amount instead of to a place, for games and 3D views that catch it.
    case turn(MouseTurn)
    case command(Command)
    /// Looks the way up on the web. Touches nothing on the PC.
    case lookUp(String)
    case wait(Double)
    case ask(String)
    case done(String)
    case giveUp(String)
}

public enum ScrollDirection: String, Sendable, Equatable {
    case up, down, left, right
}

/// One drag through these points, 0 to 1 across the picture, with this button held.
public struct Sweep: Sendable, Equatable {
    public let points: [CGPoint]
    public let button: MouseButton
    public let hold: Double

    public init(points: [CGPoint], button: MouseButton = .left, hold: Double = 0) {
        self.points = points
        self.button = button
        self.hold = hold
    }
}

/// A relative move of the pointer: dx and dy in pixels of the picture, over seconds.
public struct MouseTurn: Sendable, Equatable {
    public let dx: Int
    public let dy: Int
    public let seconds: Double
    public let button: MouseButton?

    public init(dx: Int, dy: Int, seconds: Double = 0.4, button: MouseButton? = nil) {
        self.dx = dx
        self.dy = dy
        self.seconds = seconds
        self.button = button
    }
}

public struct Step: Sendable, Equatable {
    /// What the person reads: "Open Settings".
    public let say: String
    public let move: Move
    /// The model's own reason to ask first, if it has one.
    public let risk: String?
    /// Facts from this screen that the final answer needs.
    public let note: String?
    /// What a click by x and y is meant for. Such a place is only a guess.
    var target: String?
    /// The same, kept after a closer look has found the exact spot: only for the log, so that two icons without words stay two.
    var meant: String?
    /// Keys that are held during a click, drag, scroll or turn: "ctrl" adds to a selection, "shift" selects up to there.
    var held: [String] = []
    /// For a task that asks for an order: the items as they stand on the screen, checked but never read to the owner.
    var order: String?

    /// The same move on the exact spot, for moves that land on one.
    func aimed(at p: CGPoint, on sight: Sight, name: String? = nil) -> Step {
        let on = name ?? Self.text(at: p, on: sight)
        let move: Move
        switch self.move {
        case .click(_, let button, let count, _): move = .click(p, button, count: count, on: on)
        case .longPress(_, let seconds, _): move = .longPress(p, seconds: seconds, on: on)
        case .longPressButton(_, let button, let seconds, _): move = .longPressButton(p, button: button, seconds: seconds, on: on)
        case .hover: move = .hover(p, on: on)
        default: return self
        }
        return Step(say: say, move: move, risk: risk, note: note, meant: target ?? meant, held: held, order: order)
    }

    /// What a control is called. Where the picture says something else, both count, so that the rules see both.
    static func label(_ c: Control, on sight: Sight) -> String {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let seen = text(at: c.middle, on: sight)
        if seen.isEmpty { return c.name }
        if c.name.isEmpty || plain(seen).contains(plain(c.name)) { return seen }
        return plain(c.name).contains(plain(seen)) ? c.name : "\(c.name) (\(seen))"
    }

    private static func text(at p: CGPoint, on sight: Sight) -> String {
        let point = CGPoint(x: p.x * sight.size.width, y: p.y * sight.size.height)
        return sight.words.first { $0.box.insetBy(dx: -8, dy: -8).contains(point) }?.text ?? ""
    }

    /// Reads the model's JSON. Points come back as 0 to 1. Throws in words the model can act on.
    public static func read(_ answer: String, sight: Sight) throws -> Step { try read(object(answer), sight: sight) }

    static func object(_ answer: String) throws -> [String: Any] {
        let call = toolCall(answer)
        // The braces of a call belong to its texts and to its "then": the first ones there are not the answer.
        // Taking those would do the second step without the first.
        if let call, call["then"] != nil || (call["do"] as? String).map({ acts.contains($0) || Command.acts.contains($0) }) == true { return call }
        guard let from = answer.firstIndex(of: "{") else {
            if let call { return call }
            throw PilotError.brain("Answer with one JSON object and nothing else.")
        }
        // The first whole object counts: sometimes a second one or a remark follows.
        var depth = 0, quoted = false, escaped = false
        for i in answer[from...].indices {
            let c = answer[i]
            if escaped { escaped = false; continue }
            if quoted { if c == "\\" { escaped = true } else if c == "\"" { quoted = false }; continue }
            if c == "\"" { quoted = true } else if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
            guard depth == 0 else { continue }
            // Line breaks inside a text are not allowed in JSON, but models write them.
            let data = Data(answer[from...i].utf8)
            if let raw = (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any] { return raw }
            break
        }
        throw PilotError.brain("Answer with one whole JSON object and nothing else.")
    }

    private static let acts: Set<String> = ["click", "double_click", "triple_click", "right_click", "middle_click", "back_click", "forward_click", "long_press", "hover", "drag", "draw", "scroll", "scroll_to", "look_closer", "select_text", "type", "press", "hold_key", "turn", "look_up", "wait", "ask", "done", "give_up"]

    /// An answer written as a tool call, as the JSON it stands for: what is kept of the conversation shows the model the right form,
    /// or it goes on in the wrong one. Anything else stays as it is.
    static func plain(_ answer: String) -> String {
        guard let call = toolCall(answer), let name = call["do"] as? String, acts.contains(name) || Command.acts.contains(name),
              JSONSerialization.isValidJSONObject(call), let data = try? JSONSerialization.data(withJSONObject: call, options: [.sortedKeys, .withoutEscapingSlashes]) else { return answer }
        return String(decoding: data, as: UTF8.self)
    }

    /// DeepSeek sometimes writes its answer as a call of a tool that has the action's name, or with our first key
    /// where that name belongs: <invoke name="say" string="true">Open it</parameter> <parameter name="do" ...>click</parameter>.
    private static func toolCall(_ answer: String) -> [String: Any]? {
        // In an answer that begins as JSON such a call is only a text.
        guard let name = answer.firstMatch(of: /invoke name="([a-z_]+)"/), !answer[..<name.range.lowerBound].contains("{") else { return nil }
        let rest = answer[name.range.upperBound...].components(separatedBy: "invoke name=").first ?? ""
        // A key of ours with a value of its own right behind it, not a tool.
        let isKey = rest.prefixMatch(of: /[^>]*>\s*[^<\s][\s\S]*?<\/[^<>]*parameter>/) != nil
        var raw: [String: Any] = isKey ? [:] : ["do": String(name.1)]
        for part in ((isKey ? "parameter name=\"\(name.1)\"" : "") + rest).matches(of: /parameter name="([a-z_]+)"[^>]*>([\s\S]*?)<\/[^<>]*parameter>/) where raw[String(part.1)] == nil {
            let key = String(part.1), value = String(part.2)
            switch (key, value) {
            case ("then", _), ("path", _), ("area", _), ("parts", _), ("plan", _), ("order", _): raw[key] = try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .json5Allowed)
            case ("words", _): raw[key] = value
            case (_, "true"), (_, "false"): raw[key] = value == "true"
            default: raw[key] = value
            }
        }
        return raw
    }

    static func read(_ raw: [String: Any], sight: Sight) throws -> Step {
        func text(_ key: String) -> String? { (raw[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        func number(_ key: String) -> Double? {
            guard let value = (raw[key] as? NSNumber)?.doubleValue ?? (raw[key] as? String).flatMap(Double.init), value.isFinite else { return nil }
            return value
        }
        var guessed = false
        func place(_ id: String, _ x: String, _ y: String) throws -> (CGPoint, String) {
            func middle(_ word: Word) -> (CGPoint, String) { (CGPoint(x: word.box.midX / sight.size.width, y: word.box.midY / sight.size.height), word.text) }
            if let n = number(id) {
                guard let index = Int(exactly: n) else { throw PilotError.brain("There is no text number \(Self.whole(n)). Use a number from the list, or x and y.") }
                if let c = Controls.numbered(index, in: sight.controls) { return (c.middle, Self.label(c, on: sight)) }
                guard let word = sight.words.first(where: { $0.id == index }) else { throw PilotError.brain("There is no text number \(index). Use a number from the list, or x and y.") }
                let (point, name) = middle(word)
                if let meant = Controls.meant(by: name, at: point, saying: [text("say"), text("target")].compactMap { $0 }.joined(separator: " "), in: sight.controls, size: sight.size) {
                    return (meant.middle, Self.label(meant, on: sight))
                }
                return (point, name)
            }
            // Named by its words instead: clear enough if only one text says that.
            if let name = text(id) ?? (id == "text" ? text("on") : nil), let word = Later.find(name, in: sight.words) { return middle(word) }
            guard let px = number(x), let py = number(y) else { throw PilotError.brain("Say where: \"text\" with a number from the list, or \"x\" and \"y\".") }
            guard px >= 0, py >= 0, px < sight.size.width, py < sight.size.height else { throw PilotError.brain("\(Self.whole(px)),\(Self.whole(py)) is outside the picture.") }
            guessed = true
            let point = CGPoint(x: px / sight.size.width, y: py / sight.size.height)
            return (point, Self.text(at: point, on: sight))
        }
        let move: Move
        var target: String?
        var heldKeys: [String] = []
        func targetGuess() -> String? { [text("target"), text("say")].compactMap { $0 }.first { !$0.isEmpty } }
        switch (text("do") ?? (text("done") == nil ? nil : "done"))?.lowercased() {
        case "click", "double_click", "triple_click", "right_click", "middle_click", "back_click", "forward_click":
            heldKeys = try Self.held(raw["with"])
            let (point, on) = try place("text", "x", "y"), kind = text("do")!.lowercased()
            let button: MouseButton
            switch kind {
            case "right_click": button = .right
            case "middle_click": button = .middle
            case "back_click": button = .back
            case "forward_click": button = .forward
            default: button = .left
            }
            let count = kind == "double_click" ? 2 : kind == "triple_click" ? 3 : 1
            move = .click(point, button, count: count, on: on)
            if guessed { target = targetGuess() }
        case "long_press":
            let (point, on) = try place("text", "x", "y")
            let seconds = min(5, max(0.3, number("seconds") ?? 1))
            let button = try Self.button(raw["button"]) ?? .left
            move = button == .left ? .longPress(point, seconds: seconds, on: on) : .longPressButton(point, button: button, seconds: seconds, on: on)
            if guessed { target = targetGuess() }
        case "hover":
            let (point, on) = try place("text", "x", "y")
            move = .hover(point, on: on)
            if guessed { target = targetGuess() }
        case "drag":
            heldKeys = try Self.held(raw["with"])
            let hold = min(3, max(0, number("hold") ?? 0))
            let button = try Self.button(raw["button"]) ?? .left
            if let rawPath = raw["path"], !(rawPath is NSNull) {
                move = .sweep(Sweep(points: try Self.path(rawPath, in: sight.size), button: button, hold: hold))
            } else {
                let from = try place("text", "x", "y").0, to = try place("to_text", "to_x", "to_y").0
                if button == .left, heldKeys.isEmpty {
                    move = .drag(from, to, hold: hold)
                } else {
                    move = .sweep(Sweep(points: [from, to], button: button, hold: hold))
                }
            }
        case "draw":
            move = .draw(try Drawing.read(area: raw["area"], parts: raw["parts"], in: sight.size))
        case "scroll":
            heldKeys = try Self.held(raw["with"])
            let middle = CGPoint(x: 0.5, y: 0.5)
            let point = (try? place("text", "x", "y").0) ?? middle
            let notches = Self.clamped(number("amount") ?? 5, 1...20)
            let direction: ScrollDirection
            switch text("direction")?.lowercased() {
            case nil, "", "down": direction = .down
            case "up": direction = .up
            case "left": direction = .left
            case "right": direction = .right
            default: throw PilotError.brain("\"direction\" can be down, up, left or right.")
            }
            if heldKeys.isEmpty, direction == .down || direction == .up {
                move = .scroll(point, down: direction == .down, notches: notches)
            } else {
                move = .scrollWays(point, direction: direction, notches: notches)
            }
        case "scroll_to":
            guard let words = text("words"), words.contains(where: { $0.isLetter || $0.isNumber }) else { throw PilotError.brain("\"scroll_to\" needs \"words\".") }
            move = .find(String(words.prefix(120)), (try? place("text", "x", "y").0) ?? CGPoint(x: 0.5, y: 0.5), down: text("direction") != "up")
        case "select_text":
            guard let words = text("words"), words.contains(where: { $0.isLetter || $0.isNumber }) else { throw PilotError.brain("\"select_text\" needs \"words\", exactly as they stand on the screen.") }
            move = .select(words)
        case "type":
            guard let typed = raw["words"] as? String, !typed.isEmpty else { throw PilotError.brain("\"type\" needs \"words\".") }
            // Every kind of line break counts as a new line, the same way typing sends Enter.
            var words = typed.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{85}", with: "\n")
                .replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
                .replacingOccurrences(of: "\u{0B}", with: "\n")
                .replacingOccurrences(of: "\u{0C}", with: "\n")
            var enter = raw["enter"] as? Bool ?? false
            // A line break at the end is the Enter itself, so it gets the same look at the screen before it is pressed.
            if !enter, words.hasSuffix("\n") { words.removeLast(); enter = true }
            move = words.isEmpty ? .press(KeyPress("enter")!) : .type(words, enter: enter)
        case "press":
            guard let keys = text("keys").flatMap(KeyPress.init) else { throw PilotError.brain("I don't know the keys \"\(text("keys") ?? "")\". Write them like ctrl+s or enter.") }
            move = .press(keys)
        case "hold_key":
            guard let keys = text("keys").flatMap(KeyPress.init) else { throw PilotError.brain("I don't know the keys \"\(text("keys") ?? "")\". Write them like ctrl+s or enter.") }
            move = .holdKey(keys, seconds: min(10, max(0.1, number("seconds") ?? 1)))
        case "turn":
            heldKeys = try Self.held(raw["with"])
            guard let dxValue = Self.value(raw["dx"]), let dyValue = Self.value(raw["dy"]) else { throw PilotError.brain("\"turn\" needs \"dx\" and \"dy\" in pixels.") }
            guard abs(dxValue) <= 4000, abs(dyValue) <= 4000 else { throw PilotError.brain("\"dx\" and \"dy\" must be between -4000 and 4000.") }
            let dx = Int(dxValue.rounded()), dy = Int(dyValue.rounded())
            guard dx != 0 || dy != 0 else { throw PilotError.brain("\"dx\" and \"dy\" cannot both be 0.") }
            let seconds = min(3, max(0.1, number("seconds") ?? 0.4))
            move = .turn(MouseTurn(dx: dx, dy: dy, seconds: seconds, button: try Self.button(raw["button"])))
        case let act? where Command.acts.contains(act):
            guard let command = try Command.read(raw) else { throw PilotError.brain("\"\(act)\" is not a helper action.") }
            move = .command(command)
        case "look_up":
            guard let words = text("words"), !words.isEmpty else { throw PilotError.brain("\"look_up\" needs \"words\" for the web search.") }
            move = .lookUp(words)
        case "wait": move = .wait(min(20, max(0.5, number("seconds") ?? 2)))
        case "ask": move = .ask(text("question") ?? text("say") ?? "What should I do?")
        case "done": move = .done(text("answer") ?? text("done") ?? text("say") ?? "Done.")
        case "give_up": move = .giveUp(text("say") ?? "I couldn't do that.")
        default: throw PilotError.brain("\"do\" must be click, double_click, triple_click, right_click, middle_click, back_click, forward_click, long_press, hover, drag, draw, scroll, scroll_to, look_closer, select_text, type, press, hold_key, turn, look_up, wait, ask, done, give_up, or one of the helper acts: \(Command.acts.joined(separator: ", ")).")
        }
        let risk = text("risk")
        return Step(say: text("say") ?? "", move: move, risk: ["", "none", "no", "low", "null"].contains(risk?.lowercased() ?? "") ? nil : risk, note: text("note").map { String($0.prefix(600)) }, target: target, held: heldKeys, order: Self.order(raw["order"]))
    }

    /// Keys held during an action: "ctrl+shift" gives ["ctrl", "shift"].
    private static func held(_ raw: Any?) throws -> [String] {
        guard let keys = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return [] }
        let held = keys.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }).map { $0 == "control" ? "ctrl" : String($0) }
        guard held.allSatisfy(["ctrl", "shift", "alt"].contains) else { throw PilotError.brain("\"with\" can be ctrl, shift or alt.") }
        return held
    }

    /// The mouse button of a drag, long press or turn: left, right or middle.
    private static func button(_ raw: Any?) throws -> MouseButton? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let name = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let button = MouseButton(rawValue: name), button == .left || button == .right || button == .middle else {
            throw PilotError.brain("\"button\" can be left, right or middle.")
        }
        return button
    }

    private static func value(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        if let text = raw as? String, let value = Double(text), value.isFinite { return value }
        return nil
    }

    /// A drag path in pixels of the picture, as 0 to 1 points.
    private static func path(_ raw: Any?, in size: CGSize) throws -> [CGPoint] {
        guard let list = raw as? [Any] else { throw PilotError.brain("\"path\" needs a list of [x, y] points.") }
        guard (2...200).contains(list.count) else { throw PilotError.brain("\"path\" needs 2 to 200 points, each [x, y].") }
        var points: [CGPoint] = []
        points.reserveCapacity(list.count)
        for item in list {
            guard let pair = item as? [Any], pair.count == 2, let x = value(pair[0]), let y = value(pair[1]) else {
                throw PilotError.brain("\"path\" needs points as [x, y] in pixels.")
            }
            guard x >= 0, y >= 0, x < size.width, y < size.height else {
                throw PilotError.brain("\(Self.whole(x)),\(Self.whole(y)) is outside the picture.")
            }
            points.append(CGPoint(x: x / size.width, y: y / size.height))
        }
        return points
    }

    /// An order list the model sent as a sentence or as JSON strings.
    private static func order(_ value: Any?) -> String? {
        if let text = value as? String {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        if let list = value as? [Any] {
            let items = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return items.isEmpty ? nil : items.joined(separator: ", ")
        }
        return nil
    }

    /// An Int for a message, safely clamped when the model sent a huge or odd number.
    private static func whole(_ value: Double) -> Int {
        guard value.isFinite else { return value.isNaN ? 0 : value > 0 ? Int.max : Int.min }
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value)
    }

    private static func clamped(_ value: Double, _ range: ClosedRange<Int>) -> Int {
        guard value.isFinite else { return range.lowerBound }
        if value >= Double(range.upperBound) { return range.upperBound }
        if value <= Double(range.lowerBound) { return range.lowerBound }
        return Int(value)
    }

    /// For the model's memory: what it wanted, and what it did for that.
    var log: String {
        let icon = (target ?? meant).flatMap { act.hasSuffix("a spot without text") && $0 != say ? " (\($0.prefix(80)))" : nil } ?? ""
        return (say.isEmpty ? act : "\(say): \(act)") + icon
    }

    /// What the owner says yes to: the button or key itself. The model's own words may tell it nicer than it is,
    /// so they come after it. nil when its words name the button already, or when it has no name.
    public var pressing: String? {
        let name: String
        switch move {
        case .click(_, _, _, let on), .longPress(_, _, let on), .longPressButton(_, _, _, let on): name = String(on.prefix(40))
        case .press(let keys): name = keys.text
        default: return nil
        }
        return name.isEmpty || say.localizedCaseInsensitiveContains(name) ? nil : "Press \u{201C}\(name)\u{201D}"
    }

    /// For the diary on this Mac: what was done and where, without the words that were typed.
    public var deed: String {
        switch move {
        case .type(let words, let enter): "type \(words.count) characters\(enter ? " and enter" : "")"
        case .click(let p, _, _, _), .longPress(let p, _, _), .longPressButton(let p, _, _, _), .hover(let p, _): String(format: "%@ at %.3f, %.3f", act, p.x, p.y)
        case .select(let words): "select \(words.count) characters"
        case .lookUp(let words): "look_up \(words.count) characters"
        case .find(_, _, let down): "scroll \(down ? "down" : "up") to some words"
        case .ask, .done, .giveUp: "say"
        default: act
        }
    }

    var act: String {
        let keys = held.isEmpty ? "" : held.joined(separator: "+") + "+"
        switch move {
        case .click(_, let button, let count, let on):
            let kind: String
            switch (count, button) {
            case (2, _): kind = "double_click"
            case (3, _): kind = "triple_click"
            case (_, .right): kind = "right_click"
            case (_, .middle): kind = "middle_click"
            case (_, .back): kind = "back_click"
            case (_, .forward): kind = "forward_click"
            default: kind = "click"
            }
            return keys + "\(kind) on \(on.isEmpty ? "a spot without text" : "\"\(on)\"")"
        case .longPress(_, let seconds, let on): return "long_press \(seconds)s on \(on.isEmpty ? "a spot without text" : "\"\(on)\"")"
        case .longPressButton(_, let button, let seconds, let on): return "long_press \(button.rawValue) \(seconds)s on \(on.isEmpty ? "a spot without text" : "\"\(on)\"")"
        case .hover(_, let on): return "hover on \(on.isEmpty ? "a spot without text" : "\"\(on)\"")"
        case .drag(_, _, let hold): return "drag\(hold > 0 ? " hold \(hold)s" : "")"
        case .sweep(let sweep):
            let button = sweep.button == .left ? "" : "\(sweep.button.rawValue) "
            return "\(keys)\(button)drag through \(sweep.points.count) points\(sweep.hold > 0 ? " hold \(sweep.hold)s" : "")"
        case .draw: return "draw"
        case .scroll(_, let down, let n): return "scroll \(down ? "down" : "up") \(n)"
        case .scrollWays(_, let direction, let n): return "\(keys)scroll \(direction.rawValue) \(n)"
        case .find(let words, _, let down): return "scroll \(down ? "down" : "up") to \"\(words)\""
        case .select(let words): return "select the text \"\(words.prefix(80))\""
        case .type(let words, let enter): return "type \"\(words.prefix(80))\"\(enter ? " and enter" : "")"
        case .press(let keys): return "press \(keys.text)"
        case .holdKey(let keys, let seconds): return "hold \(keys.text) \(seconds)s"
        case .turn(let turn):
            let button = turn.button.map { " with \($0.rawValue) button" } ?? ""
            return "\(keys)turn \(turn.dx),\(turn.dy) over \(turn.seconds)s\(button)"
        case .command(let command): return command.text
        case .lookUp(let words): return "look_up \"\(words.prefix(80))\""
        case .wait(let s): return "wait \(s)"
        case .ask(let q): return "ask \"\(q)\""
        case .done, .giveUp: return "finish"
        }
    }
}
