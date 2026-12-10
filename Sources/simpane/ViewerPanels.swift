import Foundation
import SimpaneCore

extension Viewer {
    // MARK: Panels

    func openMenu() {
        if picker != nil { closeFramePicker(keep: true) }
        if tools != nil || moreIndex != nil { closePanels() }
        menu = []; menuIndex = 0
        // Every device, the stopped ones too: picking one starts it.
        background({ Devices.all() }) { [weak self] result in
            guard let self, self.menu != nil, let items = try? result.get() else { return }
            self.menu = items; self.menuIndex = items.firstIndex(where: { $0.configKey == self.device.configKey }) ?? 0
            self.chromeDirty = true
        }
    }
    func closePanels() {
        guard panelOpen else { return }
        menu = nil; picker = nil; tools = nil; moreIndex = nil
        previousChrome = ""; chromeDirty = true
    }
    func openFramePicker() {
        if menu != nil || tools != nil || moreIndex != nil { closePanels() }
        picker = (finish, FrameFinish.allCases.firstIndex(of: finish) ?? 0)
        previousChrome = ""
    }
    /// Shows a finish on the phone without saving it.
    func previewFrame(_ option: FrameFinish) {
        if picker != nil { picker!.index = FrameFinish.allCases.firstIndex(of: option) ?? 0 }
        previousChrome = ""
        guard option != finish else { return }
        finish = option
        relayout()
    }
    func closeFramePicker(keep: Bool) {
        guard let original = picker?.original else { return }
        closePanels()
        if !keep { previewFrame(original); return }
        guard finish != original else { return }
        config.frames[device.configKey] = finish.rawValue; config.save()
        note("Frame: \(finish.displayName)", ok: true)
    }


    /// The side bar's actions as a list, for the ⋯ menu.
    func moreActions() -> [(action: Action, name: String, detail: String)] {
        let fitted = abs(zoom - 1) < 0.01
        let head: [(action: Action, name: String, detail: String)] = [(.home, "Home", "⌃B")] + (device.platform == .android ? [(.back, "Back", "esc")] : [])
        let fold: [(action: Action, name: String, detail: String)] = host.buttons.contains(.fold) ? [(.fold, "Fold", "")] : []
        return head + fold + [
            (.lock, device.platform == .ios ? "Lock" : "Power", "⌃L"), (.reload, "Reload app", device.platform == .ios ? "⌘R" : "R R"),
            (.screenshot, "Screenshot", "⌃S"), (.record, recording == nil ? "Record" : "Stop recording", "⌃R"),
            (.zoomIn, "Zoom in", ""), (.zoomOut, "Zoom out", ""), (fitted ? .zoomActual : .zoomFit, fitted ? "Actual size" : "Fit", ""),
            (.tools, "Tools", "⌃T"), (.logs, logTail == nil ? "Show logs" : "Hide logs", "⌃O"),
            (.control, readOnly ? "Enable control" : "View only", ""),
        ]
    }
}
