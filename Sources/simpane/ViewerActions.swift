import Foundation
import SimpaneCore

// What the toolbar, the shortcuts and the panels do.

extension Viewer {
    static let viewOnlyHint = "View only — select Enable control to interact"
    /// Says why an input was ignored.
    func noteViewOnly() { note(Self.viewOnlyHint, ok: false) }

    func perform(_ action: Action) {
        flash = (action, uptime()); chromeDirty = true
        switch action {
        case .menu: menu == nil ? openMenu() : closePanels()
        case .more: if moreIndex == nil { closePanels(); moreIndex = 0 } else { closePanels() }
        case .frames: picker == nil ? openFramePicker() : closeFramePicker(keep: true)
        case .pickFrame(let option): previewFrame(option)
        case .select(let key): closePanels(); switchDevice(to: key)
        case .boot: if link == .off { startDevice() }
        case .zoomOut: setZoom(Self.zoomSteps.last(where: { $0 < zoom - 0.001 }) ?? 0.3)
        case .zoomIn: setZoom(Self.zoomSteps.first(where: { $0 > zoom + 0.001 }) ?? 4)
        case .zoomFit: setZoom(1, resetPan: true)
        case .zoomToggle: perform(abs(zoom - 1) < 0.01 ? .zoomActual : .zoomFit)
        case .sidebar:
            config.sidebarHidden = !(config.sidebarHidden ?? false); config.save()
            hoverPoint = nil; relayout(clear: true)
        // One simulator framebuffer pixel per screen pixel.
        case .zoomActual: if let viewport { setZoom((device.scale > 0 ? device.scale : 3) / viewport.fitScale, resetPan: true) }
        case .home: pressHome()
        case .lock:
            guard controlAllowed(), let input else { return }
            host.press(.lock, input: input); note(device.platform == .ios ? "lock" : "power", ok: true)
        case .back:
            guard controlAllowed(), let input else { return }
            send(finger.cancel(), at: uptime())
            host.press(.back, input: input); note("back", ok: true)
        case .screenshot: screenshot()
        case .record: recording == nil ? startRecording() : stopRecording()
        case .appearance: toggleAppearance()
        case .reload:
            guard controlAllowed(), let typist else { return }
            host.reload(typist); note(device.platform == .ios ? "Reload (⌘R)" : "Reload (R R)", ok: true)
        case .tools: tools == nil ? openTools() : closePanels()
        case .tool(let tool): if let index = toolList().firstIndex(where: { $0.tool == tool }) { tools = index }; runTool(tool)
        case .logs: toggleLogs()
        case .fold: runTool(.fold)
        case .stats: showStats.toggle(); previousChrome = ""; if !showStats { relayout(clear: true) }
        case .control:
            guard input != nil else { note("Input is not available: \(inputProblem)", ok: false); return }
            viewOnly.toggle(); send(finger.cancel(), at: uptime())
            note(viewOnly ? Self.viewOnlyHint : "Control enabled — click, drag or scroll", ok: true)
        }
    }

    func controlAllowed() -> Bool {
        if readOnly { noteViewOnly(); return false }
        switch link {
        case .waiting(let message): note(message, ok: false); return false
        case .off: note("\(offText) · ⏎ to \(startWord.lowercased()) it", ok: false); return false
        default: return true
        }
    }

    /// The Home button. If nothing moved after it, the simulator ignored the button (Xcode 26 can), so bring the home screen forward.
    func pressHome() {
        guard controlAllowed(), let input else { return }
        send(finger.cancel(), at: uptime())
        host.press(.home, input: input)
        if host.homeNeedsCheck { homeCheck = (uptime() + 0.4, source?.snapshotCounters().changed ?? 0) }
        note("home", ok: true)
    }
    func finishHome(_ changedBefore: Int) {
        homeCheck = nil
        guard (source?.snapshotCounters().changed ?? 0) == changedBefore else { return }
        let host = host
        DispatchQueue.global(qos: .userInitiated).async { host.homeFallback() }
    }

    func switchDevice(to key: String) {
        if key == device.configKey { if link == .off { startDevice() }; return }
        guard let info = Devices.find(key: key) else { return }
        stopRecording()
        if logTail != nil { toggleLogs() }
        zoom = 1; pan = (0.5, 0.5); dark = nil; statusBarClean = nil; textSize = nil; locationIndex = nil
        finish = config.frames[key].flatMap(FrameFinish.init(rawValue:)) ?? .graphite
        attach(info)
        refreshAppearance()
        note("switched to \(info.name)", ok: true)
        // Picked from the list while off: that is a request to start it.
        if info.isOff { startDevice() }
    }
}
