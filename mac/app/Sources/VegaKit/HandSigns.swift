import CoreGraphics
import Foundation

/// What Vega's hands are doing on the PC right now, for the overlay the person sees on the Mac.
/// Points are fractions 0 to 1 of the PC's picture, measured from its top left.
/// Typed text is never part of a sign: only how many characters, because it can be a password.
public enum HandSign: Sendable, Equatable {
    public enum Direction: Sendable, Equatable { case up, down, left, right }

    /// Her pointer glides to this point.
    case move(to: CGPoint)
    /// A mouse button goes down here.
    case press(at: CGPoint)
    /// The mouse button comes up again.
    case release(at: CGPoint)
    /// Two presses in quick succession.
    case doublePress(at: CGPoint)
    /// The wheel turns here.
    case scroll(at: CGPoint, direction: Direction)
    /// A key or shortcut goes down, named as the person reads it: "Ctrl + S", "Enter".
    case shortcut(String)
    /// Some text is typed. Only how many characters, never which.
    case typing(count: Int)
    /// Nothing is being touched now.
    case rest
}

public extension HandSign {
    static func modifierName(_ modifier: String) -> String {
        switch modifier {
        case "ctrl": "Ctrl"
        case "alt": "Alt"
        case "shift": "Shift"
        case "win": "Win"
        default: modifier.capitalized
        }
    }

    static func keyName(_ key: String) -> String {
        switch key {
        case "enter": "Enter"
        case "escape": "Esc"
        case "tab": "Tab"
        case "space": "Space"
        case "backspace": "Backspace"
        case "delete": "Delete"
        case "up": "Up"
        case "down": "Down"
        case "left": "Left"
        case "right": "Right"
        case "home": "Home"
        case "end": "End"
        case "pageup": "Page Up"
        case "pagedown": "Page Down"
        case "win": "Win"
        case "plus": "Plus"
        case "minus": "Minus"
        default: key.uppercased()
        }
    }

    /// "ctrl+shift+s" becomes "Ctrl + Shift + S". Only key names, never words that were typed.
    static func shortcutName(for keys: KeyPress) -> String {
        (keys.modifiers.map(modifierName) + [keyName(keys.key)]).joined(separator: " + ")
    }

    /// Names of keys held during a click: "Ctrl", "Shift".
    static func shortcutName(modifiers: [String]) -> String {
        modifiers.map(modifierName).joined(separator: " + ")
    }

    /// The caps her keyboard shows for a shortcut: "Ctrl + S" is ["Ctrl", "S"].
    static func caps(of name: String) -> [String] {
        name.components(separatedBy: " + ").filter { !$0.isEmpty }
    }

    /// What one stroke shows on her keyboard. A single printable character without Ctrl, Alt or Win is typing,
    /// never a cap with the letter on it: a password can be typed key by key. Named keys and real shortcuts keep
    /// their names.
    static func keyStroke(_ keys: KeyPress) -> HandSign {
        let command = keys.modifiers.contains { $0 == "ctrl" || $0 == "alt" || $0 == "win" }
        if !command, isPrintable(keys.key) { return .typing(count: 1) }
        return .shortcut(shortcutName(for: keys))
    }

    /// Whether a key is a character that may be part of a password: a letter, digit or symbol.
    static func isPrintable(_ key: String) -> Bool {
        if key == "plus" || key == "minus" { return true }
        guard key.count == 1, let character = key.first else { return false }
        return character.isASCII && character != " " && !character.isNewline
    }
}

/// The numbers behind her hands' motion, kept pure so they can be tried without a screen.
public enum HandMotion {
    public static let shortestGlide: Double = 0.18
    public static let longestGlide: Double = 0.35
    /// How quickly her pointer reaches a place when the real pointer is already there.
    public static let hurryTime: Double = 0.07
    /// The lowest share of the picture that stays free for the bar.
    public static let quietFoot: CGFloat = 0.22
    /// How far the path bows sideways: the control point sits this share of the distance off the straight line.
    public static let bend: Double = 0.12

    /// 0.18 to 0.35 seconds, longer for farther aims. Points are fractions of the picture.
    public static func glideTime(from: CGPoint, to: CGPoint) -> Double {
        let d = min(1, max(0, hypot(Double(to.x - from.x), Double(to.y - from.y)) / 0.75))
        return shortestGlide + (longestGlide - shortestGlide) * d
    }

    /// What is left of a glide once the real pointer has already reached the place.
    public static func hurry(_ remaining: Double) -> Double { min(max(0, remaining), hurryTime) }

    /// Cubic ease-in and ease-out for a time fraction 0 to 1.
    public static func ease(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    /// The control point of the bowed glide from one point to another, in the same units as the points.
    public static func control(from: CGPoint, to: CGPoint) -> CGPoint {
        let dx = Double(to.x - from.x), dy = Double(to.y - from.y)
        let d = hypot(dx, dy)
        guard d > 0 else { return from }
        // Beside the middle, so the path bows sideways by half of that.
        let side = bend * d
        return CGPoint(x: Double(from.x) + dx / 2 - dy / d * side,
                       y: Double(from.y) + dy / 2 + dx / d * side)
    }

    /// Where her pointer is at time fraction t of a glide: a slightly bowed path, eased in and out.
    public static func along(from: CGPoint, to: CGPoint, t: Double) -> CGPoint {
        let u = ease(t)
        let c = control(from: from, to: to)
        let a = (1 - u) * (1 - u), b = 2 * (1 - u) * u, d = u * u
        return CGPoint(x: a * Double(from.x) + b * Double(c.x) + d * Double(to.x),
                       y: a * Double(from.y) + b * Double(c.y) + d * Double(to.y))
    }

    /// How long a typing sign stays in sight, from its character count alone.
    public static func typingTime(count: Int) -> Double {
        min(1.4, 0.35 + 0.035 * Double(min(max(0, count), 60)))
    }

    /// A sweep is one drag along its points: one press at the start, a move along each point, one release at the end.
    public static func sweepSigns(_ points: [CGPoint]) -> [HandSign] {
        guard let first = points.first, let last = points.last else { return [] }
        return [.press(at: first)] + points.dropFirst().map { .move(to: $0) } + [.release(at: last)]
    }

    /// Where her pointer goes for a turn: a small nudge from where it was, never off the picture.
    /// dx and dy are in pixels of a picture of `size`.
    public static func nudge(from point: CGPoint, dx: Int, dy: Int, size: CGSize = CGSize(width: 1920, height: 1080)) -> CGPoint {
        let w = max(1, size.width), h = max(1, size.height)
        let x = Double(point.x) + Double(dx) / Double(w)
        let y = Double(point.y) + Double(dy) / Double(h)
        return CGPoint(x: min(0.999, max(0.001, x)), y: min(0.999, max(0.001, y)))
    }

    /// The lowest y a key cap may reach in a picture of this height, so the bar's place at the foot stays free.
    public static func freeHeight(_ height: CGFloat) -> CGFloat {
        height * (1 - quietFoot)
    }
}
