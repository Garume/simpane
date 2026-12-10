import Foundation
import SimpaneCore

extension Viewer {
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
}
