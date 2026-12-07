import AppKit
import Foundation
import SimpaneCore

/// A list panel drawn as one image: the simulator list, Tools, frame colours, timing and the actions menu.
/// It opens beside the button that opened it, or under the header.
struct Card: Equatable {
    struct Row: Equatable {
        var title: String
        var detail = ""
        var swatch: UInt32?
        var checked = false
        var enabled = true
        var live = false
        /// A device that is off: a grey dot where a running one has a green one.
        var stopped = false
        var action: Viewer.Action?
    }
    enum Anchor: Equatable {
        /// Under the header, its left edge near `x` (grid pixels).
        case below(x: Int)
        /// Under the header, its right edge at `right`.
        case belowRight(right: Int)
        /// To the left of a side bar button: the bar's left edge and the button's middle, in grid pixels.
        case beside(barX: Int, buttonY: Int)
    }

    var title: String
    var rows: [Row]
    var selected: Int?
    var hint: [(key: String, text: String)] { hintPairs.map { ($0.first ?? "", $0.last ?? "") } }
    var hintPairs: [[String]]
    var digits = false
    var hovered: Int?

    // Geometry, filled in by `placed(...)`.
    private(set) var column = 1, row = 1, width = 0, height = 0
    private(set) var cellWidth = 1, cellHeight = 1
    /// The card inside the image (the rest is room for its shadow), and the caret's middle when it points at a button.
    private(set) var box = CGRect.zero
    private(set) var caretY: CGFloat?
    private(set) var first = 0, visible = 0
    private(set) var fontSize: CGFloat = 12

    init(title: String, rows: [Row], selected: Int?, hint: [(String, String)], digits: Bool = false) {
        self.title = title; self.rows = rows; self.selected = selected; self.digits = digits
        hintPairs = hint.map { [$0.0, $0.1] }
    }

    private var rowHeight: CGFloat { (fontSize * 2.1).rounded() }
    private var titleHeight: CGFloat { (fontSize * 2.6).rounded() }
    private var hintHeight: CGFloat { (fontSize * 2.3).rounded() }
    private var side: CGFloat { (fontSize * 1.1).rounded() }
    private var shadow: CGFloat { (fontSize * 0.9).rounded() }

    /// Lays the card out for a grid of `gridWidth` × `gridHeight` pixels whose header is `top` pixels tall.
    func placed(anchor: Anchor, gridWidth: Int, gridHeight: Int, top: Int, cellWidth cw: Int, cellHeight ch: Int) -> Card {
        var card = self
        card.cellWidth = max(1, cw); card.cellHeight = max(1, ch)
        let fs = max(10, (CGFloat(ch) * 0.5).rounded())
        card.fontSize = fs
        // Width: the widest row, within the grid.
        let rowWidths = rows.map { row -> CGFloat in
            var w = Label(string: row.title, size: fs, style: .medium).width + card.side * 2
            if row.swatch != nil || row.live || row.stopped { w += fs * 1.5 }
            if !row.detail.isEmpty { w += fs * 2 + Label(string: row.detail, size: fs * 0.92, style: digits ? .digits : .regular).width }
            if row.checked || rows.contains(where: \.checked) { w += fs * 1.6 }
            return w
        }
        let hintWidth = hint.reduce(card.side * 2) { $0 + Label(string: $1.key, size: fs * 0.82, style: .semibold).width + Label(string: " " + $1.text + "   ", size: fs * 0.82, style: .regular).width }
        let margin = CGFloat(cw)
        let cardWidth = min(CGFloat(gridWidth) - margin * 2, max(fs * 16, rowWidths.max() ?? 0, hintWidth)).rounded()
        // Height: as many rows as fit below the header.
        let room = CGFloat(gridHeight - top) - margin - fs * 0.6 - card.titleHeight - card.hintHeight
        card.visible = max(1, min(rows.count, Int(room / card.rowHeight)))
        let selected = self.selected ?? 0
        card.first = min(max(0, selected - card.visible + 1), max(0, rows.count - card.visible))
        let cardHeight = card.titleHeight + CGFloat(card.visible) * card.rowHeight + card.hintHeight

        var x: CGFloat, y = CGFloat(top) + fs * 0.6
        switch anchor {
        case .below(let left): x = CGFloat(left)
        case .belowRight(let right): x = CGFloat(right) - cardWidth
        case .beside(let barX, let buttonY):
            x = CGFloat(barX) - fs * 0.8 - cardWidth
            y = CGFloat(buttonY) - card.titleHeight / 2 - card.rowHeight
            card.caretY = CGFloat(buttonY)
        }
        x = min(max(margin, x), CGFloat(gridWidth) - margin - cardWidth)
        y = min(max(CGFloat(top) + fs * 0.4, y), CGFloat(gridHeight) - margin - cardHeight)
        // The image starts on a cell boundary and leaves room for the card.shadow (and the caret).
        let left = max(0, x - card.shadow), topEdge = max(0, y - card.shadow)
        card.column = Int(left) / card.cellWidth + 1; card.row = Int(topEdge) / card.cellHeight + 1
        let originX = CGFloat((card.column - 1) * card.cellWidth), originY = CGFloat((card.row - 1) * card.cellHeight)
        let right = x + cardWidth + max(card.shadow, card.caretY == nil ? 0 : fs * 0.8), bottom = y + cardHeight + card.shadow * 1.5
        card.width = Int(ceil((right - originX) / CGFloat(card.cellWidth))) * card.cellWidth
        card.height = Int(ceil((bottom - originY) / CGFloat(card.cellHeight))) * card.cellHeight
        card.box = CGRect(x: x - originX, y: y - originY, width: cardWidth, height: cardHeight)
        if let caret = card.caretY { card.caretY = min(max(caret - originY, card.box.minY + fs * 1.2), card.box.maxY - fs * 1.2) }
        return card
    }

    /// The rectangle of each visible row, in image pixels, with its index in `rows`.
    func rowRects() -> [(rect: CGRect, index: Int)] {
        (0..<visible).map { offset in
            (CGRect(x: box.minX, y: box.minY + titleHeight + CGFloat(offset) * rowHeight, width: box.width, height: rowHeight), first + offset)
        }
    }

    /// True when a grid pixel is on the card.
    func contains(gridX x: Int, y: Int) -> Bool { box.contains(local(x, y)) }
    /// The row under a grid pixel.
    func rowIndex(atGridX x: Int, y: Int) -> Int? {
        let point = local(x, y)
        return rowRects().first { $0.rect.contains(point) }?.index
    }
    private func local(_ x: Int, _ y: Int) -> CGPoint {
        CGPoint(x: x - (column - 1) * cellWidth, y: y - (row - 1) * cellHeight)
    }

    /// Everything the card says, for the tests.
    var words: String {
        ([title] + rows.map { "\($0.checked ? "✓ " : "")\($0.title)  \($0.detail)" }).joined(separator: "\n")
    }
}

enum CardArtist {
    static func draw(_ card: Card, palette p: Palette, into memory: UnsafeMutableRawPointer) {
        guard let paint = Painter(memory: memory, width: card.width, height: card.height) else { return }
        let fs = card.fontSize, box = card.box, radius = fs * 0.75, ctx = paint.context
        // Shadow, then the card.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: fs * 0.25), blur: fs * 1.2, color: Painter.color(0x000000, 0.55))
        paint.fill(box, radius: radius, p.surface)
        ctx.restoreGState()
        paint.stroke(box, radius: radius, p.border)
        if let caretY = card.caretY {
            let tip = CGPoint(x: box.maxX + fs * 0.55, y: caretY), half = fs * 0.55
            ctx.move(to: CGPoint(x: box.maxX - 1, y: caretY - half)); ctx.addLine(to: tip); ctx.addLine(to: CGPoint(x: box.maxX - 1, y: caretY + half)); ctx.closePath()
            ctx.setFillColor(Painter.color(p.surface)); ctx.fillPath()
            ctx.move(to: CGPoint(x: box.maxX - 0.5, y: caretY - half)); ctx.addLine(to: tip); ctx.addLine(to: CGPoint(x: box.maxX - 0.5, y: caretY + half))
            ctx.setStrokeColor(Painter.color(p.border)); ctx.setLineWidth(1); ctx.strokePath()
        }
        let side = (fs * 1.1).rounded()
        paint.text(Label(string: card.title.uppercased(), size: fs * 0.72, style: .heading), x: box.minX + side, midY: box.minY + fs * 1.4, p.faint)
        if card.first > 0 { paint.symbol("chevron.up", size: fs * 0.6, center: CGPoint(x: box.maxX - side, y: box.minY + fs * 1.4), p.faint) }

        let anyChecked = card.rows.contains(where: \.checked)
        for (rect, index) in card.rowRects() {
            let row = card.rows[index]
            if index == card.selected { paint.fill(rect.insetBy(dx: fs * 0.45, dy: 1), radius: fs * 0.45, p.selected) }
            else if index == card.hovered && row.action != nil { paint.fill(rect.insetBy(dx: fs * 0.45, dy: 1), radius: fs * 0.45, p.selected, alpha: 0.5) }
            var x = rect.minX + side
            if let swatch = row.swatch {
                paint.circle(center: CGPoint(x: x + fs * 0.45, y: rect.midY), radius: fs * 0.45, p.border)
                paint.circle(center: CGPoint(x: x + fs * 0.45, y: rect.midY), radius: fs * 0.45 - 1.5, swatch)
                x += fs * 1.5
            } else if row.live || row.stopped {
                paint.circle(center: CGPoint(x: x + fs * 0.3, y: rect.midY), radius: fs * 0.24, row.live ? p.green : p.faint)
                x += fs * 1.1
            }
            let selected = index == card.selected
            paint.text(Label(string: row.title, size: fs, style: selected ? .semibold : .medium), x: x, midY: rect.midY, row.enabled ? p.text : p.faint)
            var right = rect.maxX - side
            if anyChecked {
                if row.checked { paint.symbol("checkmark", size: fs * 0.7, center: CGPoint(x: right - fs * 0.4, y: rect.midY), p.accent, weight: .bold) }
                right -= fs * 1.6
            }
            if !row.detail.isEmpty {
                let detail = Label(string: row.detail, size: fs * 0.92, style: card.digits ? .digits : .regular)
                paint.text(detail, x: right - detail.width, midY: rect.midY, row.enabled ? (selected ? p.text : p.muted) : p.faint)
            }
        }
        if card.first + card.visible < card.rows.count {
            paint.symbol("chevron.down", size: fs * 0.6, center: CGPoint(x: box.maxX - side, y: box.maxY - (fs * 2.3).rounded() + fs * 0.2), p.faint)
        }
        // The key hints along the bottom, on a hairline.
        let hintTop = box.maxY - (fs * 2.3).rounded()
        paint.fill(CGRect(x: box.minX + 1, y: hintTop, width: box.width - 2, height: 1), p.border)
        var x = box.minX + side
        for (key, text) in card.hint {
            let k = Label(string: key, size: fs * 0.82, style: .semibold), t = Label(string: " " + text, size: fs * 0.82, style: .regular)
            guard x + k.width + t.width < box.maxX - side else { break }
            paint.text(k, x: x, midY: hintTop + fs * 1.15, p.accent); x += k.width
            paint.text(t, x: x, midY: hintTop + fs * 1.15, p.faint); x += t.width + fs * 1.1
        }
        ctx.flush()
    }
}

/// A short message over the top of the phone screen, for a couple of seconds.
struct Toast: Equatable {
    let text: String
    let ok: Bool
    private(set) var column = 1, row = 1, width = 0, height = 0
    private(set) var box = CGRect.zero
    private(set) var fontSize: CGFloat = 12

    init(text: String, ok: Bool) { self.text = text; self.ok = ok }

    /// Centred on the screen's top, below the Dynamic Island, and no wider than the screen. `screen` is in grid pixels.
    func placed(screen: CGRect, gridWidth: Int, cellWidth cw: Int, cellHeight ch: Int) -> Toast {
        var toast = self
        let fs = max(10, (CGFloat(ch) * 0.48).rounded())
        toast.fontSize = fs
        let pad = fs * 0.9
        let w = min(CGFloat(gridWidth) - 2 * CGFloat(cw), screen.width * 0.92, Label(string: text, size: fs, style: .medium).width + fs * 1.6 + pad * 2).rounded()
        let h = (fs * 2.3).rounded()
        let x = max(CGFloat(cw), min(CGFloat(gridWidth) - CGFloat(cw) - w, screen.midX - w / 2)), y = screen.minY + screen.height * 0.075
        let left = max(0, x - fs), top = max(0, y - fs)
        toast.column = Int(left) / cw + 1; toast.row = Int(top) / ch + 1
        let originX = CGFloat((toast.column - 1) * cw), originY = CGFloat((toast.row - 1) * ch)
        toast.width = Int(ceil((x + w + fs - originX) / CGFloat(cw))) * cw
        toast.height = Int(ceil((y + h + fs * 1.4 - originY) / CGFloat(ch))) * ch
        toast.box = CGRect(x: x - originX, y: y - originY, width: w, height: h)
        return toast
    }

    static func draw(_ toast: Toast, palette p: Palette, into memory: UnsafeMutableRawPointer) {
        guard let paint = Painter(memory: memory, width: toast.width, height: toast.height) else { return }
        let fs = toast.fontSize, box = toast.box, ctx = paint.context
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: fs * 0.2), blur: fs, color: Painter.color(0x000000, 0.5))
        paint.fill(box, radius: box.height / 2, p.surface, alpha: 0.96)
        ctx.restoreGState()
        paint.stroke(box, radius: box.height / 2, p.border)
        let pad = fs * 0.9
        paint.symbol(toast.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill", size: fs * 0.85,
                     center: CGPoint(x: box.minX + pad + fs * 0.45, y: box.midY), toast.ok ? p.green : p.red)
        var label = Label(string: toast.text, size: fs, style: .medium)
        let room = box.width - pad * 2 - fs * 1.6
        if label.width > room { label = Label(string: toast.text, size: max(7, fs * room / label.width), style: .medium) }
        paint.text(label, x: box.minX + pad + fs * 1.6, midY: box.midY, toast.ok ? p.text : p.red)
        ctx.flush()
    }
}
