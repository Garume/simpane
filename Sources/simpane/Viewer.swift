import Foundation
import SimBridge
import SimpaneCore

struct ViewOptions {
    var readOnly = false
    var focus = false
    var frame: FrameFinish?
    var maxFPS = 60.0
    var stats = false
    var app: String?
    var typing = Typist.Mode.keys(macKeyboardLayout())
    /// Nil: use the speed saved from the Tools panel, or the default.
    var scrollGain: Double?
    var convertColor = true
}

/// When the last touch was sent, so the next screen change can be timed against it.
final class TouchClock: @unchecked Sendable {
    private let lock = NSLock()
    private var sentAt: Double?
    func mark(_ now: Double) { lock.withLock { sentAt = now } }
    func take() -> Double? { lock.withLock { defer { sentAt = nil }; return sentAt } }
}

/// The interactive viewer. All of its state belongs to the main thread, which sleeps in `poll`
/// until the terminal sends something or another thread posts work.
final class Viewer {
    /// The screen's connection. `off` is a device that is shut down: nothing comes back until someone starts it.
    enum Link: Equatable { case connecting(String), live, waiting(String), off }
    enum Tool: Equatable { case statusBar, dark, textLarger, textSmaller, location, reload, devMenu, shake, push, grant, resetPermissions, logs, scrollSpeed, fleet, simulatorApp, fold }
    enum Action: Equatable {
        case menu, select(String), zoomOut, zoomFit, zoomActual, zoomIn, home, lock, screenshot, record, appearance, control
        case frames, pickFrame(FrameFinish), tools, tool(Tool), logs, stats, reload, zoomToggle, sidebar, more, back, boot, fold
    }
    struct Hit { let row: Int; let columns: ClosedRange<Int>; let action: Action }
    struct Activity { let at: Double; let text: String; let ok: Bool }

    let options: ViewOptions
    let writer = TerminalWriter()
    let metrics = MetricsBox()
    var config = Config.load()

    // The device being shown.
    var device: DeviceInfo
    var host: Device
    var source: ScreenFeed?
    var renderer: Renderer?
    var input: DeviceInput?
    /// Why there is no input, when there is none.
    var inputProblem = ""
    var typist: Typist?
    /// Quarter turns of the screen from portrait (Android in landscape), from the latest frame.
    var frameTurn = 0
    /// The screen's size in pixels when it is not the device's own (the iPhone Duo's inner screen), portrait.
    var screenPixels: (width: Int, height: Int)?
    let touchClock = TouchClock()
    var link: Link
    var viewOnly: Bool
    var readOnly: Bool { viewOnly || input == nil }

    // Terminal.
    var cell: (width: Int, height: Int)?
    var pixelMouse = false, ready = false
    var columns = 80, rows = 24
    var viewport: Viewport?
    var focus: Bool
    /// Where the side bar goes (its buttons are filled in when it is drawn), and what was last sent.
    var sidebarGeometry: Sidebar?
    var drawnSidebar: Sidebar?
    var drawnHeader: HeaderBar?
    var drawnCard: Card?, drawnToast: Toast?
    lazy var uploader = ImageUploader(writer: writer)
    static let sidebarImageID = 3, headerImageID = 4, cardImageID = 5, toastImageID = 6
    /// Where the mouse is (grid pixels), for hover highlights.
    var hoverPoint: (x: Int, y: Int)?
    var logPanel: (column: Int, row: Int, columns: Int, rows: Int)?
    var zoom = 1.0, pan = (x: 0.5, y: 0.5)
    var finish: FrameFinish

    // Input.
    var finger = FingerController()
    /// How far the finger travels per scroll step, relative to one cell of the pane. At 1 the content moves as far as
    /// a Mac window would scroll.
    var scrollGain: Double
    static let scrollGains = [0.3, 0.4, 0.5, 0.6, 0.7, 0.85, 1.0, 1.25, 1.5, 2.0]
    var pressedChrome = false
    var quit = false

    // Chrome.
    var chromeDirty = true, chromeDeadline: Double?
    /// The next chrome draw erases the old text first and uploads every chrome image again.
    var pendingClear = false, repaintImages = false
    var previousChrome = ""
    var hits: [Hit] = []
    var flash: (action: Action, at: Double)?
    var activity: [Activity] = []
    var fps = 0.0, fpsSample = (frames: 0, at: 0.0)
    var firstFrameShown = false
    var menu: [DeviceInfo]?, menuIndex = 0
    /// When the device was asked to start, until its screen comes back; and whether a check of its state is running.
    var bootRequested: Double?, powerCheckRunning = false, powerCheckedAt = 0.0
    /// SimFleet's agents on each device, read every few seconds; nil while SimFleet is not running.
    var fleetAgents: [String: [SimFleet.Agent]]?
    var fleetTimer: DispatchSourceTimer?
    /// The actions menu (⋯ in the header), shown when the pane is too narrow for the side bar.
    var moreIndex: Int?
    var picker: (original: FrameFinish, index: Int)?
    var tools: Int?, toolBusy = false
    var showStats = false
    var dark: Bool?, statusBarClean: Bool?, textSize: String?, locationIndex: Int?
    var recording: ScreenRecording?
    var logTail: LogTail?, logTitle = ""
    var homeCheck: (at: Double, changed: Int)?
    var usageSample = (cpu: 0.0, at: 0.0), cpuPercent = 0.0
    var statsLogAt: Double?

    // Work posted from other threads.
    private let postLock = NSLock()
    private var posted: [() -> Void] = []
    private var wakeRead: Int32 = -1, wakeWrite: Int32 = -1
    private let frameFlag = FrameFlag()
    let logFlag = FrameFlag()
    var loggedTerminal = false

    init(device: DeviceInfo, options: ViewOptions) {
        self.device = device; self.options = options
        host = device.open()
        link = .connecting("Connecting to the \(device.platform.deviceWord)")
        viewOnly = options.readOnly; focus = options.focus
        scrollGain = options.scrollGain ?? config.scrollGain ?? 1.0
        finish = options.frame ?? config.frames[device.configKey].flatMap(FrameFinish.init(rawValue:)) ?? .graphite
    }

    /// Runs `work` on the main thread soon. Safe from any thread.
    func post(_ work: @escaping () -> Void) {
        postLock.lock(); posted.append(work); postLock.unlock()
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWrite, &byte, 1)
    }
    /// Runs blocking work off the main thread, then `done` on it.
    func background<T>(_ work: @escaping () throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try work() }
            self?.post { done(result) }
        }
    }

    // MARK: Lifecycle

    func run() throws {
        guard isatty(0) == 1, isatty(1) == 1 else {
            throw Failure("simpane needs an interactive terminal. To open it beside another pane: simpane view \(device.configKey) --split right")
        }
        var original = termios()
        guard tcgetattr(0, &original) == 0 else { throw Failure("Cannot read terminal settings") }
        var raw = original; cfmakeraw(&raw)
        guard tcsetattr(0, TCSAFLUSH, &raw) == 0 else { throw Failure("Cannot enter terminal input mode") }
        var descriptors: [Int32] = [0, 0]
        pipe(&descriptors)
        wakeRead = descriptors[0]; wakeWrite = descriptors[1]
        for descriptor in descriptors { _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) }

        // If simpane crashes, still give the terminal back: leave the alternate screen, stop mouse reports, show the cursor.
        crashTermios = original
        _ = crashRestore.count
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            signal(number) { number in
                _ = crashRestore.withUnsafeBufferPointer { Darwin.write(1, $0.baseAddress, $0.count) }
                tcsetattr(0, TCSANOW, &crashTermios)
                signal(number, SIG_DFL)
                raise(number)
            }
        }
        let signals = [SIGINT, SIGTERM, SIGHUP, SIGWINCH]
        let sources = signals.map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [weak self] in self?.post { if number == SIGWINCH { self?.resized() } else { self?.quit = true } } }
            source.resume()
            return source
        }
        // Alternate screen, no cursor, any mouse motion (1003, for hover) as SGR (1006) in pixels (1016), focus (1004),
        // bracketed paste (2004). Then ask for the background, the cell size and whether 1016 took; DA1 marks the end.
        writer.write("\u{1b}[?1049h\u{1b}[?25l\u{1b}[2J\u{1b}[?1003h\u{1b}[?1006h\u{1b}[?1016h\u{1b}[?1004h\u{1b}[?2004h" +
                     "\u{1b}]11;?\u{7}\u{1b}[16t\u{1b}[?1016$p\u{1b}[c")
        defer {
            send(finger.cancel(), at: uptime())
            detach()
            if let recording { _ = recording.stop() ; finishRecording(recording, announce: false) }
            logTail?.stop()
            for id in [Self.sidebarImageID, Self.headerImageID, Self.cardImageID, Self.toastImageID] { uploader.remove(id: id) }
            uploader.reap(all: true)
            writer.write("\u{1b}[0m\u{1b}[2J\u{1b}[?2004l\u{1b}[?1004l\u{1b}[?1016l\u{1b}[?1006l\u{1b}[?1003l\u{1b}[?25h\u{1b}[?1049l")
            tcsetattr(0, TCSAFLUSH, &original)
            for source in sources { source.cancel() }
            fleetTimer?.cancel()
            close(wakeRead); close(wakeWrite)
        }

        attach(device)
        refreshAppearance()
        watchFleet()
        let started = uptime()
        if options.stats { statsLogAt = started + 5 }
        var parser = TerminalInput(), lastInput = started
        var buffer = [UInt8](repeating: 0, count: 65536)
        while !quit {
            var deadlines: [Double] = []
            if let d = finger.deadline() { deadlines.append(d) }
            if parser.hasPending { deadlines.append(lastInput + 0.05) }
            if let chromeDeadline { deadlines.append(chromeDeadline) }
            if let homeCheck { deadlines.append(homeCheck.at) }
            if let statsLogAt { deadlines.append(statsLogAt) }
            if !ready { deadlines.append(started + 0.3) }
            if chromeDirty { deadlines.append(0) }
            let wait = deadlines.min().map { Int32(max(0, min(60_000, ($0 - uptime()) * 1000 + 0.5))) } ?? -1

            var fds = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0), pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]
            _ = poll(&fds, 2, wait)
            let now = uptime()
            if fds[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0, fds[0].revents & Int16(POLLIN) == 0 { break }
            if fds[0].revents & Int16(POLLIN) != 0 {
                let count = Darwin.read(0, &buffer, buffer.count)
                if count == 0 { break }
                if count > 0 { lastInput = now; handle(parser.feed(Array(buffer[0..<count])), at: now) }
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                var drain = [UInt8](repeating: 0, count: 256)
                while Darwin.read(wakeRead, &drain, drain.count) > 0 {}
                postLock.lock(); let work = posted; posted = []; postLock.unlock()
                for item in work { item() }
            }
            let after = uptime()
            if parser.hasPending, after - lastInput >= 0.05 { handle(parser.feed([], flushEscape: true), at: after) }
            if !ready, after - started >= 0.3 { becomeReady() }
            send(finger.tick(now: after), at: after)
            if let check = homeCheck, after >= check.at { finishHome(check.changed) }
            if let logAt = statsLogAt, after >= logAt { logStats(); statsLogAt = after + 5 }
            if chromeDirty || (chromeDeadline.map { after >= $0 } ?? false) { drawChrome() }
        }
    }

    /// The terminal answered our queries (or stayed silent for 0.3 s): start drawing.
    func becomeReady() {
        guard !ready else { return }
        ready = true
        relayout(clear: true)
    }

    func resized() {
        // The cell size changes with the font size; ask again. The reply relayouts if it differs.
        writer.write("\u{1b}[16t")
        relayout(clear: true)
    }

    // MARK: Simulator

    static let duoNotice = "iPhone Duo support is experimental (--no-duo turns it off)"

    func attach(_ info: DeviceInfo) {
        detach()
        device = info
        host = info.open()
        link = .connecting("Connecting to the \(info.platform.deviceWord)")
        if (host as? IOSDevice)?.duo != nil { note(Self.duoNotice, ok: true) }
        bootRequested = nil; powerCheckedAt = 0
        firstFrameShown = false; fps = 0; fpsSample = (0, uptime()); frameTurn = 0; screenPixels = nil
        let source = host.makeScreen()
        switch host.makeInput() {
        case .success(let made):
            input = made; inputProblem = ""
            (made as? AndroidInput)?.screen = source as? AndroidScreen
            var mode = options.typing
            if case .keys = mode, let layout = host.keyboardLayout { mode = .keys(layout) }
            let typist = Typist(input: made, mode: mode)
            typist.onError = { [weak self] message in self?.post { self?.note(message, ok: false) } }
            self.typist = typist
        case .failure(let problem): input = nil; inputProblem = problem.description
        }
        let renderer = Renderer(writer: writer, source: source, metrics: metrics)
        renderer.maxFPS = options.maxFPS
        renderer.convertsColor = options.convertColor
        let metrics = metrics, clock = touchClock, flag = frameFlag, input = input, id = info.id
        source.onChange = { [weak renderer] in
            metrics.update { $0.changed += 1 }
            if let sent = clock.take() { let elapsed = uptime() - sent; metrics.update { $0.touchToChange.add(elapsed) } }
            renderer?.noteChange()
        }
        source.onState = { [weak self] reason in
            if reason == nil { input?.reconnect() }
            self?.post { self?.sourceState(reason, id: id) }
        }
        // Wake the UI for the first frame and whenever frames start flowing again, not for every frame.
        renderer.onFrame = { [weak self] in if flag.raise() { self?.post { self?.chromeDirty = true } } }
        // A screen that turns (Android in landscape) needs the phone drawn the other way round.
        let shape = Locked<Int?>(nil), size = Locked<[Int]?>(nil), android = source as? AndroidScreen
        renderer.onFrameSize = { [weak self, weak android] width, height in
            // A device with a second screen (the iPhone Duo) shows one of another size.
            if android == nil, info.pixelWidth > 0 {
                let sorted = [width, height].sorted(), own = [info.pixelWidth, info.pixelHeight].sorted()
                let other: [Int]? = sorted == own ? nil : sorted
                if size.update({ previous in defer { previous = other }; return previous != other }) {
                    self?.post { self?.screenSizeChanged(other.map { ($0[0], $0[1]) }) }
                }
            }
            // The emulator says which way it is turned; otherwise only the frame's shape tells.
            var turn = android?.current?.rotation ?? 0
            if android == nil, (width > height) != (info.pixelWidth > info.pixelHeight), info.pixelWidth > 0 { turn = 1 }
            guard shape.update({ previous in defer { previous = turn }; return previous != turn }) else { return }
            self?.post { self?.frameTurned(turn) }
        }
        self.source = source; self.renderer = renderer
        renderer.start()
        source.start()
        config.lastDevice = info.configKey; config.save()
        if ready { relayout(clear: true) }
    }

    func detach() {
        source?.stop(); source = nil
        renderer?.stop(); renderer = nil
        input = nil; typist = nil
    }

    /// The device switched screens (the iPhone Duo folding or unfolding).
    func screenSizeChanged(_ pixels: (width: Int, height: Int)?) {
        guard pixels.map({ [$0.width, $0.height] }) != screenPixels.map({ [$0.width, $0.height] }) else { return }
        screenPixels = pixels
        relayout(clear: true)
    }

    /// The screen turned between portrait and landscape.
    func frameTurned(_ turn: Int) {
        guard turn != frameTurn else { return }
        frameTurn = turn
        relayout(clear: true)
    }

    func sourceState(_ reason: String?, id: String) {
        guard id == device.id else { return }
        if let reason {
            if link == .live { note(reason, ok: false) }
            // Once asked to start, say so until the screen is back, whatever the screen's own reasons are.
            // Off stays off until the device's own state says otherwise (checkPower).
            let shown = bootRequested != nil ? startingText : reason
            if link != .off, link != .waiting(shown) { link = .waiting(shown); firstFrameShown = false; chromeDirty = true }
            checkPower()
        } else {
            switch link {
            case .waiting, .off: note("\(device.platform == .ios ? "Simulator" : "Emulator") is back", ok: true)
            default: break
            }
            link = .live; bootRequested = nil
            if let info = host.refreshedInfo() { device = info }
            relayout()
            chromeDirty = true
        }
        renderer?.setVeiled(link != .live)
    }

    /// The screen is gone: find out whether the device is off, or only on its way (booting, restarting).
    /// The screen's own retries call this about once a second, then less often.
    func checkPower() {
        let now = uptime()
        guard !powerCheckRunning, now - powerCheckedAt >= 1 else { return }
        powerCheckRunning = true; powerCheckedAt = now
        let host = host, id = device.id
        background({ host.refreshedInfo() }) { [weak self] result in
            guard let self else { return }
            self.powerCheckRunning = false
            guard id == self.device.id, self.link != .live, case .success(let info) = result else { return }
            // Asked to start a moment ago: it is not off, it is starting, even before it says so.
            let starting = self.bootRequested.map { uptime() - $0 < 90 } ?? false
            // A device that no longer exists is as good as off.
            if info?.isOff ?? true, !starting {
                if self.link != .off { self.link = .off; self.firstFrameShown = false; self.chromeDirty = true }
            } else if self.link == .off {
                self.link = .waiting(starting ? self.startingText : "\(self.device.name) is starting"); self.chromeDirty = true
            }
            self.renderer?.setVeiled(self.link != .live)
        }
    }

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
    var background: UInt32?

    func setZoom(_ value: Double, resetPan: Bool = false) {
        zoom = min(4, max(0.3, value))
        if resetPan || zoom <= 1 { pan = (0.5, 0.5) }
        relayout()
        let zoomedIn = viewport.map { $0.overflowsX || $0.overflowsY } ?? false
        note("Zoom \(Int((zoom * 100).rounded()))%" + (zoomedIn ? " · scroll to move around, ⌥ scroll for the app" : ""), ok: true)
    }
    static let zoomSteps = [0.3, 0.5, 0.67, 0.8, 1, 1.25, 1.5, 2, 3, 4]

    func note(_ text: String, ok: Bool) {
        activity.append(Activity(at: uptime(), text: text, ok: ok))
        if activity.count > 50 { activity.removeFirst(activity.count - 50) }
        chromeDirty = true
    }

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
                if readOnly { note("View only — select Enable control to interact", ok: false) } else { typist?.paste(text) }
            case .text(let text): if !panelOpen { type(text) }
            case .key(let key): handleKey(key)
            }
        }
    }

    var panelOpen: Bool { menu != nil || picker != nil || tools != nil || moreIndex != nil }

    func type(_ text: String) {
        guard !readOnly else { note("View only — select Enable control to interact", ok: false); return }
        typist?.type(text)
    }

    func handleKey(_ key: String) {
        if let index = moreIndex {
            let list = moreActions()
            switch key {
            case "up": moreIndex = max(0, index - 1)
            case "down": moreIndex = min(list.count - 1, index + 1)
            case "return": if list.indices.contains(index) { closePanels(); perform(list[index].action) }
            case "escape": closePanels()
            default: break
            }
            chromeDirty = true; return
        }
        if let items = menu {
            switch key {
            case "up": menuIndex = max(0, menuIndex - 1)
            case "down": menuIndex = min(max(0, items.count - 1), menuIndex + 1)
            case "return": if items.indices.contains(menuIndex) { perform(.select(items[menuIndex].configKey)) }
            case "escape", "ctrl+p": closePanels()
            default: break
            }
            chromeDirty = true; return
        }
        if let index = tools {
            let list = toolList()
            switch key {
            case "up": tools = max(0, index - 1)
            case "down": tools = min(list.count - 1, index + 1)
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
            switch key {
            case "up": previewFrame(all[max(0, open.index - 1)])
            case "down": previewFrame(all[min(all.count - 1, open.index + 1)])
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
            guard !readOnly else { note("View only — select Enable control to interact", ok: false); return }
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

    func frameFlagLower() { frameFlag.lower() }

    /// What the mouse is over in the header and the side bar.
    func hovered() -> (header: HeaderBar.Part?, sidebar: Sidebar.Part?, card: Int?) {
        guard let hoverPoint else { return (nil, nil, nil) }
        return (drawnHeader?.part(atGridX: hoverPoint.x, y: hoverPoint.y), panelOpen ? nil : drawnSidebar?.part(atGridX: hoverPoint.x, y: hoverPoint.y),
                drawnCard?.rowIndex(atGridX: hoverPoint.x, y: hoverPoint.y))
    }
}

/// Lets a busy thread wake the UI once instead of once per event. The UI lowers it when it has caught up.
final class FrameFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    /// True when this call raised it.
    func raise() -> Bool { lock.withLock { if raised { return false }; raised = true; return true } }
    func lower() { lock.withLock { raised = false } }
}

/// What a crash handler writes to give the terminal back. Globals, because a signal handler cannot capture.
private let crashRestore: [UInt8] = Array("\u{1b}_Ga=d,d=A,q=2\u{1b}\\\u{1b}[0m\u{1b}[?2026l\u{1b}[?2004l\u{1b}[?1004l\u{1b}[?1016l\u{1b}[?1006l\u{1b}[?1003l\u{1b}[?25h\u{1b}[?1049l".utf8)
nonisolated(unsafe) private var crashTermios = termios()
