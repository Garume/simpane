import Foundation

/// One thing the terminal sent us: something the user did, or a reply to a query.
public enum TerminalEvent: Equatable {
    case text(String)
    /// Bracketed paste: the whole pasted string at once.
    case paste(String)
    /// "return", "escape", "backspace", "tab", "delete", "up", "down", "left", "right",
    /// "home", "end", "pageup", "pagedown", "ctrl+x", "alt+x".
    case key(String)
    /// SGR mouse report. `x` and `y` are cells (1-based) or pixels (0-based from the grid's
    /// top-left) depending on whether mode 1016 is active. Pixels can be negative.
    case mouse(button: Int, x: Int, y: Int, released: Bool)
    /// Reply to a kitty graphics command: "OK" or an error such as "ENOENT:...".
    case graphics(id: Int, placement: Int, message: String)
    case windowPixels(width: Int, height: Int)
    case cellPixels(width: Int, height: Int)
    /// DECRPM: 1 or 3 mean the mode is set, 2 or 4 reset, 0 unknown.
    case mode(Int, Int)
    case background(UInt32)
    case focus(Bool)
    case deviceAttributes
    case quit
}

/// Turns the terminal's byte stream into events. Incomplete sequences wait for more bytes.
public struct TerminalInput {
    private var pending: [UInt8] = []
    public init() {}

    /// True while an escape sequence (or a lone ESC) is waiting for more bytes.
    public var hasPending: Bool { !pending.isEmpty }

    /// `flushEscape` resolves a trailing lone ESC as the Escape key; call it after a pause.
    public mutating func feed(_ bytes: [UInt8], flushEscape: Bool = false) -> [TerminalEvent] {
        pending += bytes
        var events: [TerminalEvent] = [], text: [UInt8] = []
        var i = 0
        let b = pending, n = b.count
        func flushText() {
            guard !text.isEmpty else { return }
            let string = String(decoding: text, as: UTF8.self)
            if case .text(let previous)? = events.last { events[events.count - 1] = .text(previous + string) }
            else { events.append(.text(string)) }
            text.removeAll(keepingCapacity: true)
        }
        scan: while i < n {
            let c = b[i]
            switch c {
            case 0x1b:
                flushText()
                guard i + 1 < n else {
                    if flushEscape { events.append(.key("escape")); i += 1 }
                    break scan
                }
                switch b[i + 1] {
                case UInt8(ascii: "["):
                    var j = i + 2
                    while j < n, !(0x40...0x7e).contains(b[j]) { j += 1 }
                    guard j < n else { break scan }
                    let body = String(decoding: b[(i + 2)..<j], as: UTF8.self), final = b[j]
                    if body == "200", final == UInt8(ascii: "~") {
                        // Bracketed paste runs to ESC [ 201 ~.
                        let end: [UInt8] = [0x1b, 0x5b, 0x32, 0x30, 0x31, 0x7e]
                        guard let range = Self.find(end, in: b, from: j + 1) else { break scan }
                        events.append(.paste(String(decoding: b[(j + 1)..<range], as: UTF8.self)))
                        i = range + end.count
                        continue scan
                    }
                    if let event = Self.csi(body, final) { events.append(event) }
                    i = j + 1
                case UInt8(ascii: "O"):
                    guard i + 2 < n else { break scan }
                    if let key = ["A": "up", "B": "down", "C": "right", "D": "left", "H": "home", "F": "end"][String(UnicodeScalar(b[i + 2]))] {
                        events.append(.key(key))
                    }
                    i += 3
                case UInt8(ascii: "_"), UInt8(ascii: "]"), UInt8(ascii: "P"):
                    // APC, OSC and DCS run to ST (ESC \). OSC may also end at BEL.
                    let kind = b[i + 1]
                    var j = i + 2, end = -1, next = -1
                    while j < n {
                        if b[j] == 0x1b, j + 1 < n, b[j + 1] == UInt8(ascii: "\\") { end = j; next = j + 2; break }
                        if b[j] == 0x07, kind == UInt8(ascii: "]") { end = j; next = j + 1; break }
                        j += 1
                    }
                    guard end >= 0 else { break scan }
                    let body = String(decoding: b[(i + 2)..<end], as: UTF8.self)
                    if kind == UInt8(ascii: "_"), let event = Self.graphics(body) { events.append(event) }
                    if kind == UInt8(ascii: "]"), let event = Self.osc(body) { events.append(event) }
                    i = next
                case 0x1b:
                    events.append(.key("escape")); i += 1
                default:
                    let next = b[i + 1]
                    if (0x20...0x7e).contains(next) { events.append(.key("alt+" + String(UnicodeScalar(next)))) }
                    i += 2
                }
            case 0x1d: flushText(); events.append(.quit); i += 1
            case 0x0d, 0x0a: flushText(); events.append(.key("return")); i += 1
            case 0x09: flushText(); events.append(.key("tab")); i += 1
            case 0x7f, 0x08: flushText(); events.append(.key("backspace")); i += 1
            case 0x00...0x1a:
                flushText()
                events.append(.key("ctrl+" + String(UnicodeScalar(c == 0 ? 0x20 : c + 0x60)))); i += 1
            case 0x1c, 0x1e, 0x1f: i += 1
            default:
                // A UTF-8 sequence that is cut off at the end of the buffer waits for the rest.
                let length = c < 0x80 ? 1 : c >= 0xf0 ? 4 : c >= 0xe0 ? 3 : c >= 0xc0 ? 2 : 1
                guard i + length <= n else { break scan }
                text += b[i..<(i + length)]; i += length
            }
        }
        flushText()
        pending = Array(b[i...])
        return events
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8], from start: Int) -> Int? {
        guard haystack.count >= needle.count, start <= haystack.count - needle.count else { return nil }
        for i in start...(haystack.count - needle.count) where haystack[i] == needle[0] {
            if Array(haystack[i..<(i + needle.count)]) == needle { return i }
        }
        return nil
    }

    private static func csi(_ body: String, _ final: UInt8) -> TerminalEvent? {
        let f = Character(UnicodeScalar(final))
        if body.hasPrefix("<"), f == "M" || f == "m" {
            let p = body.dropFirst().split(separator: ";").compactMap { Int($0) }
            guard p.count == 3 else { return nil }
            return .mouse(button: p[0], x: p[1], y: p[2], released: f == "m")
        }
        if body.hasPrefix("?") {
            if f == "c" { return .deviceAttributes }
            if f == "y", body.hasSuffix("$") {
                let p = body.dropFirst().dropLast().split(separator: ";").compactMap { Int($0) }
                return p.count == 2 ? .mode(p[0], p[1]) : nil
            }
            return nil
        }
        let p = body.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        switch f {
        case "I" where body.isEmpty: return .focus(true)
        case "O" where body.isEmpty: return .focus(false)
        case "A": return .key("up")
        case "B": return .key("down")
        case "C": return .key("right")
        case "D": return .key("left")
        case "H": return .key("home")
        case "F": return .key("end")
        case "Z": return .key("shift+tab")
        case "~":
            return [1: "home", 3: "delete", 4: "end", 5: "pageup", 6: "pagedown"][p.first ?? 0].map { .key($0) }
        case "t" where p.count == 3 && p[0] == 4: return .windowPixels(width: p[2], height: p[1])
        case "t" where p.count == 3 && p[0] == 6: return .cellPixels(width: p[2], height: p[1])
        default: return nil
        }
    }

    /// `Gi=2,p=1;OK`
    private static func graphics(_ body: String) -> TerminalEvent? {
        guard body.hasPrefix("G") else { return nil }
        let parts = body.dropFirst().split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        var id = 0, placement = 0
        for pair in (parts.first ?? "").split(separator: ",") {
            let kv = pair.split(separator: "=")
            guard kv.count == 2, let value = Int(kv[1]) else { continue }
            if kv[0] == "i" { id = value } else if kv[0] == "p" { placement = value }
        }
        return .graphics(id: id, placement: placement, message: parts.count > 1 ? String(parts[1]) : "")
    }

    /// `11;rgb:1a1a/1b1b/2626`
    private static func osc(_ body: String) -> TerminalEvent? {
        guard body.hasPrefix("11;rgb:") else { return nil }
        let channels = body.dropFirst(7).split(separator: "/").compactMap { part -> UInt32? in
            guard let value = UInt32(part, radix: 16), !part.isEmpty else { return nil }
            // Scale 1 to 4 hex digits to 8 bits.
            let bits = UInt32(part.count * 4)
            return bits >= 8 ? value >> (bits - 8) : value << (8 - bits)
        }
        guard channels.count == 3 else { return nil }
        return .background(channels[0] << 16 | channels[1] << 8 | channels[2])
    }
}
