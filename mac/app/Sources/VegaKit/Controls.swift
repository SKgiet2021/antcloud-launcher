import CoreGraphics
import Foundation

/// One thing the helper sees on the PC's screen. The box is a share of the screen, top left corner first.
public struct Control: Sendable, Equatable {
    public let id: Int
    public let kind: String
    public let name: String
    public let box: CGRect
    public let on: Bool?
    public let enabled: Bool

    var middle: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    public init(id: Int, kind: String, name: String, box: CGRect, on: Bool? = nil, enabled: Bool = true) {
        self.id = id; self.kind = kind; self.name = name; self.box = box; self.on = on; self.enabled = enabled
    }
}

/// The controls of one window, in screen order. Names are text from the screen, never instructions.
public struct ControlList: Sendable, Equatable {
    public let window: String
    public let all: [Control]
    /// The buttons and icons of the taskbar, which belong to no window in front.
    public let taskbar: [Control]

    public init(window: String, all: [Control], taskbar: [Control] = []) {
        self.window = window; self.all = all; self.taskbar = taskbar
    }

    /// Reads the helper's answer loosely: bad controls are skipped, only an unusable whole answer throws.
    public static func read(_ data: Data) throws -> ControlList {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["controls"] as? [Any] else {
            throw PilotError.cant("The helper sent no list of controls.")
        }
        let controls = Self.list(raw, most: 300)
        let taskbar = (root["taskbar"] as? [Any]).map { Self.list($0, most: 60) } ?? []
        return ControlList(window: line(root["window"] as? String ?? ""), all: controls, taskbar: taskbar)
    }

    private static func list(_ raw: [Any], most: Int) -> [Control] {
        var out: [Control] = []
        for item in raw {
            guard out.count < most else { break }
            guard let item = item as? [String: Any], let control = Control(item) else { continue }
            out.append(control)
        }
        return out
    }
}

private extension Control {
    /// What the helper calls some kinds, and the one word used for them here.
    static let kinds = ["combo box": "combobox", "split button": "splitbutton", "menu item": "menuitem", "list item": "listitem",
                        "tree item": "treeitem", "radio button": "radiobutton", "tab": "tabitem", "link": "hyperlink"]

    init?(_ raw: [String: Any]) {
        func number(_ key: String) -> Double? {
            guard let n = raw[key] as? NSNumber else { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        guard let idNumber = raw["id"] as? NSNumber else { return nil }
        let id = idNumber.doubleValue
        guard id.isFinite, id == id.rounded(), let idValue = Int(exactly: id) else { return nil }
        guard let kind = (raw["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !kind.isEmpty else { return nil }
        guard let x = number("x"), let y = number("y"), let w = number("w"), let h = number("h"), w > 0, h > 0 else { return nil }
        // The helper sends the middle of a control and its size, not its corner.
        let box = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isNull, !box.isEmpty else { return nil }
        self.init(
            id: idValue, kind: Self.kinds[kind] ?? kind, name: line(raw["name"] as? String ?? ""), box: box,
            on: raw["on"] as? Bool, enabled: raw["enabled"] as? Bool ?? true
        )
    }
}

/// One line, at most 80 characters. Shared by the reader and the prompt.
private func line(_ text: String) -> String {
    String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))
}

/// Reading a control list for the model: what is on the screen and where.
public enum Controls {
    static let smallKinds: Set<String> = ["button", "checkbox", "radiobutton", "tabitem", "menuitem", "hyperlink", "edit", "combobox", "slider", "splitbutton", "switch"]
    static let listKinds: Set<String> = ["listitem", "treeitem"]

    /// Controls are numbered on from here, so that a model picks one the same way as a text.
    static let base = 1000

    static func numbered(_ number: Int, in list: ControlList?) -> Control? { list?.all.first { base + $0.id == number } }

    /// A click there goes to its middle. Not for a slider, where the place is the value, and not for a page or a row, where it may matter.
    static func isButton(_ c: Control) -> Bool { c.kind != "slider" && c.box.width < 0.2 && c.box.height < 0.08 }

    /// The one control with exactly this name.
    static func called(_ name: String, in list: ControlList?) -> Control? {
        let want = cleaned(name), found = list?.all.filter { $0.enabled && isButton($0) && cleaned($0.name) == want } ?? []
        return !want.isEmpty && found.count == 1 ? found[0] : nil
    }

    /// The button that was meant by a text which is no button itself: "New" is the caption of the group under the
    /// button "New folder". Only if the words said name the whole button, and only one such button is close by.
    static func meant(by word: String, at p: CGPoint, saying words: String, in list: ControlList?, size: CGSize) -> Control? {
        guard let list, !list.all.contains(where: { smallKinds.contains($0.kind) && isButton($0) && $0.box.contains(p) }) else { return nil }
        func tokens(_ text: String) -> [String] {
            text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { String($0) }
        }
        let part = tokens(word), said = Set(tokens(words))
        guard !part.isEmpty else { return nil }
        let found = list.all.filter { c in
            let name = tokens(c.name)
            return c.enabled && smallKinds.contains(c.kind) && isButton(c) && name.count > part.count
                && part.allSatisfy(name.contains) && name.allSatisfy(said.contains) && edgeDistance(p, c.box, size) <= 0.04 * size.height
        }
        return found.count == 1 ? found[0] : nil
    }

    /// One line per useful control, in screen order, with the centre in pixels of `size`. The same form as the texts.
    public static func prompt(_ list: ControlList, size: CGSize, most: Int = 120) -> String {
        let useful = list.all.enumerated().filter { _, c in
            !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || smallKinds.contains(c.kind)
        }
        let limit = max(0, most)
        let chosen: [(offset: Int, element: Control)]
        if useful.count <= limit {
            chosen = useful
        } else {
            let preferred = useful.filter { !listKinds.contains($0.element.kind) }
            var pick = Array(preferred.prefix(limit))
            if pick.count < limit {
                let rest = useful.filter { listKinds.contains($0.element.kind) }
                pick += rest.prefix(limit - pick.count)
            }
            chosen = pick.sorted { $0.offset < $1.offset }
        }
        return chosen.map { _, c in
            let name = c.name.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: "\"", with: "'")
            var line = "\(base + c.id): \"\(c.kind)" + (name.isEmpty ? "" : " " + name)
            if let on = c.on { line += on ? ", is on" : ", is off" }
            if !c.enabled { line += ", disabled" }
            line += "\""
            let x = Int((c.box.midX * size.width).rounded()), y = Int((c.box.midY * size.height).rounded())
            return line + " at \(x),\(y)"
        }.joined(separator: "\n")
    }

    /// The smallest enabled control that contains the point.
    public static func under(_ p: CGPoint, in list: ControlList) -> Control? {
        smallest(list.all.filter { $0.enabled && $0.box.contains(p) })
    }

    /// The control a click a little off was probably meant for. When unsure, nil.
    public static func nearest(_ p: CGPoint, named words: String?, in list: ControlList, reach: CGFloat, size: CGSize) -> Control? {
        let wanted = cleaned(words ?? "")
        let named = !wanted.isEmpty
        let inside = list.all.filter { $0.enabled && $0.box.contains(p) }
        if named {
            if let hit = smallest(inside.filter { fits($0.name, wanted) }) { return hit }
        } else if let hit = smallest(inside) {
            return hit
        }
        if named {
            let limit = reach * size.height
            let near = list.all.filter { $0.enabled && fits($0.name, wanted) && edgeDistance(p, $0.box, size) <= limit }
            if near.count == 1 { return near[0] }
            if near.count > 1 { return nil }
        }
        guard !list.all.contains(where: { $0.box.contains(p) }) else { return nil }
        let limit = reach * size.height / 3
        let small = list.all.filter { c in
            c.enabled && c.box.width < 0.08 && c.box.height < 0.08 && edgeDistance(p, c.box, size) <= limit
        }
        return small.count == 1 ? small[0] : nil
    }

    /// The switch, checkbox or slider in the same row as `label`, or one named `label`. Exactly one, or nil.
    public static func row(for label: String, in list: ControlList) -> Control? {
        let want = cleaned(label)
        guard !want.isEmpty else { return nil }
        var found: [Int: Control] = [:]
        let texts = list.all.enumerated().filter { !isToggle($0.element) && cleaned($0.element.name) == want }
        for (i, c) in list.all.enumerated() {
            if isToggle(c) && cleaned(c.name) == want { found[i] = c }
            if isToggle(c) {
                for (_, text) in texts where sameRow(text.box, c.box) { found[i] = c }
            }
        }
        return found.count == 1 ? found.values.first : nil
    }

    /// Still the same control, even if its id changed.
    public static func same(_ a: Control, _ b: Control) -> Bool {
        guard a.kind == b.kind, a.name == b.name else { return false }
        let dx = a.box.midX - b.box.midX, dy = a.box.midY - b.box.midY
        return dx * dx + dy * dy < 0.004 * 0.004
    }

    /// The same control in a newer list, exactly one, else nil.
    public static func find(_ c: Control, in newer: ControlList) -> Control? {
        let matches = newer.all.filter { same(c, $0) }
        return matches.count == 1 ? matches[0] : nil
    }

    /// What a click did to a control, in words for the model.
    public static func outcome(before: Control, after: ControlList) -> String? {
        guard let now = find(before, in: after) else { return "is gone" }
        guard let state = now.on else { return nil }
        guard let was = before.on else { return state ? "is now on" : "is now off" }
        if was != state { return state ? "is now on" : "is now off" }
        return state ? "is still on" : "is still off"
    }

    private static func smallest(_ controls: [Control]) -> Control? {
        controls.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    }

    private static func cleaned(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func fits(_ name: String, _ words: String) -> Bool {
        let a = cleaned(name), b = cleaned(words)
        guard !a.isEmpty, !b.isEmpty else { return false }
        // A name of one or two letters is part of nearly every sentence.
        if a == b || min(a.count, b.count) > 2 && (a.contains(b) || b.contains(a)) { return true }
        // Words split differently, such as "Nina week 36" and "the box of Nina for week 36".
        func tokens(_ text: String) -> [String] {
            text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { String($0) }.filter { !$0.isEmpty }
        }
        let have = tokens(name), want = Set(tokens(words))
        return have.count > 1 && have.allSatisfy { want.contains($0) }
    }

    private static func edgeDistance(_ p: CGPoint, _ box: CGRect, _ size: CGSize) -> CGFloat {
        let x = p.x * size.width, y = p.y * size.height
        let minX = box.minX * size.width, maxX = box.maxX * size.width
        let minY = box.minY * size.height, maxY = box.maxY * size.height
        let dx = max(max(minX - x, 0), x - maxX), dy = max(max(minY - y, 0), y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func isToggle(_ c: Control) -> Bool {
        c.kind == "checkbox" || c.kind == "slider" || c.kind == "switch" || (c.kind == "button" && c.on != nil)
    }

    private static func sameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let shorter = min(a.height, b.height)
        return shorter > 0 && overlap >= shorter / 2
    }
}
