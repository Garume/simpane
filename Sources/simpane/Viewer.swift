import Foundation
import SimBridge
import SimpaneCore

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
    let frameFlag = FrameFlag()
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

    var background: UInt32?
    static let zoomSteps = [0.3, 0.5, 0.67, 0.8, 1, 1.25, 1.5, 2, 3, 4]

    func note(_ text: String, ok: Bool) {
        activity.append(Activity(at: uptime(), text: text, ok: ok))
        if activity.count > 50 { activity.removeFirst(activity.count - 50) }
        chromeDirty = true
    }

}

/// What a crash handler writes to give the terminal back. Globals, because a signal handler cannot capture.
private let crashRestore: [UInt8] = Array("\u{1b}_Ga=d,d=A,q=2\u{1b}\\\u{1b}[0m\u{1b}[?2026l\u{1b}[?2004l\u{1b}[?1004l\u{1b}[?1016l\u{1b}[?1006l\u{1b}[?1003l\u{1b}[?25h\u{1b}[?1049l".utf8)
nonisolated(unsafe) private var crashTermios = termios()
