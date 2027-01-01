import CoreGraphics
import Foundation

/// Lists a page draws itself: which entries stand stacked at a box, which one is wanted,
/// what the box already holds as chips, and what a fresh view shows after a choice.
enum AgentPickList {
    enum Choice: Equatable {
        case one(AgentMark)
        case several([AgentMark])
        case none
    }

    // MARK: Entries

    /// The entry kind of a control or a mark, nil for anything that is no list entry.
    static func entryKind(_ raw: String) -> String? {
        let kind = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kind.isEmpty else { return nil }
        if kind == "text" { return "text" }
        if kind == "list" { return "list" }
        if kind.contains("listitem") || kind.contains("list item") || kind.contains("treeitem") || kind.contains("tree item") {
            return "list"
        }
        if kind.contains("menuitem") || kind.contains("menu item") || kind == "menu" { return "menu" }
        if kind.contains("hyperlink") || kind == "link" || kind.contains("link control") { return "link" }
        if kind == "option" || kind.contains("list option") || kind.contains("listoption") { return "option" }
        if kind.contains("cell") || kind.contains("dataitem") || kind.contains("data item") { return "cell" }
        return nil
    }

    /// Controls that are entries of a list, never the list container itself.
    private static func controlEntryKind(_ raw: String) -> String? {
        let kind = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if kind == "list" || kind.contains("listcontrol") || kind.contains("list control") || kind.contains("listview") { return nil }
        if kind == "option" || kind.contains("list option") || kind.contains("listoption") { return "option" }
        return entryKind(kind)
    }

    /// An entry of a list by its kind. Words, links and cells stand anywhere on a page.
    static func surelyEntry(_ mark: AgentMark) -> Bool {
        ["list", "option", "menu"].contains(entryKind(mark.kind) ?? "")
    }

    static func displayName(_ mark: AgentMark) -> String {
        AgentEyes.cleanName(AgentEyes.plain(mark.name))
    }

    private static func synthetic(_ control: Control, kind: String) -> AgentMark {
        AgentMark(number: -abs(control.id) - 1, kind: kind, name: AgentEyes.cleanName(control.name), box: control.box)
    }

    /// All entry marks in the view, including list controls the marks do not cover yet.
    static func entryMarks(in view: AgentView) -> [AgentMark] {
        var out: [AgentMark] = []
        for m in view.marks {
            guard entryKind(m.kind) != nil, !m.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out.append(m)
        }
        if let list = view.sight.controls {
            for c in list.all where c.enabled && !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let kind = controlEntryKind(c.kind) else { continue }
                let covered = out.contains { m in
                    (AgentSamePlace.samePlace(m.box, c.box) || AgentHand.sameBox(m.box, c.box))
                        && AgentHand.same(displayName(m), AgentEyes.cleanName(c.name))
                }
                if covered { continue }
                out.append(synthetic(c, kind: kind))
            }
        }
        return out
    }

    private static func existed(_ m: AgentMark, in old: AgentView) -> Bool {
        let name = AgentHand.clean(displayName(m))
        if old.marks.contains(where: { o in
            AgentHand.clean(AgentEyes.plain(o.name)) == name
                && (AgentHand.sameBox(o.box, m.box) || AgentSamePlace.samePlace(o.box, m.box))
        }) { return true }
        return entryMarks(in: old).contains { o in
            AgentHand.clean(displayName(o)) == name
                && (AgentHand.sameBox(o.box, m.box) || AgentSamePlace.samePlace(o.box, m.box))
        }
    }

    /// The stacked entries above or below the box. With `appearedSince`, only entries that were not in the older view.
    static func entries(in view: AgentView, around box: AgentMark, appearedSince old: AgentView?, minCount: Int) -> [AgentMark] {
        let reach = min(0.16, max(0.08, 2 * box.box.height))
        let all = entryMarks(in: view).filter { m in
            // Opening the list can give the box's old number to a row.
            guard !AgentHand.sameBox(m.box, box.box), !box.box.contains(m.middle) else { return false }
            guard m.box.maxX > box.box.minX && m.box.minX < box.box.maxX else { return false }
            guard m.box.midY < box.box.minY || m.box.midY > box.box.maxY else { return false }
            if let old, existed(m, in: old) { return false }
            return true
        }
        func stack(below: Bool) -> [AgentMark] {
            func gap(_ m: AgentMark) -> CGFloat {
                below ? m.box.minY - box.box.maxY : box.box.minY - m.box.maxY
            }
            let side = all.filter { ($0.box.midY > box.box.midY) == below }.sorted { gap($0) < gap($1) }
            guard let first = side.first, gap(first) <= reach else { return [] }
            var rows = [first]
            for next in side.dropFirst() {
                let last = rows[rows.count - 1]
                let step = below ? next.box.minY - last.box.maxY : last.box.minY - next.box.maxY
                let allowed = max(0.05, 1.6 * min(last.box.height, next.box.height))
                if step >= -0.035, step <= allowed { rows.append(next) }
            }
            return below ? rows : rows.reversed()
        }
        let below = stack(below: true)
        let above = stack(below: false)
        let rows = below + above
        guard rows.count >= max(1, minCount) else { return [] }
        var unique: [AgentMark] = []
        for row in rows where !unique.contains(where: { r in
            AgentHand.same(displayName(r), displayName(row)) && AgentSamePlace.samePlace(r.box, row.box)
        }) {
            unique.append(row)
        }
        return unique
    }

    /// The same entry in a newer view: the same name at the same place, never a neighbour.
    static func stillThere(_ entry: AgentMark, in view: AgentView, around box: AgentMark) -> AgentMark? {
        let key = AgentHand.clean(displayName(entry))
        let rows = entries(in: view, around: box, appearedSince: nil, minCount: 1)
        return rows.first { m in
            AgentHand.clean(displayName(m)) == key
                && (AgentSamePlace.samePlace(m.box, entry.box) || AgentHand.sameBox(m.box, entry.box))
        }
    }

    /// Exact name first, else the single entry whose name starts with the wanted words. Never a guess.
    static func bestMatch(_ wanted: String, in entries: [AgentMark]) -> Choice {
        let key = AgentHand.clean(wanted)
        guard !key.isEmpty else { return .none }
        func name(_ e: AgentMark) -> String { AgentHand.clean(displayName(e)) }
        let exact = entries.filter { name($0) == key }
        if exact.count == 1 { return .one(exact[0]) }
        if exact.count > 1 { return .several(exact) }
        let prefix = entries.filter { e in
            let n = name(e)
            guard n.hasPrefix(key) else { return false }
            // Size 12 is not size 120 or 12.5.
            if key.last?.isNumber == true {
                let tail = n.dropFirst(key.count)
                if tail.first?.isNumber == true { return false }
                if tail.first == "." || tail.first == ",", tail.dropFirst().first?.isNumber == true { return false }
            }
            return true
        }
        if prefix.count == 1 { return .one(prefix[0]) }
        if prefix.count > 1 { return .several(prefix) }
        return .none
    }

    // MARK: Search field and scrolling

    private static func fieldKind(_ raw: String) -> Bool {
        let k = raw.lowercased()
        return k.contains("edit") || k.contains("textbox") || k.contains("text box") || k.contains("text field")
            || k.contains("textfield") || k.contains("search") || k == "field" || k.contains("combobox") || k.contains("combo box")
            || k.contains("document")
    }

    private static func searchNamed(_ name: String) -> Bool {
        let k = name.lowercased()
        return k.contains("search") || k.contains("filter") || k.contains("find") || k.contains("type to")
    }

    /// A search field that belongs to the open list, beside or inside its rows.
    /// When we saw the page before opening the list, leave its own search box alone.
    static func searchField(in view: AgentView, box: AgentMark, entries rows: [AgentMark], since old: AgentView? = nil) -> AgentMark? {
        guard !rows.isEmpty else { return nil }
        var band = box.box
        for row in rows { band = band.union(row.box) }
        band = band.insetBy(dx: -0.04, dy: -0.04)
        var fields: [AgentMark] = []
        for m in view.marks {
            let searchText = m.kind.lowercased() == "text" && searchNamed(m.name)
            guard fieldKind(m.kind) || searchText, !AgentHand.sameBox(m.box, box.box), !box.box.contains(m.middle) else { continue }
            fields.append(m)
        }
        if let list = view.sight.controls {
            for c in list.all where c.enabled && fieldKind(c.kind) {
                guard !AgentHand.sameBox(c.box, box.box), !box.box.contains(c.middle) else { continue }
                let covered = fields.contains { m in AgentSamePlace.samePlace(m.box, c.box) }
                if !covered { fields.append(synthetic(c, kind: "field")) }
            }
        }
        let inside = fields.filter { m in
            guard m.box.intersects(band) || band.contains(m.middle) else { return false }
            guard m.box.maxX > box.box.minX && m.box.minX < box.box.maxX else { return false }
            guard !rows.contains(where: { AgentSamePlace.samePlace($0.box, m.box) }) else { return false }
            if let old {
                if old.marks.contains(where: { AgentSamePlace.samePlace($0.box, m.box) }) { return false }
                if old.sight.controls?.all.contains(where: { AgentSamePlace.samePlace($0.box, m.box) }) == true { return false }
            }
            return true
        }
        let named = inside.filter { searchNamed($0.name) }
        if let hit = named.min(by: { $0.box.minY < $1.box.minY }) { return hit }
        guard old != nil else { return nil }
        return inside.min { $0.box.minY < $1.box.minY }
    }

    static func scrollPoint(entries rows: [AgentMark], box: AgentMark) -> CGPoint {
        guard !rows.isEmpty else { return CGPoint(x: box.box.midX, y: box.box.midY) }
        var union = rows[0].box
        for row in rows.dropFirst() { union = union.union(row.box) }
        return CGPoint(x: union.midX, y: union.midY)
    }

    static func signature(_ rows: [AgentMark]) -> String {
        rows.map { m in
            let x = Int((m.box.midX * 1000).rounded()), y = Int((m.box.midY * 1000).rounded())
            return "\(AgentHand.clean(displayName(m)))@\(x),\(y)"
        }.joined(separator: ";")
    }

    static func names(of rows: [AgentMark]) -> [String] {
        var out: [String] = []
        for row in rows {
            let name = displayName(row)
            guard !name.isEmpty, !out.contains(where: { AgentHand.same($0, name) }) else { continue }
            out.append(name)
        }
        return out
    }

    // MARK: A mark that is itself an entry of an open list

    private static func boxForEntry(_ entry: AgentMark, in view: AgentView) -> AgentMark? {
        var rows = entries(in: view, around: entry, appearedSince: nil, minCount: 1)
        rows.append(entry)
        let top = rows.map(\.box.minY).min() ?? entry.box.minY
        let bottom = rows.map(\.box.maxY).max() ?? entry.box.maxY
        var fields: [AgentMark] = []
        for m in view.marks where fieldKind(m.kind) {
            guard !AgentHand.sameBox(m.box, entry.box), !entry.box.contains(m.middle) else { continue }
            fields.append(m)
        }
        if let list = view.sight.controls {
            for c in list.all where c.enabled && fieldKind(c.kind) {
                guard !AgentHand.sameBox(c.box, entry.box) else { continue }
                if !fields.contains(where: { AgentSamePlace.samePlace($0.box, c.box) }) { fields.append(synthetic(c, kind: "field")) }
            }
        }
        let named = fields.filter { !searchNamed($0.name) && !$0.name.isEmpty }
        let pool = named.isEmpty ? fields.filter { !searchNamed($0.name) } : named
        let limit = max(0.2, 5 * max(entry.box.height, 0.04))
        let above = pool.filter { f in
            guard f.box.maxX > entry.box.minX && f.box.minX < entry.box.maxX else { return false }
            let gap = top - f.box.maxY
            return gap >= -0.03 && gap <= limit
        }
        if let hit = above.max(by: { $0.box.maxY < $1.box.maxY }) { return hit }
        let below = pool.filter { f in
            guard f.box.maxX > entry.box.minX && f.box.minX < entry.box.maxX else { return false }
            let gap = f.box.minY - bottom
            return gap >= -0.03 && gap <= limit
        }
        return below.min(by: { $0.box.minY < $1.box.minY })
    }

    /// A field near the rows: the box an open list hangs from.
    static func boxAbove(_ entry: AgentMark, in view: AgentView) -> AgentMark? { boxForEntry(entry, in: view) }

    /// Whether the mark is an entry of a list that stands open, and its name is the wanted one.
    static func isOpenEntry(_ mark: AgentMark, named wanted: String, in view: AgentView) -> Bool {
        guard let kind = entryKind(mark.kind) else { return false }
        guard AgentHand.same(displayName(mark), wanted) else { return false }
        let near = entries(in: view, around: mark, appearedSince: nil, minCount: 1)
        if !near.isEmpty { return true }
        if kind == "text" { return false }
        return boxForEntry(mark, in: view) != nil
    }

    // MARK: Chips already chosen in a multi-select box

    private static func isCloseGlyph(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["x", "×", "✕", "✖", "✖︎", "✖️", "╳", "remove", "close", "delete", "clear"].contains(lower) { return true }
        return lower.contains("×") || lower.contains("✕") || lower.contains("✖")
    }

    /// Names already chosen in the box as chips with an x, other than the wanted one.
    static func chosenChips(in view: AgentView, box: CGRect, excluding wanted: String) -> [String] {
        let area = box.insetBy(dx: -0.006, dy: -0.006)
        struct Item { let name: String; let box: CGRect }
        var items: [Item] = []
        let wantedKey = AgentHand.clean(wanted)
        func add(_ raw: String, _ at: CGRect) {
            let name = AgentEyes.cleanName(AgentEyes.plain(raw))
            guard !name.isEmpty else { return }
            guard name.contains(where: { $0.isLetter || $0.isNumber }) || isCloseGlyph(name) else { return }
            guard !items.contains(where: { AgentHand.same($0.name, name) && AgentSamePlace.samePlace($0.box, at) }) else { return }
            items.append(Item(name: name, box: at))
        }
        for m in view.marks {
            guard area.contains(m.middle) else { continue }
            if AgentHand.sameBox(m.box, box) && (m.kind.lowercased().contains("field") || m.kind.lowercased().contains("combo")) { continue }
            add(m.name, m.box)
        }
        if let list = view.sight.controls {
            for c in list.all where c.enabled && !c.name.isEmpty {
                guard area.contains(c.middle), !AgentHand.sameBox(c.box, box) else { continue }
                let k = c.kind.lowercased()
                if k.contains("edit") || k.contains("textbox") || k.contains("combobox") || k.contains("document") || k == "list" { continue }
                add(c.name, c.box)
            }
        }
        var chips: [String] = []
        var markers: [Item] = []
        for item in items {
            if let r = item.name.range(of: #"[×✕✖]\s*$"#, options: .regularExpression) {
                let chip = String(item.name[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !chip.isEmpty {
                    if AgentHand.clean(chip) != wantedKey, !chips.contains(where: { AgentHand.same($0, chip) }) {
                        chips.append(chip)
                    }
                    continue
                }
            }
            if isCloseGlyph(item.name) { markers.append(item) }
        }
        let others = items.filter { item in
            !isCloseGlyph(item.name) && item.name.range(of: #"[×✕✖]\s*$"#, options: .regularExpression) == nil
        }.filter { AgentHand.clean($0.name) != wantedKey }
        // Without a visible x these are only words in the box, like its label.
        guard !markers.isEmpty else { return chips }
        for other in others {
            let besideX = markers.contains { m in
                let yOverlap = min(m.box.maxY, other.box.maxY) - max(m.box.minY, other.box.minY)
                let shorter = min(m.box.height, other.box.height)
                let sameRow = shorter > 0 && yOverlap >= 0.4 * shorter
                let right = m.box.minX >= other.box.maxX - 0.02 || m.box.contains(CGPoint(x: other.box.midX, y: other.box.midY)) || AgentSamePlace.samePlace(m.box, other.box)
                return sameRow && right
            }
            if besideX, !chips.contains(where: { AgentHand.same($0, other.name) }) { chips.append(other.name) }
        }
        return chips
    }
}
