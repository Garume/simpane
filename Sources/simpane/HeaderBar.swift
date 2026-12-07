import AppKit
import Foundation
import SimpaneCore

/// The bar across the top, drawn as one image: the simulator on the left, what it is doing on the right.
struct HeaderBar: Equatable {
    enum Part: Equatable { case device, detail, viewOnly, recording, state, more, quit }
    enum Lamp: Equatable { case live, idle, busy, off }

    let width: Int, height: Int
    let cellWidth: Int, cellHeight: Int
    var device = "", detail = ""
    var lamp: Lamp?
    /// The state in words ("LIVE", "IDLE", a message), and a number after it (the frame rate).
    var state = "", stateNumber = ""
    /// A ⋯ button for the actions menu, when the side bar does not fit.
    var more = false, moreOpen = false
    var recording: String?
    var viewOnly = false
    var menuOpen = false
    var hovered: Part?

    private var h: CGFloat { CGFloat(height) }
    var fontSize: CGFloat { max(10, (CGFloat(cellHeight) * 0.5).rounded()) }
    private var margin: CGFloat { (CGFloat(cellHeight) * 0.6).rounded() }

    private var deviceLabel: Label { Label(string: device, size: fontSize, style: .semibold) }
    private var detailLabel: Label { Label(string: detail, size: fontSize * 0.92, style: .regular) }
    private var viewOnlyLabel: Label { Label(string: "VIEW ONLY", size: fontSize * 0.72, style: .heading) }
    private var recordingLabel: Label { Label(string: "REC " + (recording ?? ""), size: fontSize * 0.92, style: .digits) }
    private var stateLabel: Label { Label(string: state, size: fontSize * 0.92, style: lamp != .busy ? .semibold : .medium) }
    private var numberLabel: Label { Label(string: stateNumber, size: fontSize * 0.92, style: .digits) }
    private var quitLabel: Label { Label(string: "⌃] quit", size: fontSize * 0.85, style: .regular) }

    private var pillHeight: CGFloat { (fontSize * 1.9).rounded() }
    private var deviceWidth: CGFloat { fontSize * 2.4 + deviceLabel.width }
    private var stateWidth: CGFloat {
        fontSize * 1.3 + stateLabel.width + (!stateNumber.isEmpty ? fontSize * 0.45 + numberLabel.width : 0)
    }

    /// Each part's rectangle in the image. Parts that do not fit are left out: first the quit hint, then the
    /// model and runtime, then the view-only tag, then the state.
    func layout() -> [(rect: CGRect, part: Part)] {
        let midY = h / 2, gap = fontSize * 0.9
        func box(_ x: CGFloat, _ w: CGFloat, _ hh: CGFloat) -> CGRect { CGRect(x: x, y: (midY - hh / 2).rounded(), width: w, height: hh) }
        var keep: Set<String> = ["quit", "detail", "viewOnly", "state"]
        while true {
            var left: [(CGRect, Part)] = [], right: [(CGRect, Part)] = []
            var x = margin
            left.append((box(x, deviceWidth, pillHeight), .device)); x += deviceWidth + gap
            if keep.contains("detail"), !detail.isEmpty { left.append((box(x, detailLabel.width, pillHeight), .detail)); x += detailLabel.width + gap }
            if keep.contains("viewOnly"), viewOnly {
                let w = viewOnlyLabel.width + fontSize * 1.1
                left.append((box(x, w, (fontSize * 1.45).rounded()), .viewOnly)); x += w + gap
            }
            var r = CGFloat(width) - margin
            if keep.contains("quit") { r -= quitLabel.width; right.append((box(r, quitLabel.width, pillHeight), .quit)); r -= gap * 1.4 }
            if more { r -= pillHeight * 1.3; right.append((box(r, pillHeight * 1.3, pillHeight), .more)); r -= gap }
            if keep.contains("state"), !state.isEmpty { r -= stateWidth; right.append((box(r, stateWidth, pillHeight), .state)); r -= gap }
            if recording != nil {
                let w = recordingLabel.width + fontSize * 1.9
                r -= w; right.append((box(r, w, pillHeight), .recording)); r -= gap
            }
            if x - gap <= r + gap * 0.5 || keep.isEmpty { return left + right }
            for name in ["quit", "detail", "viewOnly", "state"] where keep.contains(name) { keep.remove(name); break }
        }
    }

    /// The part under a pixel of the terminal grid (0-based from its top-left), if it can be clicked.
    func part(atGridX x: Int, y: Int) -> Part? {
        guard y < height else { return nil }
        let point = CGPoint(x: x, y: y)
        return layout().first { [.device, .detail, .viewOnly, .recording, .more].contains($0.part) && $0.rect.contains(point) }?.part
    }
    func action(for part: Part) -> Viewer.Action? {
        switch part {
        case .device, .detail: return .menu
        case .viewOnly: return .control
        case .recording: return .record
        case .more: return .more
        case .state, .quit: return nil
        }
    }

    /// Everything the bar says, for the tests.
    var words: String {
        [device, detail, viewOnly ? "VIEW ONLY" : "", recording.map { "REC " + $0 } ?? "", "\(state) \(stateNumber)"].filter { !$0.isEmpty }.joined(separator: "  ")
    }
}

enum HeaderArtist {
    static func draw(_ bar: HeaderBar, palette p: Palette, into memory: UnsafeMutableRawPointer) {
        guard let paint = Painter(memory: memory, width: bar.width, height: bar.height) else { return }
        let w = CGFloat(bar.width), h = CGFloat(bar.height), fs = bar.fontSize
        paint.fill(CGRect(x: 0, y: 0, width: w, height: h), p.surface)
        if bar.recording != nil { paint.fill(CGRect(x: 0, y: h - 2, width: w, height: 2), p.red) }
        else { paint.fill(CGRect(x: 0, y: h - 1, width: w, height: 1), p.border) }

        for (rect, part) in bar.layout() {
            let hovered = bar.hovered == part
            switch part {
            case .device:
                let fill = bar.menuOpen ? p.accent : hovered ? p.border : p.selected
                paint.fill(rect, radius: rect.height / 2, fill, alpha: bar.menuOpen ? 0.2 : 1)
                paint.symbol("chevron.down", size: fs * 0.62, center: CGPoint(x: rect.minX + fs * 1.05, y: rect.midY), bar.menuOpen ? p.accent : p.muted, weight: .semibold)
                paint.text(Label(string: bar.device, size: fs, style: .semibold), x: rect.minX + fs * 1.75, midY: rect.midY, p.text)
            case .detail:
                paint.text(Label(string: bar.detail, size: fs * 0.92, style: .regular), x: rect.minX, midY: rect.midY, hovered ? p.muted : p.faint)
            case .viewOnly:
                paint.stroke(rect, radius: rect.height * 0.25, p.text, alpha: hovered ? 0.9 : 0.55)
                let label = Label(string: "VIEW ONLY", size: fs * 0.72, style: .heading)
                paint.text(label, x: rect.midX - label.width / 2, midY: rect.midY, p.text)
            case .recording:
                paint.fill(rect, radius: rect.height / 2, p.red, alpha: hovered ? 0.28 : 0.16)
                paint.circle(center: CGPoint(x: rect.minX + fs * 0.95, y: rect.midY), radius: fs * 0.28, p.red)
                paint.text(Label(string: "REC " + (bar.recording ?? ""), size: fs * 0.92, style: .digits), x: rect.minX + fs * 1.5, midY: rect.midY, p.red)
            case .state:
                let lamp: UInt32 = bar.lamp == .live ? p.green : bar.lamp == .busy ? p.accent : p.faint
                paint.circle(center: CGPoint(x: rect.minX + fs * 0.4, y: rect.midY), radius: fs * 0.26, lamp)
                let state = Label(string: bar.state, size: fs * 0.92, style: bar.lamp == .busy ? .medium : .semibold)
                paint.text(state, x: rect.minX + fs * 1.3, midY: rect.midY, bar.lamp == .idle || bar.lamp == .off ? p.muted : p.text)
                if !bar.stateNumber.isEmpty {
                    paint.text(Label(string: bar.stateNumber, size: fs * 0.92, style: .digits), x: rect.minX + fs * 1.75 + state.width, midY: rect.midY, p.muted)
                }
            case .more:
                paint.fill(rect, radius: rect.height / 2, bar.moreOpen ? p.accent : hovered ? p.border : p.selected, alpha: bar.moreOpen ? 0.2 : 1)
                paint.symbol("ellipsis", size: fs * 0.8, center: CGPoint(x: rect.midX, y: rect.midY), bar.moreOpen ? p.accent : p.text, weight: .bold)
            case .quit:
                paint.text(Label(string: "⌃] quit", size: fs * 0.85, style: .regular), x: rect.minX, midY: rect.midY, p.faint)
            }
        }
        paint.context.flush()
    }
}
