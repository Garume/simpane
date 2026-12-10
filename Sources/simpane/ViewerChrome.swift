import Foundation
import SimBridge
import SimpaneCore

// The header, the side bar and the panels. The list panels and the log tail started from terminal-phone's
// PhoneViewer (MIT, © 2026 Govijr). See NOTICE.md.

extension Viewer {
    func drawChrome() {
        // After a clear the whole redraw is one synchronized update: keep the render thread's frames out of the middle.
        if pendingClear { writer.exclusively { drawChromeNow() } } else { drawChromeNow() }
    }

    private func drawChromeNow() {
        chromeDirty = false; chromeDeadline = nil
        guard ready, let v = viewport else {
            if pendingClear { pendingClear = false; writer.write("\u{1b}[0m\u{1b}[H\u{1b}[J") }
            return
        }
        // Erase and redraw in one synchronized update, so the pane never shows the text half gone.
        // ESC[J, unlike ESC[2J, leaves the kitty images alone.
        let clearing = pendingClear, repaint = repaintImages
        pendingClear = false; repaintImages = false
        if clearing { writer.write("\u{1b}[?2026h\u{1b}[0m\u{1b}[H\u{1b}[J") }
        defer { if clearing { writer.write("\u{1b}[?2026l") } }
        let now = uptime(), frames = renderer?.framesDrawn ?? 0
        var deadlines: [Double] = []
        if now - fpsSample.at >= 1 {
            fps = Double(frames - fpsSample.frames) / (now - fpsSample.at)
            fpsSample = (frames, now)
            // Frames stopped: the next one should wake us again.
            if fps == 0 { frameFlag.lower() }
            if showStats { sampleUsage() }
        }
        if fps > 0 || frames != fpsSample.frames || showStats || recording != nil { deadlines.append(fpsSample.at + 1) }
        logFlag.lower()
        let spin = Theme.spinner[Int(now * 12) % Theme.spinner.count]
        let cols = columns
        var output = ""
        hits = []
        let hover = hovered()

        // Header: one bar across the top, drawn as an image over the first two rows.
        let header = focus ? nil : headerBar(v, now: now, hover: hover.header, deadlines: &deadlines)
        syncImage(header, \Viewer.drawnHeader, id: Self.headerImageID, z: -1_073_741_826, repaint: repaint, exportOnRemove: false,
                  at: { (1, 1, $0.width, $0.height) }, draw: HeaderArtist.draw)

        // Status text on the black screen until video arrives.
        output += splash(v, frames: frames, now: now, spin: spin, deadlines: &deadlines)

        // The side bar: large buttons beside the phone.
        let sidebar = sidebarGeometry.map { geometry -> Sidebar in
            var bar = geometry
            bar.buttons = sidebarButtons(now: now, deadlines: &deadlines)
            bar.hovered = hover.sidebar
            return bar
        }
        syncImage(sidebar, \Viewer.drawnSidebar, id: Self.sidebarImageID, z: -1_073_741_826, repaint: repaint, exportOnRemove: false,
                  at: { ($0.column, $0.row, $0.width, $0.height) }, draw: SidebarArtist.draw)

        if let panel = logPanel { output += drawLogs(panel) }

        // The open panel, as a card beside its button or under the header.
        let card = currentCard(viewport: v).map { card -> Card in var card = card; card.hovered = hover.card; return card }
        syncImage(card, \Viewer.drawnCard, id: Self.cardImageID, z: -1_000_000, repaint: repaint, exportOnRemove: true,
                  at: { ($0.column, $0.row, $0.width, $0.height) }, draw: CardArtist.draw)

        // The latest action's result, over the top of the screen for a moment.
        let toast = currentToast(now: now, deadlines: &deadlines).map { latest -> Toast in
            let screen = v.screenRect
            let rect = CGRect(x: (v.column - 1) * v.cellWidth + screen.x, y: (v.row - 1) * v.cellHeight + screen.y, width: screen.width, height: screen.height)
            return Toast(text: latest.text, ok: latest.ok).placed(screen: rect, gridWidth: cols * v.cellWidth, cellWidth: v.cellWidth, cellHeight: v.cellHeight)
        }
        syncImage(toast, \Viewer.drawnToast, id: Self.toastImageID, z: -999_999, repaint: repaint, exportOnRemove: true,
                  at: { ($0.column, $0.row, $0.width, $0.height) }, draw: Toast.draw)

        chromeDeadline = deadlines.min()
        guard output != previousChrome else { return }
        previousChrome = output
        writer.write(output)
    }

    /// The header as it should look now.
    private func headerBar(_ v: Viewport, now: Double, hover: HeaderBar.Part?, deadlines: inout [Double]) -> HeaderBar {
        var bar = HeaderBar(width: columns * v.cellWidth, height: 2 * v.cellHeight, cellWidth: v.cellWidth, cellHeight: v.cellHeight)
        bar.device = device.name
        bar.detail = "\(device.deviceType) · \(device.runtime)" + (agentSummary(device).map { "  ·  " + $0 } ?? "")
        bar.viewOnly = readOnly
        bar.menuOpen = menu != nil
        bar.more = sidebarGeometry == nil
        bar.moreOpen = moreIndex != nil
        if let recording {
            let elapsed = Date().timeIntervalSince(recording.started), seconds = Int(elapsed)
            bar.recording = Elapsed.clock(seconds)
            deadlines.append(now + 1 - elapsed.truncatingRemainder(dividingBy: 1))
        }
        switch link {
        case .connecting(let text), .waiting(let text): bar.lamp = .busy; bar.state = text
        case .off: bar.lamp = .off; bar.state = "OFF"
        case .live:
            if fps >= 0.5 { bar.lamp = .live; bar.state = "LIVE"; bar.stateNumber = "\(Int(fps.rounded())) fps" }
            else { bar.lamp = .idle; bar.state = "IDLE" }
        }
        bar.hovered = hover
        return bar
    }

    /// Status text on the black screen until video arrives, and its clickable parts; once video is up, text that erases it.
    private func splash(_ v: Viewport, frames: Int, now: Double, spin: String, deadlines: inout [Double]) -> String {
        var output = ""
        let screenCells = v.screenCells
        let splashRow = screenCells.row + screenCells.rows / 2 - 1
        if frames == 0 || link != .live {
            var lines: [[Span]]
            // What a click on each part of a line does, by its offset in the line's cells.
            var actions: [Int: [(columns: Range<Int>, action: Action)]] = [:]
            switch link {
            case .off:
                // Nothing is coming: no spinner, and what can be done about it.
                let start = "⏎ \(startWord)", devices = "⌃P Devices", quit = "⌃] Quit", gap = "   "
                lines = [[Span("○", Theme.faint)], [Span(offText, Theme.text)],
                         [Span(start, Theme.accent), Span(gap), Span(devices, Theme.muted), Span(gap), Span(quit, Theme.muted)]]
                let startEnd = start.count, devicesStart = startEnd + gap.count
                actions[2] = [(0..<startEnd, .boot), (devicesStart..<(devicesStart + devices.count), .menu)]
            case .connecting(let text), .waiting(let text):
                deadlines.append(now + 0.08)
                lines = [[Span(spin, Theme.accent)], [Span(text, Theme.text)], [Span(device.name, Theme.faint)]]
            case .live:
                deadlines.append(now + 0.08)
                lines = [[Span(spin, Theme.accent)], [Span("Waiting for the first frame", Theme.text)], [Span(device.name, Theme.faint)]]
            }
            if screenCells.columns > 4 {
                for (offset, line) in lines.enumerated() {
                    let fittedLine = line.truncated(screenCells.columns)
                    let pad = max(0, (screenCells.columns - fittedLine.width) / 2)
                    output += Box.line(column: screenCells.column, row: splashRow + offset, width: screenCells.columns, [Span(String(repeating: " ", count: pad))] + fittedLine)
                    for part in actions[offset] ?? [] where part.columns.upperBound <= fittedLine.width {
                        let first = screenCells.column + pad + part.columns.lowerBound
                        hits.append(Hit(row: splashRow + offset, columns: first...(first + part.columns.count - 1), action: part.action))
                    }
                }
            }
            firstFrameShown = false
        } else if !firstFrameShown {
            firstFrameShown = true
            if screenCells.columns > 4 {
                for offset in 0..<3 { output += Box.line(column: screenCells.column, row: splashRow + offset, width: screenCells.columns, []) }
            }
        }
        return output
    }

    /// Shows `wanted` as chrome image `id` when it differs from what was drawn (or every image is being sent again),
    /// and takes the image away when nothing is wanted. `drawn` keeps what is on screen; the test layout follows it.
    private func syncImage<Item: Equatable>(_ wanted: Item?, _ drawn: ReferenceWritableKeyPath<Viewer, Item?>, id: Int, z: Int, repaint: Bool, exportOnRemove: Bool,
                                            at place: (Item) -> (column: Int, row: Int, width: Int, height: Int),
                                            draw: (Item, Palette, UnsafeMutableRawPointer) -> Void) {
        guard let wanted else {
            guard self[keyPath: drawn] != nil else { return }
            uploader.remove(id: id); self[keyPath: drawn] = nil
            if exportOnRemove { exportLayoutForTests() }
            return
        }
        guard wanted != self[keyPath: drawn] || repaint else { return }
        let palette = Theme.palette, at = place(wanted)
        uploader.show(id: id, z: z, column: at.column, row: at.row, width: at.width, height: at.height) { draw(wanted, palette, $0) }
        self[keyPath: drawn] = wanted
        exportLayoutForTests()
    }

    /// The latest action's result, while it is fresh.
    private func currentToast(now: Double, deadlines: inout [Double]) -> (text: String, ok: Bool)? {
        guard let last = activity.last, now - last.at < (last.ok ? 2.5 : 6) else { return nil }
        deadlines.append(last.at + (last.ok ? 2.5 : 6))
        return (last.text, last.ok)
    }

    /// For the end-to-end tests: what the header says, and where each side bar button is in grid pixels,
    /// written to $SIMPANE_TEST_LAYOUT.
    private func exportLayoutForTests() {
        guard let path = ProcessInfo.processInfo.environment["SIMPANE_TEST_LAYOUT"] else { return }
        var buttons: [[String: Any]] = []
        if let bar = drawnSidebar {
            for (rect, part) in bar.layout() {
                let label: String
                switch part {
                case .toggle: label = bar.collapsed ? "Show side bar" : "Hide side bar"
                case .button(let i), .readout(let i): label = bar.buttons[i].label
                case .heading: continue
                }
                buttons.append(["label": label, "x": Int(rect.midX) + (bar.column - 1) * bar.cellWidth, "y": Int(rect.midY) + (bar.row - 1) * bar.cellHeight])
            }
        }
        if let bar = drawnHeader {
            let parts = bar.layout()
            for (label, wanted) in [("Simulator menu", HeaderBar.Part.device), ("More", .more)] {
                for (rect, part) in parts where part == wanted { buttons.append(["label": label, "x": Int(rect.midX), "y": Int(rect.midY)]) }
            }
        }
        if let card = drawnCard {
            for (rect, index) in card.rowRects() {
                buttons.append(["label": "row:" + card.rows[index].title, "x": Int(rect.midX) + (card.column - 1) * card.cellWidth, "y": Int(rect.midY) + (card.row - 1) * card.cellHeight])
            }
        }
        let layout: [String: Any] = ["buttons": buttons, "header": drawnHeader?.words ?? "", "card": drawnCard?.words ?? "", "toast": drawnToast?.text ?? ""]
        if let data = try? JSONSerialization.data(withJSONObject: layout) { try? data.write(to: URL(fileURLWithPath: path)) }
    }

    /// The side bar's buttons as they should look now.
    private func sidebarButtons(now: Double, deadlines: inout [Double]) -> [Sidebar.Button] {
        func pressed(_ action: Action) -> Bool {
            guard let flash, flash.action == action, now - flash.at < 0.18 else { return false }
            deadlines.append(flash.at + 0.18)
            return true
        }
        let android = device.platform == .android
        return Sidebar.actions(device: host.buttons).map { action in
            var button: Sidebar.Button
            switch action {
            case .home: button = .init(action: action, symbol: "house", label: "Home", dimmed: readOnly)
            case .lock: button = .init(action: action, symbol: android ? "power" : "lock", label: android ? "Power" : "Lock", dimmed: readOnly)
            case .back: button = .init(action: action, symbol: "chevron.backward", label: "Back", dimmed: readOnly)
            case .reload: button = .init(action: action, symbol: "arrow.clockwise", label: "Reload", dimmed: readOnly)
            case .fold:
                // The pose it is in now; a press moves to the next one.
                let duo = (host as? IOSDevice)?.duo
                let pose = duo?.pose ?? (duo?.current == .cover ? .closed : .open)
                let symbol = switch pose { case .closed: "book.closed"; case .book: "book"; case .open: "rectangle.split.2x1" }
                button = .init(action: action, symbol: symbol, label: pose == .book ? "Half" : pose == .open ? "Open" : "Closed", dimmed: readOnly)
            case .screenshot: button = .init(action: action, symbol: "camera", label: "Shot")
            case .record:
                if let recording {
                    let seconds = Int(Date().timeIntervalSince(recording.started))
                    button = .init(action: action, symbol: "stop.fill", label: Elapsed.clock(seconds), tint: .red, active: true)
                } else { button = .init(action: action, symbol: "record.circle", label: "Record") }
            case .zoomIn: button = .init(action: action, symbol: "plus.magnifyingglass", label: "Zoom in")
            case .zoomToggle: button = .init(action: action, symbol: "", label: abs(zoom - 1) < 0.01 ? "Fit" : "\(Int((zoom * 100).rounded()))%")
            case .zoomOut: button = .init(action: action, symbol: "minus.magnifyingglass", label: "Zoom out")
            case .tools: button = .init(action: action, symbol: tools != nil ? "wrench.and.screwdriver.fill" : "wrench.and.screwdriver", label: "Tools", tint: tools != nil ? .accent : .normal, active: tools != nil)
            case .logs: button = .init(action: action, symbol: "text.alignleft", label: "Logs", tint: logTail != nil ? .accent : .normal, active: logTail != nil)
            case .control:
                button = readOnly ? .init(action: action, symbol: "hand.raised.slash", label: "View only", tint: .accent)
                                  : .init(action: action, symbol: "hand.tap", label: "Control")
            default: button = .init(action: action, symbol: "questionmark", label: "")
            }
            button.pressed = pressed(action)
            return button
        }
    }

    /// The open panel as a card, or nil.
    private func currentCard(viewport v: Viewport) -> Card? {
        let keys: (String, String) -> (String, String) = { ($0, $1) }
        let card: Card, anchor: Card.Anchor
        // Under a header item, beside a side bar button, or under the header's right end.
        func headerAnchor(_ part: HeaderBar.Part) -> Card.Anchor {
            if let rect = drawnHeader?.layout().first(where: { $0.part == part })?.rect {
                return part == .more ? .belowRight(right: Int(rect.maxX)) : .below(x: Int(rect.minX))
            }
            return .below(x: v.cellWidth)
        }
        func sidebarAnchor(_ action: Action) -> Card.Anchor {
            if let bar = drawnSidebar, !bar.collapsed,
               let (rect, _) = bar.layout().first(where: { if case .button(let i) = $0.part { return bar.buttons[i].action == action }; return false }) {
                return .beside(barX: (bar.column - 1) * bar.cellWidth + Int(bar.panel.minX), buttonY: (bar.row - 1) * bar.cellHeight + Int(rect.midY))
            }
            return .belowRight(right: (columns - 1) * v.cellWidth)
        }
        if let index = moreIndex {
            card = Card(title: "Actions", rows: moreActions().map { Card.Row(title: $0.name, detail: $0.detail, action: $0.action) }, selected: index,
                        hint: [keys("↑↓", "choose"), keys("⏎", "run"), keys("esc", "close")])
            anchor = headerAnchor(.more)
        } else if let items = menu {
            let rows = items.isEmpty ? [Card.Row(title: "Loading…", enabled: false)]
                : items.map { Card.Row(title: $0.name, detail: ($0.isBooted ? "" : "Off · ") + "\($0.deviceType) · \($0.runtime)" + (agentSummary($0).map { " · " + $0 } ?? ""), checked: $0.configKey == device.configKey,
                                       live: $0.isBooted, stopped: !$0.isBooted, action: .select($0.configKey)) }
            card = Card(title: "Devices", rows: rows, selected: items.isEmpty ? nil : menuIndex,
                        hint: [keys("↑↓", "choose"), keys("⏎", "open"), keys("esc", "close")])
            anchor = headerAnchor(.device)
        } else if let picker {
            card = Card(title: "Frame", rows: FrameFinish.allCases.map { Card.Row(title: $0.displayName, swatch: $0.band, checked: $0 == picker.original, action: .pickFrame($0)) },
                        selected: picker.index, hint: [keys("↑↓", "try"), keys("⏎", "keep"), keys("esc", "undo")])
            anchor = headerAnchor(.device)
        } else if let tools {
            card = Card(title: device.platform == .ios ? "Simulator tools" : "Emulator tools", rows: toolList().map { Card.Row(title: $0.name, detail: $0.detail, enabled: $0.enabled, action: .tool($0.tool)) },
                        selected: tools, hint: [keys("↑↓", "choose"), keys("⏎", "apply"), keys("esc", "close")])
            anchor = sidebarAnchor(.tools)
        } else if showStats {
            let m = metrics.snapshot(), counters = source?.snapshotCounters(), memory = Double(processUsage().memory) / 1_048_576
            let lines: [(String, String)] = [
                ("Change → draw command", m.changeToCommand.summary),
                ("Scale and copy", m.convert.summary),
                ("Terminal reply", m.ack.summary),
                ("Mouse → touch", m.inputToTouch.summary),
                ("Touch → screen change", m.touchToChange.summary),
                ("Callbacks / changes", "\(counters?.notified ?? 0) / \(m.changed)"),
                ("Drawn / folded / torn", "\(m.drawn) / \(m.coalesced) / \(m.torn)"),
                ("Reply timeouts", "\(m.ackTimeouts)"),
                ("simpane CPU / memory", String(format: "%.1f %% / %.0f MB", cpuPercent, memory)),
            ]
            card = Card(title: "Timing", rows: lines.map { Card.Row(title: $0.0, detail: $0.1) }, selected: nil,
                        hint: [keys("", "median / 99 %"), keys("⌃N", "close")], digits: true)
            anchor = .belowRight(right: (columns - 1) * v.cellWidth)
        } else {
            return nil
        }
        return card.placed(anchor: anchor, gridWidth: columns * v.cellWidth, gridHeight: rows * v.cellHeight, top: focus ? 0 : 2 * v.cellHeight,
                           cellWidth: v.cellWidth, cellHeight: v.cellHeight)
    }

    private func drawLogs(_ panel: (column: Int, row: Int, columns: Int, rows: Int)) -> String {
        guard panel.columns >= 12, panel.rows >= 3 else { return "" }
        let snapshot = logTail?.snapshot ?? (lines: [], ended: nil)
        let width = panel.columns, inner = width - 4
        var output = ""
        let close = " ⌃O close "
        let title = [Span("╭─ ", Theme.border), Span("Logs", Theme.bold + Theme.accent), Span(" · " + logTitle + " ", Theme.muted)].truncated(width - close.count - 2)
        output += Box.line(column: panel.column, row: panel.row, width: width,
                           title + [Span(String(repeating: "─", count: max(0, width - title.width - close.count - 1)), Theme.border), Span(close, Theme.faint), Span("╮", Theme.border)])
        hits.insert(Hit(row: panel.row, columns: panel.column...(panel.column + width - 1), action: .logs), at: 0)
        let room = panel.rows - 2
        var lines: [[Span]] = snapshot.lines.suffix(room).map { line in
            let style = line.level.map { "EF".contains($0) ? Theme.red : "D".contains($0) ? Theme.faint : Theme.text } ?? Theme.text
            return (line.time.isEmpty ? [] : [Span(String(line.time.suffix(12)) + " ", Theme.faint)]) + [Span(line.text, style)]
        }
        if lines.isEmpty { lines = [[Span(snapshot.ended.map { $0.isEmpty ? "Stopped" : $0 } ?? "Waiting for log messages…", Theme.faint)]] }
        for offset in 0..<room {
            let content = offset < lines.count ? lines[offset].truncated(inner) : []
            output += Box.line(column: panel.column, row: panel.row + 1 + offset, width: width,
                               [Span("│ ", Theme.border)] + content + [Span(String(repeating: " ", count: max(0, inner - content.width)) + " │", Theme.border)])
        }
        output += Box.line(column: panel.column, row: panel.row + panel.rows - 1, width: width, [Span("╰" + String(repeating: "─", count: max(0, width - 2)) + "╯", Theme.border)])
        return output
    }
}
