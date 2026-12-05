import Foundation

// Span, Palette, Glyphs, Theme and Box are adapted from terminal-phone (MIT, © 2026 Govijr),
// Sources/TerminalUI/Chrome.swift, so the header, toolbar and panels look the same. See NOTICE.md.

/// A run of text with one style. Widths count characters, so keep to single-width glyphs.
public struct Span {
    public var text: String
    public var style: String = ""
    public init(_ text: String, _ style: String = "") { self.text = text; self.style = style }
}

extension Array where Element == Span {
    public var width: Int { reduce(0) { $0 + $1.text.count } }
    public func truncated(_ limit: Int) -> [Span] {
        var result: [Span] = [], remaining = Swift.max(0, limit)
        for span in self where remaining > 0 {
            if span.text.count <= remaining { result.append(span); remaining -= span.text.count }
            else { result.append(Span(String(span.text.prefix(Swift.max(0, remaining - 1))) + "…", span.style)); remaining = 0 }
        }
        return result
    }
    public var rendered: String { map { $0.style.isEmpty ? $0.text : $0.style + $0.text + Theme.reset }.joined() }
}

/// Colours for one terminal background. Tokyo Night on dark terminals, Tokyo Night Day on light ones.
public struct Palette: Equatable, Sendable {
    public let text, muted, faint, border, accent, green, yellow, red, magenta, cyan: UInt32
    public let surface, selected, keyBackground, onAccent: UInt32
    /// Graphite surfaces and one amber accent; green, red and yellow only when they mean something.
    public static let dark = Palette(text: 0xeceae6, muted: 0x8f8d88, faint: 0x5f5e5a, border: 0x2b2e34, accent: 0xffb020,
                                     green: 0x3ddc84, yellow: 0xffd60a, red: 0xff4d3d, magenta: 0xc792ea, cyan: 0xffb020,
                                     surface: 0x141518, selected: 0x24272c, keyBackground: 0x1d1f23, onAccent: 0x141518)
    public static let light = Palette(text: 0x1c1c1e, muted: 0x6b6966, faint: 0x9b9893, border: 0xd9d6d0, accent: 0xb86e00,
                                      green: 0x1f9d55, yellow: 0x9a7b00, red: 0xd92d20, magenta: 0x8e44ad, cyan: 0xb86e00,
                                      surface: 0xf4f2ee, selected: 0xe6e3dd, keyBackground: 0xebe8e3, onAccent: 0xffffff)
    public static func matching(background: UInt32?) -> Palette {
        guard let background else { return .dark }
        let r = Double(background >> 16 & 255), g = Double(background >> 8 & 255), b = Double(background & 255)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 > 0.55 ? .light : .dark
    }
}

public enum Glyphs {
    public static let home = "⌂", lock = "⏻", control = "●", controlOff = "▶", screenshot = "◎", record = "●", stop = "■", dark = "◐", light = "◑"
    public static let zoomOut = "−", zoomFit = "Fit", zoomIn = "+", menu = "⌄", live = "●", idle = "○", check = "✓", cross = "✕", frame = "▣", tools = "⚙", logs = "☰"
}

/// The chrome's colours. Respects NO_COLOR (https://no-color.org). Only the UI thread touches it.
public enum Theme {
    public static let color = ProcessInfo.processInfo.environment["NO_COLOR"].map(\.isEmpty) ?? true
    nonisolated(unsafe) public static var palette = Palette.dark
    public static let reset = "\u{1b}[0m"
    public static func fg(_ hex: UInt32) -> String { color ? "\u{1b}[38;2;\(hex >> 16 & 255);\(hex >> 8 & 255);\(hex & 255)m" : "" }
    public static func bg(_ hex: UInt32) -> String { color ? "\u{1b}[48;2;\(hex >> 16 & 255);\(hex >> 8 & 255);\(hex & 255)m" : "" }
    public static let bold = "\u{1b}[1m"

    public static var text: String { fg(palette.text) }
    public static var muted: String { fg(palette.muted) }
    public static var faint: String { fg(palette.faint) }
    public static var border: String { fg(palette.border) }
    public static var accent: String { fg(palette.accent) }
    public static var green: String { fg(palette.green) }
    public static var yellow: String { fg(palette.yellow) }
    public static var red: String { fg(palette.red) }
    public static var cyan: String { fg(palette.cyan) }
    public static var key: String { bold + fg(palette.cyan) + bg(palette.keyBackground) }
    public static var surface: String { bg(palette.surface) }
    public static var selected: String { bg(palette.selected) }
    public static let spinner = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
}

public enum Box {
    /// A rounded box. The interior is not cleared.
    public static func frame(column: Int, row: Int, width: Int, height: Int, color: String = Theme.border) -> String {
        guard width >= 2, height >= 2 else { return "" }
        var output = "\u{1b}[\(row);\(column)H" + [Span("╭" + String(repeating: "─", count: width - 2) + "╮", color)].rendered
        for offset in 1..<(height - 1) {
            output += "\u{1b}[\(row + offset);\(column)H" + [Span("│", color)].rendered + "\u{1b}[\(row + offset);\(column + width - 1)H" + [Span("│", color)].rendered
        }
        output += "\u{1b}[\(row + height - 1);\(column)H" + [Span("╰" + String(repeating: "─", count: width - 2) + "╯", color)].rendered
        return output
    }
    /// Writes `spans` at a position, padding with spaces to `width` so stale text is erased.
    public static func line(column: Int, row: Int, width: Int, _ spans: [Span]) -> String {
        let fitted = spans.truncated(width)
        return "\u{1b}[\(row);\(column)H" + fitted.rendered + String(repeating: " ", count: max(0, width - fitted.width))
    }
}
