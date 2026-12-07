import AppKit
import Foundation
import SimpaneCore

/// The column of buttons beside the phone, drawn as one image. It can fold away to a small handle.
struct Sidebar: Equatable {
    struct Button: Equatable {
        enum Tint: Equatable { case normal, accent, red }
        let action: Viewer.Action
        let symbol: String
        let label: String
        var tint = Tint.normal
        /// Shown with a tinted plate: its panel is open, or it is recording.
        var active = false
        var dimmed = false
        var pressed = false
    }
    enum Part: Equatable { case toggle, heading(String), button(Int), readout(Int) }

    /// The DEVICE section changes with the platform (Android has Back); the rest are the same everywhere.
    static func sections(device: [Viewer.Action]) -> [(title: String, actions: [Viewer.Action])] {
        [("DEVICE", device), ("CAPTURE", [.screenshot, .record]), ("VIEW", [.zoomIn, .zoomToggle, .zoomOut]), ("TOOLS", [.tools, .logs, .control])]
    }
    static func actions(device: [Viewer.Action]) -> [Viewer.Action] { sections(device: device).flatMap(\.actions) }
    var sections: [(title: String, actions: [Viewer.Action])] { Self.sections(device: deviceActions) }
    /// A short text row instead of a square button.
    static func isReadout(_ action: Viewer.Action) -> Bool { action == .zoomToggle }

    /// Where the image goes: its top-left cell, and its size in pixels (whole cells).
    let column: Int, row: Int
    let width: Int, height: Int
    let cellWidth: Int, cellHeight: Int
    /// The side of one button, the padding inside the panel, and where the panel starts inside the image, in pixels.
    let button: Int, padding: Int, inset: Int
    let collapsed: Bool
    /// The device's own buttons, at the top.
    var deviceActions: [Viewer.Action] = [.home, .lock, .reload]
    var hovered: Part?
    var buttons: [Button] = []

    // Heights, in buttons.
    private static let toggleUnits = 0.5, headingUnits = 0.42, readoutUnits = 0.46
    private static func units(device: [Viewer.Action]) -> Double {
        let actions = actions(device: device), readouts = actions.filter(isReadout).count
        return toggleUnits + Double(sections(device: device).count) * headingUnits + Double(actions.count - readouts) + Double(readouts) * readoutUnits
    }

    /// The button size that fits `height` pixels, or nil when there is no room for a usable bar.
    static func buttonSize(forHeight height: Int, cellWidth: Int, device: [Viewer.Action]) -> Int? {
        let fit = Double(height) / (units(device: device) + 0.25)
        let size = min(Double(cellWidth) * 6.5, 104, fit)
        return size >= 26 ? Int(size) : nil
    }
    static func padding(forButton size: Int) -> Int { max(4, size / 8) }
    /// The space between the phone's frame and the bar.
    static func gap(forButton size: Int) -> Int { max(3, size / 26) }
    static func handleWidth(forButton size: Int) -> Int { max(14, size * 42 / 100) }
    /// The columns an image needs when its panel starts `inset` pixels in.
    static func columns(forButton size: Int, inset: Int, cellWidth: Int, collapsed: Bool) -> Int {
        let content = collapsed ? handleWidth(forButton: size) : size + 2 * padding(forButton: size)
        return Int(ceil(Double(inset + content) / Double(max(1, cellWidth))))
    }

    private var b: CGFloat { CGFloat(button) }
    private var expandedHeight: CGFloat { b * CGFloat(Self.units(device: deviceActions)) + 2 * CGFloat(padding) }
    private var top: CGFloat { max(0, ((CGFloat(height) - expandedHeight) / 2).rounded()) }

    /// The panel's outline, open or folded.
    var panel: CGRect {
        collapsed ? CGRect(x: CGFloat(inset), y: top, width: CGFloat(Self.handleWidth(forButton: button)), height: (b * 1.1).rounded())
                  : CGRect(x: CGFloat(inset), y: top, width: b + 2 * CGFloat(padding), height: expandedHeight)
    }

    /// Each part's rectangle, in pixels from the image's top-left corner.
    func layout() -> [(rect: CGRect, part: Part)] {
        if collapsed { return [(panel, .toggle)] }
        let x = CGFloat(inset + padding)
        var y = top + CGFloat(padding), out: [(CGRect, Part)] = [], index = 0
        out.append((CGRect(x: x, y: y, width: b, height: b * Self.toggleUnits), .toggle)); y += b * Self.toggleUnits
        for section in sections {
            out.append((CGRect(x: x, y: y, width: b, height: b * Self.headingUnits), .heading(section.title))); y += b * Self.headingUnits
            for action in section.actions {
                let h = Self.isReadout(action) ? b * Self.readoutUnits : b
                out.append((CGRect(x: x, y: y, width: b, height: h), Self.isReadout(action) ? .readout(index) : .button(index)))
                y += h; index += 1
            }
        }
        return out
    }

    /// The part under a pixel of the terminal grid (0-based from its top-left), if it can be clicked.
    func part(atGridX x: Int, y: Int) -> Part? {
        let point = CGPoint(x: Double(x - (column - 1) * cellWidth), y: Double(y - (row - 1) * cellHeight))
        for (rect, part) in layout() where rect.insetBy(dx: -1, dy: -1).contains(point) {
            switch part {
            case .heading: return nil
            case .button(let i), .readout(let i): return i < buttons.count ? part : nil
            case .toggle: return part
            }
        }
        return nil
    }
    func action(for part: Part) -> Viewer.Action? {
        switch part {
        case .toggle: return .sidebar
        case .button(let i), .readout(let i): return i < buttons.count ? buttons[i].action : nil
        case .heading: return nil
        }
    }
}

/// Draws the side bar.
enum SidebarArtist {
    static func draw(_ bar: Sidebar, palette p: Palette, into memory: UnsafeMutableRawPointer) {
        guard let paint = Painter(memory: memory, width: bar.width, height: bar.height) else { return }
        let b = CGFloat(bar.button), panel = bar.panel
        let radius = bar.collapsed ? panel.width / 2 : min(b * 0.3, panel.width / 2)
        paint.fill(panel, radius: radius, p.surface)
        paint.stroke(panel, radius: radius, p.border)
        let showLabels = bar.button >= 40, showHeadings = bar.button >= 44

        for (rect, part) in bar.layout() {
            let hovered = bar.hovered == part
            switch part {
            case .toggle:
                if bar.collapsed {
                    if hovered { paint.fill(panel.insetBy(dx: 1, dy: 1), radius: radius, p.selected) }
                    paint.symbol("chevron.left", size: min(panel.width * 0.42, b * 0.22), center: CGPoint(x: panel.midX, y: panel.midY), hovered ? p.text : p.muted, weight: .semibold)
                } else {
                    if hovered { paint.fill(rect.insetBy(dx: b * 0.06, dy: b * 0.04), radius: b * 0.12, p.selected) }
                    paint.symbol("chevron.right", size: b * 0.18, center: CGPoint(x: rect.midX, y: rect.midY), hovered ? p.text : p.muted, weight: .semibold)
                }
            case .heading(let title):
                if showHeadings {
                    let label = Label(string: title, size: max(8, b * 0.115), style: .heading)
                    paint.text(label, x: rect.midX - label.width / 2, midY: rect.midY + b * 0.03, p.faint)
                } else {
                    paint.fill(CGRect(x: rect.minX + b * 0.25, y: rect.midY.rounded(), width: b * 0.5, height: 1), p.border)
                }
            case .button(let i):
                let button = bar.buttons[i]
                let plate = rect.insetBy(dx: b * 0.05, dy: b * 0.05), plateRadius = b * 0.2
                let tint: UInt32 = button.tint == .red ? p.red : button.tint == .accent ? p.accent : p.text
                if button.pressed { paint.fill(plate, radius: plateRadius, p.accent, alpha: 0.3) }
                else if button.active { paint.fill(plate, radius: plateRadius, tint, alpha: 0.14) }
                else if hovered && !button.dimmed { paint.fill(plate, radius: plateRadius, p.selected) }
                let iconColor = button.dimmed ? p.faint : tint
                paint.symbol(button.symbol, size: b * (showLabels ? 0.32 : 0.46),
                             center: CGPoint(x: rect.midX, y: rect.minY + rect.height * (showLabels ? 0.4 : 0.5)), iconColor)
                if showLabels {
                    let labelColor = button.dimmed ? p.faint : button.tint == .normal ? (hovered ? p.text : p.muted) : tint
                    drawCentered(button.label, size: max(8, b * 0.14), style: button.tint == .red ? .digits : .medium,
                                 in: CGRect(x: rect.minX + 2, y: rect.minY + rect.height * 0.78, width: rect.width - 4, height: 0), color: labelColor, paint)
                }
            case .readout(let i):
                let button = bar.buttons[i]
                if hovered { paint.fill(rect.insetBy(dx: b * 0.12, dy: b * 0.04), radius: rect.height * 0.3, p.selected) }
                drawCentered(button.label, size: max(9, b * 0.17), style: .digits, in: CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: 0),
                             color: hovered ? p.accent : p.text, paint)
            }
        }
        paint.context.flush()
    }

    /// Centred on the rectangle's left-right middle and its `minY`; shrunk to fit its width.
    private static func drawCentered(_ text: String, size: CGFloat, style: Label.Style, in rect: CGRect, color: UInt32, _ paint: Painter) {
        var label = Label(string: text, size: size, style: style)
        if label.width > rect.width { label = Label(string: text, size: max(6, size * rect.width / label.width), style: style) }
        paint.text(label, x: rect.midX - label.width / 2, midY: rect.minY, color)
    }
}
