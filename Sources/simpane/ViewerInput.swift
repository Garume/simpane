import Foundation
import SimBridge
import SimpaneCore

extension Viewer {
    // MARK: Input

    /// Hands touches to the device, and times how long that took from the moment the bytes were read.
    func send(_ touches: [TouchOut], at readAt: Double) {
        guard !touches.isEmpty, let input else { return }
        for touch in touches { input.touch(down: touch.phase != .up, x: touch.x, y: touch.y, edge: touch.edge) }
        let now = uptime()
        touchClock.mark(now)
        metrics.update { $0.inputToTouch.add(now - readAt) }
    }

    func handle(_ events: [TerminalEvent], at now: Double) {
        for event in events {
            switch event {
            case .quit: quit = true; return
            case .cellPixels(let width, let height):
                guard width > 0, height > 0, cell?.width != width || cell?.height != height else { continue }
                cell = (width, height)
                if ready { relayout(clear: true) }
            case .windowPixels: continue
            case .mode(1016, let value): pixelMouse = value == 1 || value == 3
            case .mode: continue
            case .background(let color): background = color; if ready { relayout() }
            case .deviceAttributes: becomeReady()
            case .graphics(let id, _, _): renderer?.acknowledged(id: id, at: now)
            case .focus(let focused): if !focused { send(finger.cancel(), at: now) }
            case .mouse: handleMouse(event, at: now)
            case .paste(let text):
                guard !panelOpen else { continue }
                if readOnly { noteViewOnly() } else { typist?.paste(text) }
            case .text(let text): if !panelOpen { type(text) }
            case .key(let key): handleKey(key)
            }
        }
    }

    var panelOpen: Bool { menu != nil || picker != nil || tools != nil || moreIndex != nil }

    func type(_ text: String) {
        guard !readOnly else { noteViewOnly(); return }
        typist?.type(text)
    }

    func handleKey(_ key: String) {
        if let index = moreIndex {
            let list = moreActions()
            if let next = ListCursor.step(index, key: key, count: list.count) { moreIndex = next; chromeDirty = true; return }
            switch key {
            case "return": if list.indices.contains(index) { closePanels(); perform(list[index].action) }
            case "escape": closePanels()
            default: break
            }
            chromeDirty = true; return
        }
        if let items = menu {
            if let next = ListCursor.step(menuIndex, key: key, count: items.count) { menuIndex = next; chromeDirty = true; return }
            switch key {
            case "return": if items.indices.contains(menuIndex) { perform(.select(items[menuIndex].configKey)) }
            case "escape", "ctrl+p": closePanels()
            default: break
            }
            chromeDirty = true; return
        }
        if let index = tools {
            let list = toolList()
            if let next = ListCursor.step(index, key: key, count: list.count) { tools = next; chromeDirty = true; return }
            switch key {
            case "return": if list.indices.contains(index) { runTool(list[index].tool) }
            case "left", "right": if list.indices.contains(index), list[index].tool == .scrollSpeed { stepScrollSpeed(key == "right" ? 1 : -1) }
            case "escape", "ctrl+t": closePanels()
            case "ctrl+o": closePanels(); toggleLogs()
            default: break
            }
            chromeDirty = true; return
        }
        if let open = picker {
            let all = FrameFinish.allCases
            if let next = ListCursor.step(open.index, key: key, count: all.count) { previewFrame(all[next]); chromeDirty = true; return }
            switch key {
            case "return", "ctrl+f": closeFramePicker(keep: true)
            case "escape": closeFramePicker(keep: false)
            default: break
            }
            chromeDirty = true; return
        }
        switch key {
        case "ctrl+p": perform(.menu)
        case "ctrl+s": perform(.screenshot)
        case "ctrl+r": perform(.record)
        case "ctrl+b": perform(.home)
        case "ctrl+l": perform(.lock)
        case "ctrl+f": perform(.frames)
        case "ctrl+t": perform(.tools)
        case "ctrl+o": perform(.logs)
        case "ctrl+n": perform(.stats)
        // ⌃Space switches the device between its Latin keyboard and the other one (Japanese, say).
        // iOS does that on Caps Lock; ⌃Space itself is not honoured by the simulator. Android takes ⌃Space.
        case "ctrl+ ":
            guard !readOnly else { break }
            if device.platform == .ios { typist?.key(0x39); note("Switched the simulator's keyboard (Caps Lock)", ok: true) }
            else { typist?.chord(HIDKeys.leftControl, 0x2c); note("Switched the emulator's keyboard layout (⌃Space)", ok: true) }
        case "ctrl+g": focus.toggle(); relayout(clear: true); note(focus ? "Focus mode · ⌃G shows the menus" : "Menus shown · ⌃G for focus mode", ok: true)
        // Android has no Escape habit; its Back button is what Escape means there.
        case "escape" where device.platform == .android: perform(.back)
        case "return" where link == .off: perform(.boot)
        default:
            guard let usage = HIDKeys.usage(forKey: key) else { return }
            guard !readOnly else { noteViewOnly(); return }
            typist?.key(usage)
        }
    }

    func handleMouse(_ event: TerminalEvent, at now: Double) {
        guard case .mouse(let button, let x, let y, let released) = event, let viewport else { return }
        let wheel = button & 64 != 0, motion = button & 32 != 0, shift = button & 4 != 0, left = button & 3 == 0
        // Pixel reports are relative to the grid; cells are 1-based.
        let column = pixelMouse ? max(0, x) / viewport.cellWidth + 1 : x, row = pixelMouse ? max(0, y) / viewport.cellHeight + 1 : y
        func point(clamp: Bool) -> (x: Double, y: Double)? {
            pixelMouse ? viewport.normalized(pixelX: x, pixelY: y, clamp: clamp) : viewport.normalized(column: x, row: y, clamp: clamp)
        }
        let gridX = pixelMouse ? x : (x - 1) * viewport.cellWidth + viewport.cellWidth / 2, gridY = pixelMouse ? y : (y - 1) * viewport.cellHeight + viewport.cellHeight / 2
        // Motion with no button held only moves the hover highlight.
        if motion, button & 3 == 3 {
            let before = hovered()
            hoverPoint = (gridX, gridY)
            if hovered() != before { chromeDirty = true }
            return
        }
        // Chrome buttons act on press; their release is swallowed.
        if !wheel, !motion, !released, left {
            if let card = drawnCard, card.contains(gridX: gridX, y: gridY) {
                pressedChrome = true
                if let index = card.rowIndex(atGridX: gridX, y: gridY), let action = card.rows[index].action {
                    if moreIndex != nil { closePanels() }
                    perform(action)
                }
                return
            }
            if let bar = drawnHeader, let part = bar.part(atGridX: gridX, y: gridY), let action = bar.action(for: part) { pressedChrome = true; perform(action); return }
            if !panelOpen, let bar = drawnSidebar, let part = bar.part(atGridX: gridX, y: gridY), let action = bar.action(for: part) { pressedChrome = true; perform(action); return }
            if let hit = hits.first(where: { $0.row == row && $0.columns.contains(column) }) { pressedChrome = true; perform(hit.action); return }
            if picker != nil { closeFramePicker(keep: true); pressedChrome = true; return }
            if menu != nil || tools != nil { closePanels(); pressedChrome = true; return }
        }
        if pressedChrome { if released { pressedChrome = false }; return }
        if wheel {
            // A zoomed-in phone moves around with the wheel; ⌥ + wheel, or any wheel when the whole
            // phone shows, scrolls the app.
            let horizontal = button & 3 >= 2, option = button & 8 != 0, back = button & 1 == 0
            if (viewport.overflowsX || viewport.overflowsY) && !option {
                let step = viewport.panStep(), sign = back ? -1.0 : 1.0
                if (horizontal || shift || !viewport.overflowsY) && viewport.overflowsX { pan.x = min(1, max(0, pan.x + sign * step.x)) }
                else if viewport.overflowsY { pan.y = min(1, max(0, pan.y + sign * step.y)) }
                relayout(); return
            }
            guard !readOnly, let at = point(clamp: false) else { return }
            // One report is one row of scrolling: move the finger by one cell, the way the content should travel.
            let screen = viewport.screenRect, direction = back ? 1.0 : -1.0
            let dx = horizontal ? direction * Double(viewport.cellWidth) * 2 / Double(screen.width) * scrollGain : 0
            let dy = horizontal ? 0 : direction * Double(viewport.cellHeight) / Double(screen.height) * scrollGain
            send(finger.scroll(dx: dx, dy: dy, atX: at.x, atY: at.y, now: now), at: now)
            return
        }
        guard !readOnly, left else { return }
        if released {
            if let at = point(clamp: true) { send(finger.release(x: at.x, y: at.y, now: now), at: now) }
        } else if motion {
            if finger.isTouching, let at = point(clamp: true) { send(finger.drag(x: at.x, y: at.y, now: now), at: now) }
        } else if let at = point(clamp: false) {
            send(finger.press(x: at.x, y: at.y, now: now), at: now)
        }
    }

    /// What the mouse is over in the header and the side bar.
    func hovered() -> (header: HeaderBar.Part?, sidebar: Sidebar.Part?, card: Int?) {
        guard let hoverPoint else { return (nil, nil, nil) }
        return (drawnHeader?.part(atGridX: hoverPoint.x, y: hoverPoint.y), panelOpen ? nil : drawnSidebar?.part(atGridX: hoverPoint.x, y: hoverPoint.y),
                drawnCard?.rowIndex(atGridX: hoverPoint.x, y: hoverPoint.y))
    }
}
