import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Mac key codes for what the PC should hear. The stream sends keys by their place on a US keyboard.
public enum Keys {
    public static let named: [String: Int] = [
        "enter": kVK_Return, "escape": kVK_Escape, "tab": kVK_Tab, "space": kVK_Space, "backspace": kVK_Delete, "delete": kVK_ForwardDelete, "insert": kVK_Help,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End,
        "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "plus": kVK_ANSI_Equal, "minus": kVK_ANSI_Minus,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    static let plain: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I,
        "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "`": kVK_ANSI_Grave, " ": kVK_Space, "\n": kVK_Return, "\t": kVK_Tab,
    ]
    static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\",
        ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]
    static let straight: [Character: String] = ["\u{2019}": "'", "\u{2018}": "'", "\u{201C}": "\"", "\u{201D}": "\"", "\u{2013}": "-", "\u{2014}": "-", "\u{2026}": "...", "\u{00A0}": " "]

    public struct Stroke: Equatable, Sendable { public let code: CGKeyCode; public let shift: Bool }

    /// nil when a letter isn't on a US keyboard.
    public static func strokes(for text: String) -> [Stroke]? {
        var all: [Stroke] = []
        for c in text.replacingOccurrences(of: "\r\n", with: "\n").flatMap({ straight[$0] ?? String($0) }) {
            if let code = plain[c] { all.append(Stroke(code: CGKeyCode(code), shift: false)) }
            else if let base = shifted[c], let code = plain[base] { all.append(Stroke(code: CGKeyCode(code), shift: true)) }
            else if let low = c.lowercased().first, c.isUppercase, let code = plain[low] { all.append(Stroke(code: CGKeyCode(code), shift: true)) }
            else { return nil }
        }
        return all
    }

    /// Shortcuts with the Windows key never reach the PC. This does the same there, on Windows 10 and 11.
    static let instead: [String: String] = {
        let half = "Drag the window's title bar to the very edge of the screen.", small = "Use the minimize button of the window."
        let find = "Press \"win\" alone, then type what you look for."
        return [
            "win+left": half, "win+right": half, "win+up": "Double-click the window's title bar.", "win+down": small, "win+d": small, "win+m": small,
            "win+z": "Only Windows 11 has these layouts, at the maximize button.", "win+tab": "Press \"alt+tab\".", "win+x": "Right-click the Start button.",
            "win+s": find, "win+q": find, "win+r": "Press \"win\" alone, then type the command.",
            "win+e": "Press \"win\" alone, then type File Explorer.", "win+i": "Press \"win\" alone, then type Settings.",
            "win+a": "Click the speech bubble right of the clock on Windows 10, the icons left of the clock on Windows 11.",
            "win+n": "Click the speech bubble right of the clock on Windows 10, the clock on Windows 11.",
            "win+v": "Press \"ctrl+v\" for the newest copy.",
        ]
    }()

    /// The stream keeps the Windows key for the person, so Start opens with Ctrl+Esc, which Windows treats the same.
    public static func press(_ keys: KeyPress) throws -> (code: CGKeyCode, modifiers: [String]) {
        if keys.key == "win", keys.modifiers.isEmpty { return (CGKeyCode(kVK_Escape), ["ctrl"]) }
        guard !keys.modifiers.contains("win"), keys.key != "win" else { throw PilotError.cant("The Windows key only works alone here. " + (instead[keys.text] ?? "Use the Start menu or the mouse.")) }
        guard let code = named[keys.key] ?? keys.key.first.flatMap({ plain[$0] }) else { throw PilotError.cant("There is no key \(keys.key).") }
        return (CGKeyCode(code), keys.modifiers)
    }
}
