import Foundation

/// How the simulator reads key positions. It follows the Mac's physical keyboard.
public enum KeyboardLayout: String, Sendable { case us, jis }

/// One key press: a USB HID keyboard usage (page 7), with or without Shift.
public struct KeyStroke: Equatable, Sendable {
    public let usage: UInt32
    public let shift: Bool
    public init(_ usage: UInt32, shift: Bool = false) { self.usage = usage; self.shift = shift }
}

public enum HIDKeys {
    public static let leftControl: UInt32 = 0xe0, leftShift: UInt32 = 0xe1, leftAlt: UInt32 = 0xe2, leftCommand: UInt32 = 0xe3
    public static let v: UInt32 = 0x19

    /// Named keys as `TerminalInput` reports them.
    public static func usage(forKey name: String) -> UInt32? {
        ["return": 0x28, "escape": 0x29, "backspace": 0x2a, "tab": 0x2b, "delete": 0x4c, "right": 0x4f, "left": 0x50,
         "down": 0x51, "up": 0x52, "home": 0x4a, "end": 0x4d, "pageup": 0x4b, "pagedown": 0x4e][name]
    }

    /// The key that types `character`, or nil when the layout has no key for it (send it as a paste).
    public static func stroke(for character: Character, layout: KeyboardLayout) -> KeyStroke? {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1, scalar.isASCII else { return nil }
        let c = UInt32(scalar.value)
        switch c {
        case 0x61...0x7a: return KeyStroke(0x04 + c - 0x61)
        case 0x41...0x5a: return KeyStroke(0x04 + c - 0x41, shift: true)
        case 0x31...0x39: return KeyStroke(0x1e + c - 0x31)
        case 0x30: return KeyStroke(0x27)
        case 0x20: return KeyStroke(0x2c)
        case 0x0a, 0x0d: return KeyStroke(0x28)
        case 0x09: return KeyStroke(0x2b)
        default: return (layout == .us ? us : jis)[character]
        }
    }

    private static let us: [Character: KeyStroke] = [
        "-": KeyStroke(0x2d), "=": KeyStroke(0x2e), "[": KeyStroke(0x2f), "]": KeyStroke(0x30), "\\": KeyStroke(0x31),
        ";": KeyStroke(0x33), "'": KeyStroke(0x34), "`": KeyStroke(0x35), ",": KeyStroke(0x36), ".": KeyStroke(0x37), "/": KeyStroke(0x38),
        "!": KeyStroke(0x1e, shift: true), "@": KeyStroke(0x1f, shift: true), "#": KeyStroke(0x20, shift: true), "$": KeyStroke(0x21, shift: true),
        "%": KeyStroke(0x22, shift: true), "^": KeyStroke(0x23, shift: true), "&": KeyStroke(0x24, shift: true), "*": KeyStroke(0x25, shift: true),
        "(": KeyStroke(0x26, shift: true), ")": KeyStroke(0x27, shift: true), "_": KeyStroke(0x2d, shift: true), "+": KeyStroke(0x2e, shift: true),
        "{": KeyStroke(0x2f, shift: true), "}": KeyStroke(0x30, shift: true), "|": KeyStroke(0x31, shift: true), ":": KeyStroke(0x33, shift: true),
        "\"": KeyStroke(0x34, shift: true), "~": KeyStroke(0x35, shift: true), "<": KeyStroke(0x36, shift: true), ">": KeyStroke(0x37, shift: true),
        "?": KeyStroke(0x38, shift: true),
    ]
    /// JIS: 0x87 is the ろ key, 0x89 the ¥ key, 0x32 the む key.
    private static let jis: [Character: KeyStroke] = [
        "-": KeyStroke(0x2d), "^": KeyStroke(0x2e), "@": KeyStroke(0x2f), "[": KeyStroke(0x30), "]": KeyStroke(0x32),
        ";": KeyStroke(0x33), ":": KeyStroke(0x34), ",": KeyStroke(0x36), ".": KeyStroke(0x37), "/": KeyStroke(0x38),
        "!": KeyStroke(0x1e, shift: true), "\"": KeyStroke(0x1f, shift: true), "#": KeyStroke(0x20, shift: true), "$": KeyStroke(0x21, shift: true),
        "%": KeyStroke(0x22, shift: true), "&": KeyStroke(0x23, shift: true), "'": KeyStroke(0x24, shift: true), "(": KeyStroke(0x25, shift: true),
        ")": KeyStroke(0x26, shift: true), "=": KeyStroke(0x2d, shift: true), "~": KeyStroke(0x2e, shift: true), "`": KeyStroke(0x2f, shift: true),
        "{": KeyStroke(0x30, shift: true), "}": KeyStroke(0x32, shift: true), "+": KeyStroke(0x33, shift: true), "*": KeyStroke(0x34, shift: true),
        "<": KeyStroke(0x36, shift: true), ">": KeyStroke(0x37, shift: true), "?": KeyStroke(0x38, shift: true),
        "_": KeyStroke(0x87, shift: true), "|": KeyStroke(0x89, shift: true),
    ]
}
