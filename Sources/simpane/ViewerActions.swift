import Foundation
import SimBridge
import SimpaneCore

// What the toolbar, the shortcuts and the panels do.

extension Viewer {
    func perform(_ action: Action) {
        flash = (action, uptime()); chromeDirty = true
        switch action {
        case .menu: menu == nil ? openMenu() : closePanels()
        case .more: if moreIndex == nil { closePanels(); moreIndex = 0 } else { closePanels() }
        case .frames: picker == nil ? openFramePicker() : closeFramePicker(keep: true)
        case .pickFrame(let option): previewFrame(option)
        case .select(let udid): closePanels(); switchDevice(to: udid)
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
            guard controlAllowed() else { return }
            hid?.press(.lock, down: true); hid?.press(.lock, down: false); note("lock", ok: true)
        case .screenshot: screenshot()
        case .record: recording == nil ? startRecording() : stopRecording()
        case .appearance: toggleAppearance()
        case .reload:
            guard controlAllowed() else { return }
            typist?.chord(HIDKeys.leftCommand, 0x15); note("Reload (⌘R)", ok: true)
        case .tools: tools == nil ? openTools() : closePanels()
        case .tool(let tool): if let index = toolList().firstIndex(where: { $0.tool == tool }) { tools = index }; runTool(tool)
        case .logs: toggleLogs()
        case .stats: showStats.toggle(); previousChrome = ""; if !showStats { relayout(clear: true) }
        case .control:
            guard hid != nil else { note("Input is not available: \(SimRuntime.needsNewHIDTransport ? "this Xcode needs a newer simpane" : "the simulator is not reachable")", ok: false); return }
            viewOnly.toggle(); send(finger.cancel(), at: uptime())
            note(viewOnly ? "View only — select Enable control to interact" : "Control enabled — click, drag or scroll", ok: true)
        }
    }

    func controlAllowed() -> Bool {
        if readOnly { note("View only — select Enable control to interact", ok: false); return false }
        if case .waiting(let message) = link { note(message, ok: false); return false }
        return true
    }

    /// The Home button. If nothing moved after it, the simulator ignored the button (Xcode 26 can), so bring the home screen forward.
    func pressHome() {
        guard controlAllowed(), let hid else { return }
        send(finger.cancel(), at: uptime())
        hid.pressHomeButton(down: true); hid.pressHomeButton(down: false)
        homeCheck = (uptime() + 0.4, source?.snapshotCounters().changed ?? 0)
        note("home", ok: true)
    }
    func finishHome(_ changedBefore: Int) {
        homeCheck = nil
        guard let hid, (source?.snapshotCounters().changed ?? 0) == changedBefore else { return }
        DispatchQueue.global(qos: .userInitiated).async { hid.showHomeScreen() }
    }

    func switchDevice(to udid: String) {
        guard udid != device.udid, let info = SimRuntime.simulator(udid: udid) else { return }
        stopRecording()
        if logTail != nil { toggleLogs() }
        zoom = 1; pan = (0.5, 0.5); dark = nil; statusBarClean = nil; textSize = nil; locationIndex = nil
        finish = config.frames[udid].flatMap(FrameFinish.init(rawValue:)) ?? .graphite
        attach(info)
        refreshAppearance()
        note("switched to \(info.name)", ok: true)
    }

    func screenshot() {
        let url = outputURL(device: device.name, kind: "screenshot", ext: "png"), udid = device.udid
        background({ try Shell.simctl(["io", udid, "screenshot", "--type=png", url.path], timeout: 20) }) { [weak self] result in
            switch result {
            case .success: self?.note("Screenshot saved to \(url.deletingLastPathComponent().lastPathComponent)", ok: true)
            case .failure(let error): self?.note("Screenshot failed: \(error)", ok: false)
            }
        }
    }

    func startRecording() {
        let movie = FileManager.default.temporaryDirectory.appendingPathComponent("simpane-\(UUID().uuidString).mov")
        do { recording = try Recording(udid: device.udid, movie: movie); note("Recording…", ok: true) }
        catch { note("Recording failed: \(error)", ok: false) }
    }
    func stopRecording() {
        guard let current = recording else { return }
        recording = nil
        note("Saving the recording…", ok: true)
        background({ current.stop() }) { [weak self] _ in self?.finishRecording(current, announce: true) }
    }
    /// Moves a finished recording to the Desktop.
    func finishRecording(_ finished: Recording, announce: Bool) {
        let output = outputURL(device: device.name, kind: "recording", ext: "mov")
        do {
            try FileManager.default.moveItem(at: finished.movie, to: output)
            if announce { note("Recording saved to \(output.deletingLastPathComponent().lastPathComponent)", ok: true) }
        } catch { if announce { note("Recording failed: \(error.localizedDescription)", ok: false) } }
    }

    func refreshAppearance() {
        let udid = device.udid
        background({ try Shell.simctl(["ui", udid, "appearance"], timeout: 10).trimmingCharacters(in: .whitespacesAndNewlines) }) { [weak self] result in
            guard let self, udid == self.device.udid else { return }
            let value = try? result.get()
            self.dark = value == "dark" ? true : value == "light" ? false : nil
            self.chromeDirty = true
        }
    }
    func toggleAppearance() {
        guard controlAllowed(), let dark else { return }
        let udid = device.udid, target = dark ? "light" : "dark"
        background({ try Shell.simctl(["ui", udid, "appearance", target], timeout: 10) }) { [weak self] result in
            switch result {
            case .success: self?.dark = !dark; self?.note("\(target) mode", ok: true)
            case .failure(let error): self?.note("Appearance failed: \(error)", ok: false)
            }
        }
    }

    // MARK: Panels

    func openMenu() {
        if picker != nil { closeFramePicker(keep: true) }
        if tools != nil || moreIndex != nil { closePanels() }
        menu = []; menuIndex = 0
        background({ SimRuntime.simulators().filter(\.isBooted) }) { [weak self] result in
            guard let self, self.menu != nil, let items = try? result.get() else { return }
            self.menu = items; self.menuIndex = items.firstIndex(where: { $0.udid == self.device.udid }) ?? 0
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
        config.frames[device.udid] = finish.rawValue; config.save()
        note("Frame: \(finish.displayName)", ok: true)
    }

    // MARK: Tools

    struct ToolRow { let tool: Tool; let name: String; let detail: String; let enabled: Bool }
    static let places: [(name: String, coordinate: String)] = [
        ("Cupertino", "37.3349,-122.0090"), ("New York", "40.7580,-73.9855"), ("London", "51.5072,-0.1276"),
        ("Tokyo", "35.6595,139.7005"), ("Bengaluru", "12.9716,77.5946")]

    func toolList() -> [ToolRow] {
        let canChange = !readOnly, app = options.app
        let place = locationIndex.map { Self.places[$0].name } ?? "not set"
        var list = [
            ToolRow(tool: .reload, name: "Reload app", detail: "⌘R", enabled: canChange),
            ToolRow(tool: .devMenu, name: "Developer menu", detail: "⌘D", enabled: canChange),
            ToolRow(tool: .shake, name: "Shake", detail: "", enabled: canChange),
            ToolRow(tool: .statusBar, name: "Clean status bar", detail: statusBarClean == nil ? "…" : statusBarClean! ? "on · 9:41" : "off", enabled: canChange),
            ToolRow(tool: .dark, name: "Dark mode", detail: dark == nil ? "…" : dark! ? "on" : "off", enabled: canChange && dark != nil),
            ToolRow(tool: .textLarger, name: "Larger text", detail: textSize ?? "…", enabled: canChange),
            ToolRow(tool: .textSmaller, name: "Smaller text", detail: textSize ?? "…", enabled: canChange),
            ToolRow(tool: .location, name: "Location", detail: place, enabled: canChange),
        ]
        if let app {
            list += [ToolRow(tool: .push, name: "Test notification", detail: app, enabled: canChange),
                     ToolRow(tool: .grant, name: "Allow all permissions", detail: app, enabled: canChange),
                     ToolRow(tool: .resetPermissions, name: "Reset permissions", detail: app, enabled: canChange)]
        }
        list.append(ToolRow(tool: .scrollSpeed, name: "Scroll speed", detail: "‹ \(Int((scrollGain * 100).rounded()))% ›", enabled: true))
        list.append(ToolRow(tool: .logs, name: "Show logs", detail: app ?? "all processes", enabled: true))
        return list
    }

    func openTools() {
        if menu != nil || picker != nil || moreIndex != nil { closePanels() }
        tools = 0; previousChrome = ""
        refreshAppearance()
        let udid = device.udid
        background({ ((try? Shell.simctl(["status_bar", udid, "list"], timeout: 10)), (try? Shell.simctl(["ui", udid, "content_size"], timeout: 10))) }) { [weak self] result in
            guard let self, udid == self.device.udid, let (overrides, size) = try? result.get() else { return }
            self.statusBarClean = overrides.map { $0.contains("9:41") }
            self.textSize = size?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.chromeDirty = true
        }
    }

    func runTool(_ tool: Tool) {
        guard let row = toolList().first(where: { $0.tool == tool }) else { return }
        guard row.enabled else { note(viewOnly ? "View only — select Enable control first" : "\(row.name) is not available", ok: false); return }
        switch tool {
        case .logs: closePanels(); toggleLogs(); return
        case .scrollSpeed: stepScrollSpeed(1, wrap: true); return
        case .dark: toggleAppearance(); return
        case .reload: typist?.chord(HIDKeys.leftCommand, 0x15); note("Reload (⌘R)", ok: true); return
        case .devMenu: typist?.chord(HIDKeys.leftCommand, 0x07); note("Developer menu (⌘D)", ok: true); return
        default: break
        }
        guard !toolBusy else { return }
        toolBusy = true
        let udid = device.udid, app = options.app
        let clean = !(statusBarClean ?? false), nextPlace = locationIndex.map { $0 + 1 } ?? 0
        background({ () throws -> String in
            switch tool {
            case .shake:
                try Shell.simctl(["spawn", udid, "notifyutil", "-p", "com.apple.UIKit.SimulatorShake"]); return "Shake"
            case .statusBar:
                if clean {
                    try Shell.simctl(["status_bar", udid, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
                                      "--cellularMode", "active", "--cellularBars", "4", "--operatorName", "", "--batteryState", "charged", "--batteryLevel", "100"])
                } else { try Shell.simctl(["status_bar", udid, "clear"]) }
                return clean ? "Status bar: 9:41, full battery" : "Status bar restored"
            case .textLarger, .textSmaller:
                try Shell.simctl(["ui", udid, "content_size", tool == .textLarger ? "increment" : "decrement"])
                return "size:" + (try Shell.simctl(["ui", udid, "content_size"])).trimmingCharacters(in: .whitespacesAndNewlines)
            case .location:
                if nextPlace < Self.places.count { try Shell.simctl(["location", udid, "set", Self.places[nextPlace].coordinate]); return "Location: \(Self.places[nextPlace].name)" }
                try Shell.simctl(["location", udid, "clear"]); return "Location cleared"
            case .push:
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("simpane-push-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: file) }
                try JSONSerialization.data(withJSONObject: ["aps": ["alert": ["title": "simpane", "body": "Test notification"], "sound": "default"]]).write(to: file)
                try Shell.simctl(["push", udid, app ?? "", file.path]); return "Notification sent to \(app ?? "")"
            case .grant, .resetPermissions:
                try Shell.simctl(["privacy", udid, tool == .grant ? "grant" : "reset", "all", app ?? ""])
                return tool == .grant ? "\(app ?? "") may use everything" : "\(app ?? "") will ask for permissions again"
            case .dark, .logs, .reload, .devMenu, .scrollSpeed: return ""
            }
        }) { [weak self] result in
            guard let self else { return }
            self.toolBusy = false
            switch result {
            case .failure(let error): self.note("\(row.name): \(error)", ok: false)
            case .success(let message):
                switch tool {
                case .statusBar: self.statusBarClean = clean; self.note(message, ok: true)
                case .textLarger, .textSmaller: self.textSize = String(message.dropFirst(5)); self.note("Text size: \(self.textSize ?? "")", ok: true)
                case .location: self.locationIndex = nextPlace < Self.places.count ? nextPlace : nil; self.note(message, ok: true)
                default: self.note(message, ok: true)
                }
            }
        }
    }

    /// Moves to the next slower or faster scroll speed and remembers it. ⏎ wraps around; ← → stop at the ends.
    func stepScrollSpeed(_ step: Int, wrap: Bool = false) {
        let gains = Self.scrollGains
        let current = gains.enumerated().min(by: { abs($0.element - scrollGain) < abs($1.element - scrollGain) })?.offset ?? 4
        let next = wrap ? (current + step + gains.count) % gains.count : min(gains.count - 1, max(0, current + step))
        scrollGain = gains[next]
        config.scrollGain = scrollGain; config.save()
        note("Scroll speed \(Int((scrollGain * 100).rounded()))%", ok: true)
    }

    func toggleLogs() {
        if let tail = logTail { tail.stop(); logTail = nil; relayout(clear: true); return }
        do {
            let tail = try LogTail(udid: device.udid, bundle: options.app)
            let flag = logFlag
            // Logs can arrive hundreds of lines a second; redraw the panel at most ten times a second.
            tail.onLines = { [weak self] in if flag.raise() { self?.post { guard let self else { return }; self.chromeDeadline = min(self.chromeDeadline ?? .infinity, uptime() + 0.1) } } }
            logTail = tail; logTitle = options.app ?? "all processes"
            relayout(clear: true)
        } catch { note("Logs: \(error)", ok: false) }
    }

    // MARK: Stats

    func logStats() {
        let m = metrics.snapshot(), usage = processUsage(), counters = source?.snapshotCounters()
        var line = ""
        if !loggedTerminal, let v = viewport {
            loggedTerminal = true
            line = "\(ISO8601DateFormatter().string(from: Date())) terminal \(columns)x\(rows) cells of \(v.cellWidth)x\(v.cellHeight) px (\(cell == nil ? "from the window size" : "reported")), pixel mouse \(pixelMouse), phone drawn \(v.screenRect.width)x\(v.screenRect.height) px at \(String(format: "%.2f", v.scale / (device.scale > 0 ? device.scale : 3))) of native, max \(Int(options.maxFPS)) fps\n"
        }
        line += String(format: "%@ fps=%.0f notified=%d changed=%d drawn=%d folded=%d torn=%d ackTimeouts=%d change→command=[%@] convert=[%@] reply=[%@] input→touch=[%@] touch→change=[%@] cpu=%.1f%% mem=%.0fMB\n",
                          ISO8601DateFormatter().string(from: Date()), fps, counters?.notified ?? 0, m.changed, m.drawn, m.coalesced, m.torn, m.ackTimeouts,
                          m.changeToCommand.summary, m.convert.summary, m.ack.summary, m.inputToTouch.summary, m.touchToChange.summary, cpuPercent, Double(usage.memory) / 1_048_576)
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/simpane")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(device.udid).log")
        if let handle = try? FileHandle(forWritingTo: url) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
        else { try? Data(line.utf8).write(to: url) }
        sampleUsage()
    }
    /// Updates `cpuPercent` from the CPU time used since the last sample.
    func sampleUsage() {
        let usage = processUsage(), now = uptime()
        if usageSample.at > 0, now > usageSample.at { cpuPercent = (usage.cpu - usageSample.cpu) / (now - usageSample.at) * 100 }
        usageSample = (usage.cpu, now)
    }
}

extension Viewer {
    /// The side bar's actions as a list, for the ⋯ menu.
    func moreActions() -> [(action: Action, name: String, detail: String)] {
        let fitted = abs(zoom - 1) < 0.01
        return [
            (.home, "Home", "⌃B"), (.lock, "Lock", "⌃L"), (.reload, "Reload app", "⌘R"),
            (.screenshot, "Screenshot", "⌃S"), (.record, recording == nil ? "Record" : "Stop recording", "⌃R"),
            (.zoomIn, "Zoom in", ""), (.zoomOut, "Zoom out", ""), (fitted ? .zoomActual : .zoomFit, fitted ? "Actual size" : "Fit", ""),
            (.tools, "Tools", "⌃T"), (.logs, logTail == nil ? "Show logs" : "Hide logs", "⌃O"),
            (.control, readOnly ? "Enable control" : "View only", ""),
        ]
    }
}
