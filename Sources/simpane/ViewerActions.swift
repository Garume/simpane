import Foundation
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
            note(viewOnly ? "View only — select Enable control to interact" : "Control enabled — click, drag or scroll", ok: true)
        }
    }

    func controlAllowed() -> Bool {
        if readOnly { note("View only — select Enable control to interact", ok: false); return false }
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

    // MARK: SimFleet

    /// Reads SimFleet's agents now and every 5 seconds. Without SimFleet each read fails at once (nothing listens).
    /// The timer's queue is serial for one handler at a time: a slow read delays the next instead of piling up.
    func watchFleet() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: 5, leeway: .seconds(1))
        // SimFleet's status can take a few seconds when it is busy: one slow or failed read keeps the last answer,
        // three in a row (about 15 seconds) mean SimFleet is gone.
        let misses = Locked(0), last = Locked<[String: [SimFleet.Agent]]?>(nil)
        timer.setEventHandler { [weak self] in
            var agents = SimFleet.agents(timeout: 4)
            if agents == nil, misses.update({ $0 += 1; return $0 }) < 3 { agents = last.get() } else if agents != nil { misses.set(0) }
            last.set(agents)
            self?.post {
                guard let self, agents != self.fleetAgents else { return }
                self.fleetAgents = agents; self.chromeDirty = true; self.previousChrome = ""
            }
        }
        timer.resume()
        fleetTimer = timer
    }

    /// The agents SimFleet has on a device, claims first.
    func agents(on info: DeviceInfo) -> [SimFleet.Agent] {
        fleetAgents?[info.platform == .ios ? info.id.uppercased() : info.id] ?? []
    }
    /// One line for the header and the device list: the first agent and how many more.
    func agentSummary(_ info: DeviceInfo) -> String? {
        let list = agents(on: info)
        guard let first = list.first else { return nil }
        return first.label + (list.count > 1 ? " +\(list.count - 1)" : "")
    }

    // MARK: Power

    /// "boot" for a simulator, "start" for an emulator: the words each one's own tools use.
    var startWord: String { device.platform == .ios ? "Boot" : "Start" }
    var startingText: String { "\(device.platform == .ios ? "Booting" : "Starting") \(device.name)…" }
    var offText: String { "\(device.name) is \(device.platform == .ios ? "shut down" : "not running")" }

    /// Starts the device. The screen comes back by itself once it is up.
    func startDevice() {
        bootRequested = uptime()
        link = .waiting(startingText); chromeDirty = true
        renderer?.setVeiled(true)
        let host = host, id = device.id
        background({ try host.boot() }) { [weak self] result in
            guard let self, id == self.device.id, case .failure(let error) = result else { return }
            self.bootRequested = nil
            self.note("Cannot \(self.startWord.lowercased()) \(self.device.name): \(error)", ok: false)
            if self.link != .live { self.link = .off; self.chromeDirty = true }
        }
    }

    func screenshot() {
        let url = outputURL(device: device.name, kind: "screenshot", ext: "png"), host = host
        background({ try host.screenshot(to: url) }) { [weak self] result in
            switch result {
            case .success: self?.note("Screenshot saved to \(url.deletingLastPathComponent().lastPathComponent)", ok: true)
            case .failure(let error): self?.note("Screenshot failed: \(error)", ok: false)
            }
        }
    }

    func startRecording() {
        do { recording = try host.startRecording(); note("Recording…", ok: true) }
        catch { note("Recording failed: \(error)", ok: false) }
    }
    func stopRecording() {
        guard let current = recording else { return }
        recording = nil
        note("Saving the recording…", ok: true)
        background({ current.stop() }) { [weak self] _ in self?.finishRecording(current, announce: true) }
    }
    /// Moves a finished recording to the Desktop.
    func finishRecording(_ finished: ScreenRecording, announce: Bool) {
        let output = outputURL(device: device.name, kind: "recording", ext: host.movieExtension)
        do {
            try FileManager.default.moveItem(at: finished.movie, to: output)
            if announce { note("Recording saved to \(output.deletingLastPathComponent().lastPathComponent)", ok: true) }
        } catch { if announce { note("Recording failed: \(error.localizedDescription)", ok: false) } }
    }

    func refreshAppearance() {
        let host = host
        background({ try host.isDark() }) { [weak self] result in
            guard let self, host === self.host else { return }
            self.dark = (try? result.get()) ?? nil
            self.chromeDirty = true
        }
    }
    func toggleAppearance() {
        guard controlAllowed(), let dark else { return }
        let host = host, target = dark ? "light" : "dark"
        background({ try host.setDark(!dark) }) { [weak self] result in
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

    // MARK: Tools

    struct ToolRow { let tool: Tool; let name: String; let detail: String; let enabled: Bool }
    static let places: [(name: String, latitude: Double, longitude: Double)] = [
        ("Cupertino", 37.3349, -122.0090), ("New York", 40.7580, -73.9855), ("London", 51.5072, -0.1276),
        ("Tokyo", 35.6595, 139.7005), ("Bengaluru", 12.9716, 77.5946)]

    func toolList() -> [ToolRow] {
        let canChange = !readOnly, app = options.app, offered = host.tools, android = device.platform == .android
        let place = locationIndex.map { Self.places[$0].name } ?? "not set"
        var list = [
            ToolRow(tool: .reload, name: "Reload app", detail: android ? "R R" : "⌘R", enabled: canChange),
            ToolRow(tool: .devMenu, name: "Developer menu", detail: android ? "Menu key" : "⌘D", enabled: canChange),
            ToolRow(tool: .shake, name: "Shake", detail: "", enabled: canChange),
            ToolRow(tool: .statusBar, name: "Clean status bar", detail: statusBarClean == nil ? "…" : statusBarClean! ? "on · 9:41" : "off", enabled: canChange),
            ToolRow(tool: .dark, name: "Dark mode", detail: dark == nil ? "…" : dark! ? "on" : "off", enabled: canChange && dark != nil),
            ToolRow(tool: .textLarger, name: "Larger text", detail: textSize ?? "…", enabled: canChange),
            ToolRow(tool: .textSmaller, name: "Smaller text", detail: textSize ?? "…", enabled: canChange),
            ToolRow(tool: .location, name: "Location", detail: place, enabled: canChange),
        ]
        // Android posts its test notification from the shell, so it needs no app.
        if android { list.append(ToolRow(tool: .push, name: "Test notification", detail: "from the shell", enabled: canChange)) }
        if let app {
            if !android { list.append(ToolRow(tool: .push, name: "Test notification", detail: app, enabled: canChange)) }
            list += [ToolRow(tool: .grant, name: "Allow all permissions", detail: app, enabled: canChange),
                     ToolRow(tool: .resetPermissions, name: "Reset permissions", detail: app, enabled: canChange)]
        }
        list.append(ToolRow(tool: .scrollSpeed, name: "Scroll speed", detail: "‹ \(Int((scrollGain * 100).rounded()))% ›", enabled: true))
        list.append(ToolRow(tool: .logs, name: "Show logs", detail: app ?? "all processes", enabled: true))
        let held = agents(on: device)
        list.append(ToolRow(tool: .fleet, name: "Open in SimFleet",
                            detail: fleetAgents == nil ? "not running" : held.isEmpty ? "no agent" : held.map(\.label).joined(separator: ", "),
                            enabled: fleetAgents != nil))
        if let duo = (host as? IOSDevice)?.duo {
            let now = duo.pose ?? (duo.current == .cover ? .closed : .open)
            list.append(ToolRow(tool: .fold, name: "Fold", detail: "\(now.displayName) → \(now.next.displayName)", enabled: canChange))
        }
        list.append(ToolRow(tool: .simulatorApp, name: "Open in Simulator.app", detail: fleetAgents == nil ? "" : "via SimFleet", enabled: true))
        return list.filter { offered.contains($0.tool) }
    }

    func openTools() {
        if menu != nil || picker != nil || moreIndex != nil { closePanels() }
        tools = 0; previousChrome = ""
        refreshAppearance()
        let host = host
        background({ ((try? host.statusBarIsClean()) ?? nil, try? host.textSize()) }) { [weak self] result in
            guard let self, host === self.host, let (clean, size) = try? result.get() else { return }
            self.statusBarClean = clean
            self.textSize = size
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
        case .reload: perform(.reload); return
        case .fleet, .simulatorApp:
            let id = device.id, name = device.name
            background({ tool == .fleet ? try SimFleet.openDashboard(device: id) : try SimFleet.openSimulatorWindow(udid: id) }) { [weak self] result in
                switch result {
                case .success: self?.note(tool == .fleet ? "Opened \(name) in SimFleet" : "Opened \(name) in Simulator.app", ok: true)
                case .failure(let error): self?.note("\(row.name): \(error)", ok: false)
                }
            }
            return
        case .devMenu where device.platform == .ios:
            if let typist { try? host.developerMenu(typist) }
            note("Developer menu (⌘D)", ok: true); return
        default: break
        }
        guard !toolBusy else { return }
        toolBusy = true
        let host = host, app = options.app, typist = typist
        let clean = !(statusBarClean ?? false), nextPlace = locationIndex.map { $0 + 1 } ?? 0
        background({ () throws -> String in
            switch tool {
            case .shake: try host.shake(); return "Shake"
            case .devMenu: if let typist { try host.developerMenu(typist) }; return "Developer menu"
            case .statusBar:
                try host.setStatusBar(clean: clean)
                return clean ? "Status bar: 9:41, full battery" : "Status bar restored"
            case .textLarger, .textSmaller: return "size:" + (try host.changeTextSize(larger: tool == .textLarger))
            case .location:
                if nextPlace < Self.places.count {
                    let place = Self.places[nextPlace]
                    try host.setLocation(latitude: place.latitude, longitude: place.longitude); return "Location: \(place.name)"
                }
                try host.clearLocation(); return host.platform == .ios ? "Location cleared" : "Location back to the emulator's default"
            case .push: return try host.sendTestNotification(app: app)
            case .grant, .resetPermissions: return try host.setPermissions(app: app ?? "", grant: tool == .grant)
            case .fold:
                guard let duo = (host as? IOSDevice)?.duo else { return "" }
                let next = (duo.pose ?? (duo.current == .cover ? .closed : .open)).next
                try duo.fold(to: next)
                return "Fold: \(next.displayName)"
            case .dark, .logs, .reload, .scrollSpeed, .fleet, .simulatorApp: return ""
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
            let tail = try host.logTail(app: options.app)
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
        let url = directory.appendingPathComponent("\(device.configKey.replacingOccurrences(of: ":", with: "-")).log")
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
