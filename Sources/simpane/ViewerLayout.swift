import Foundation
import SimBridge
import SimpaneCore

extension Viewer {
    // MARK: Layout

    func relayout(clear: Bool = false) {
        var size = winsize()
        _ = ioctl(1, TIOCGWINSZ, &size)
        let newColumns = max(1, Int(size.ws_col)), newRows = max(3, Int(size.ws_row))
        let resized = newColumns != columns || newRows != rows
        columns = newColumns; rows = newRows
        guard ready else { return }
        // The terminal's own answer is exact; the window size divided by the grid is a fallback.
        let cw = cell?.width ?? (size.ws_xpixel > 0 ? Int(size.ws_xpixel) / columns : 8)
        let ch = cell?.height ?? (size.ws_ypixel > 0 ? Int(size.ws_ypixel) / rows : 16)
        // A one-line header and a blank line, then the phone with its side bar.
        let top = focus ? 1 : 3, bottom = rows
        var regionColumns = columns, phoneRows = max(1, bottom - top + 1)
        logPanel = nil
        if logTail != nil {
            if columns >= 100 {
                let width = min(110, max(40, columns * 45 / 100))
                logPanel = (columns - width + 1, top, width, phoneRows); regionColumns = columns - width - 1
            } else if phoneRows >= 12 {
                let height = max(5, phoneRows * 2 / 5)
                logPanel = (1, bottom - height + 1, columns, height); phoneRows -= height
            }
        }
        // The side bar takes what it needs; with too little room it is left out (the keys still work).
        // Its image overlaps the phone's last column, so the bar can sit just past the frame.
        let collapsed = config.sidebarHidden ?? false
        var sidebarColumns = 0, buttonSize = 0
        let deviceButtons = host.buttons
        if !focus, let size = Sidebar.buttonSize(forHeight: phoneRows * ch, cellWidth: cw, device: deviceButtons) {
            let needed = Sidebar.columns(forButton: size, inset: cw + Sidebar.gap(forButton: size), cellWidth: cw, collapsed: collapsed) - 1
            if regionColumns - needed >= 10 { sidebarColumns = needed; buttonSize = size }
        }
        let scale = device.scale > 0 ? device.scale : device.platform == .ios ? 3 : 2.625
        var pixels = device.pixelWidth > 0 ? (Double(device.pixelWidth), Double(device.pixelHeight)) : device.platform == .ios ? (1206.0, 2622.0) : (1080.0, 2400.0)
        if let screenPixels { pixels = (Double(screenPixels.width), Double(screenPixels.height)) }
        // A turned screen: the same device on its side.
        if frameTurn % 2 == 1 { pixels = (pixels.1, pixels.0) }
        let frame = DeviceFrame(screenWidth: pixels.0 / scale, screenHeight: pixels.1 / scale, finish: finish, style: device.platform == .ios ? .iPhone : .pixel, turn: frameTurn)
        let available = regionColumns - sidebarColumns
        var next = Viewport(frame: frame, column: 1, row: top, columns: available, rows: phoneRows, cellWidth: cw, cellHeight: ch, zoom: zoom, pan: pan)
        sidebarGeometry = nil
        if sidebarColumns > 0 {
            // Centre the phone and the bar together. Same region size, so the same scale.
            let group = next.columns + sidebarColumns
            let groupStart = 1 + max(0, (regionColumns - group) / 2)
            next = Viewport(frame: frame, column: groupStart - (available - next.columns) / 2, row: top, columns: available, rows: phoneRows,
                            cellWidth: cw, cellHeight: ch, zoom: zoom, pan: pan)
            let size = min(buttonSize, Sidebar.buttonSize(forHeight: next.rows * ch, cellWidth: cw, device: deviceButtons) ?? buttonSize)
            // The frame's right edge inside the phone's last column.
            let frameRight = next.overflowsX ? Double(next.canvasWidth) : next.originX + next.frame.width * next.scale
            let inset = Int((Double(cw) - (Double(next.canvasWidth) - frameRight)).rounded()) + Sidebar.gap(forButton: size)
            let barColumns = Sidebar.columns(forButton: size, inset: inset, cellWidth: cw, collapsed: collapsed)
            sidebarGeometry = Sidebar(column: next.column + next.columns - 1, row: next.row, width: barColumns * cw, height: next.rows * ch,
                                      cellWidth: cw, cellHeight: ch, button: size, padding: Sidebar.padding(forButton: size), inset: inset, collapsed: collapsed,
                                      deviceActions: deviceButtons)
        }
        let palette = Palette.matching(background: background)
        if palette != Theme.palette { Theme.palette = palette; previousChrome = "" }
        if clear || resized {
            // Not ESC[2J: that also deletes every image, and the phone stays blank until the renderer's next frame,
            // which is what made resizing flicker. The text is erased in drawChrome, in the same synchronized
            // update that redraws it; the images stay where they are until their replacements arrive.
            pendingClear = true; repaintImages = true; previousChrome = ""
            renderer?.invalidate()
        }
        viewport = next
        renderer?.setViewport(next)
        // A device that scales on its side sends frames the size the screen is drawn, never more than it has.
        source?.setDisplaySize(width: next.screenRect.width, height: next.screenRect.height)
        chromeDirty = true
    }

    func setZoom(_ value: Double, resetPan: Bool = false) {
        zoom = min(4, max(0.3, value))
        if resetPan || zoom <= 1 { pan = (0.5, 0.5) }
        relayout()
        let zoomedIn = viewport.map { $0.overflowsX || $0.overflowsY } ?? false
        note("Zoom \(Int((zoom * 100).rounded()))%" + (zoomedIn ? " · scroll to move around, ⌥ scroll for the app" : ""), ok: true)
    }
}
