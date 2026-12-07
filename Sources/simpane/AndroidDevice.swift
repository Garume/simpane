import EmuBridge
import Foundation
import SimpaneCore

/// The running emulator for one AVD, found again whenever it restarts (its ports can change).
final class EmulatorLink: @unchecked Sendable {
    let avd: String
    private let lock = NSLock()
    private var client: EmulatorClient?

    init(avd: String) { self.avd = avd }

    /// A client for the running emulator. Throws with a reason a person can act on.
    func connect() throws -> EmulatorClient {
        try lock.withLock {
            var running = EmulatorRuntime.runningInstances().first { $0.avd == avd }?.running
            if running == nil, let bare = EmulatorRuntime.bareRuns().first(where: { $0.avd == avd }) {
                running = try ControlPort.open(bare)
            }
            guard let running else { client?.close(); client = nil; throw Failure("Emulator \(avd) is not running") }
            if let client, client.info == running { return client }
            client?.close()
            let fresh = EmulatorClient(running)
            client = fresh
            return fresh
        }
    }
    /// The adb serial, such as emulator-5554.
    func serial() throws -> String { try connect().info.serial }
    func reset() { lock.withLock { client?.close(); client = nil } }
}

/// Runs adb against one emulator.
enum ADB {
    static func run(_ serial: String, _ arguments: [String], input: Data? = nil, timeout: Double = 20) throws -> String {
        guard let adb = EmulatorRuntime.adbPath else { throw Failure("adb not found: install Android SDK Platform-Tools or set ANDROID_HOME") }
        return try Shell.run(adb, ["-s", serial] + arguments, input: input, timeout: timeout)
    }
    static func shell(_ serial: String, _ command: String, timeout: Double = 20) throws -> String {
        try run(serial, ["shell", command], timeout: timeout)
    }
}

/// An Android emulator: the screen and input over its gRPC endpoint, everything else through adb.
final class AndroidDevice: Device {
    let info: DeviceInfo
    var platform: Platform { .android }
    let link: EmulatorLink
    /// Demo mode cannot be read back, so remember what we asked for.
    private var demoMode = false

    init(_ info: DeviceInfo) { self.info = info; link = EmulatorLink(avd: info.id) }

    func makeScreen() -> ScreenFeed { AndroidScreen(link: link, portrait: (info.pixelWidth, info.pixelHeight)) }
    func makeInput() -> Result<DeviceInput, Failure> {
        let keyboard = EmulatorRuntime.emulator(avd: info.id)?.hasKeyboard ?? true
        return .success(AndroidInput(link: link, portrait: (info.pixelWidth, info.pixelHeight), keyboard: keyboard))
    }
    func refreshedInfo() -> DeviceInfo? { Devices.find(.android, id: info.id) }
    func boot() throws {
        guard let emulator = EmulatorRuntime.emulatorPath else { throw Failure("The Android emulator is not installed (no emulator in \(EmulatorRuntime.sdkRoot.path))") }
        // Running already, with or without its gRPC endpoint: a second instance would only fail on the AVD's lock.
        guard EmulatorRuntime.emulator(avd: info.id)?.isRunning != true else { return }
        // Its own session, so it outlives this pane, and no window: simpane is the window.
        try Shell.spawnDetached(emulator, ["-avd", info.id, "-no-window"])
    }

    var buttons: [Viewer.Action] { [.home, .back, .lock, .reload] }
    var tools: Set<Viewer.Tool> { [.reload, .devMenu, .statusBar, .dark, .textLarger, .textSmaller, .location, .push, .grant, .resetPermissions, .logs, .scrollSpeed, .fleet] }
    var keyboardLayout: KeyboardLayout? { .us }
    var movieExtension: String { "mov" }
    var homeNeedsCheck: Bool { false }
    func homeFallback() {}

    func press(_ button: DeviceButton, input: DeviceInput) {
        guard let input = input as? AndroidInput else { return }
        switch button {
        case .home: input.key(named: "GoHome")
        case .back: input.key(named: "GoBack")
        case .overview: input.key(named: "AppSwitch")
        case .lock: input.key(named: "Power")
        }
    }

    /// React Native reloads on R pressed twice; its developer menu opens on the Menu key.
    func reload(_ typist: Typist) { typist.key(0x15); typist.key(0x15) }
    func developerMenu(_ typist: Typist) throws { _ = try ADB.shell(link.serial(), "input keyevent 82") }

    func isDark() throws -> Bool? {
        let answer = try ADB.shell(link.serial(), "cmd uimode night")
        return answer.contains(": yes") ? true : answer.contains(": no") ? false : nil
    }
    func setDark(_ dark: Bool) throws { _ = try ADB.shell(link.serial(), "cmd uimode night \(dark ? "yes" : "no")") }

    func statusBarIsClean() throws -> Bool? { demoMode }
    func setStatusBar(clean: Bool) throws {
        let serial = try link.serial()
        // SystemUI's demo mode: a fixed clock, full battery and signal, no notification icons.
        func demo(_ extras: String) throws { _ = try ADB.shell(serial, "am broadcast -a com.android.systemui.demo -e command \(extras)") }
        if clean {
            _ = try ADB.shell(serial, "settings put global sysui_demo_allowed 1")
            try demo("enter")
            try demo("clock -e hhmm 0941")
            try demo("battery -e level 100 -e plugged false")
            try demo("network -e wifi show -e level 4 -e fully true")
            try demo("network -e mobile show -e datatype none -e level 4 -e fully true")
            try demo("notifications -e visible false")
        } else { try demo("exit") }
        demoMode = clean
    }

    static let fontScales = [0.85, 1.0, 1.15, 1.3, 1.5, 1.8, 2.0]
    static func describe(fontScale: Double) -> String { "\(Int((fontScale * 100).rounded()))%" }
    private func fontScale() throws -> Double { Double(try ADB.shell(link.serial(), "settings get system font_scale").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1 }
    func textSize() throws -> String { Self.describe(fontScale: try fontScale()) }
    func changeTextSize(larger: Bool) throws -> String {
        let current = try fontScale(), scales = Self.fontScales
        let next = larger ? scales.first { $0 > current + 0.001 } ?? scales.last! : scales.last { $0 < current - 0.001 } ?? scales.first!
        _ = try ADB.shell(link.serial(), "settings put system font_scale \(next)")
        return Self.describe(fontScale: next)
    }

    func setLocation(latitude: Double, longitude: Double) throws { try link.connect().setLocation(latitude: latitude, longitude: longitude) }
    /// The emulator has no "no location"; it starts at the Googleplex, so that is where clearing goes.
    func clearLocation() throws { try link.connect().setLocation(latitude: 37.4220, longitude: -122.0841) }
    func shake() throws { throw Failure("not available on Android") }

    func sendTestNotification(app: String?) throws -> String {
        _ = try ADB.shell(link.serial(), "cmd notification post -S bigtext -t simpane simpane 'Test notification'")
        return "Notification posted"
    }

    /// The runtime permissions an app asks for, from `dumpsys package`.
    private func runtimePermissions(_ app: String, serial: String) throws -> [String] {
        guard app.range(of: "^[A-Za-z0-9_.]+$", options: .regularExpression) != nil else { throw Failure("\(app) is not a package name") }
        let dump = try ADB.shell(serial, "dumpsys package \(app)")
        guard dump.contains("Package [\(app)]") else { throw Failure("\(app) is not installed") }
        var found: [String] = [], inRuntime = false
        for line in dump.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("runtime permissions:") { inRuntime = true; continue }
            if inRuntime {
                guard text.contains(": granted=") else { if !text.isEmpty, !text.hasPrefix("android.permission"), !text.contains(".permission.") { inRuntime = false }; continue }
                if let name = text.split(separator: ":").first { found.append(String(name)) }
            }
        }
        return Array(Set(found)).sorted()
    }
    func setPermissions(app: String, grant: Bool) throws -> String {
        let serial = try link.serial()
        let permissions = try runtimePermissions(app, serial: serial)
        guard !permissions.isEmpty else { return "\(app) asks for no runtime permissions" }
        // Some (background location, say) cannot be granted directly; the rest still go through.
        let commands = permissions.map { "pm \(grant ? "grant" : "revoke") \(app) \($0) 2>/dev/null" }.joined(separator: "; ")
        _ = try ADB.shell(serial, commands + "; true", timeout: 30)
        if !grant { _ = try? ADB.shell(serial, "pm clear-permission-flags \(app) \(permissions.joined(separator: " ")) user-set user-fixed 2>/dev/null; true") }
        return grant ? "\(app) may use everything" : "\(app) will ask for permissions again"
    }

    func screenshot(to url: URL) throws {
        let png = try link.connect().screenshot(png: true)
        guard !png.pixels.isEmpty else { throw Failure("the screen is off") }
        try png.pixels.write(to: url)
    }
    func startRecording() throws -> ScreenRecording { try EmulatorRecording(link: link) }

    func logTail(app: String?) throws -> LogTail {
        guard let adb = EmulatorRuntime.adbPath else { throw Failure("adb not found") }
        let serial = try link.serial()
        var arguments = ["-s", serial, "logcat", "-v", "threadtime", "-T", "50"]
        if let app {
            guard app.range(of: "^[A-Za-z0-9_.]+$", options: .regularExpression) != nil else { throw Failure("\(app) is not a package name") }
            let listing = try ADB.shell(serial, "pm list packages -U \(app)")
            guard let line = listing.split(separator: "\n").first(where: { $0.hasPrefix("package:\(app) ") }),
                  let uid = line.split(separator: ":").last.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) else { throw Failure("\(app) is not installed") }
            arguments += ["--uid=\(uid)"]
        }
        return try LogTail(executable: adb, arguments: arguments, parse: LogTail.parseLogcat)
    }
}

extension LogTail {
    /// `logcat -v threadtime`: `12-07 13:40:01.123  1234  1250 I Tag     : message`.
    @Sendable static func parseLogcat(_ raw: String) -> Line? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("--------- beginning of") else { return nil }
        let parts = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        if parts.count == 6, parts[0].range(of: "^\\d{2}-\\d{2}$", options: .regularExpression) != nil, parts[4].count == 1 {
            return Line(time: String(parts[1].prefix(12)), level: parts[4].first, text: String(parts[5]).trimmingCharacters(in: .whitespaces))
        }
        return Line(time: "", level: nil, text: line)
    }
}

/// The emulator's screen, streamed over gRPC at the size it is drawn.
///
/// The emulator scales frames itself, so a phone drawn 600 pixels tall costs 600-pixel frames.
/// Frames are immutable once received, so reading one never tears.
final class AndroidScreen: ScreenFeed, @unchecked Sendable {
    struct Frame { let pixels: Data; let width: Int; let height: Int; let rotation: Int; let sequence: UInt64 }

    private let link: EmulatorLink
    private let portrait: (width: Int, height: Int)
    private let queue = DispatchQueue(label: "simpane.android.screen", qos: .userInteractive)
    private let lock = NSLock()
    // Guarded by `lock`.
    private var frame: Frame?
    private var counters = ScreenCounters()
    private var requested = (width: 0, height: 0)
    private var wanted = (width: 0, height: 0)
    // On `queue`.
    private var running = false, retryScheduled = false, connected = false
    /// Failed attempts since the last connection: an emulator that is off is looked for less often.
    private var failures = 0
    private var call: GRPCChannel.Call?
    private var generation = 0

    var onChange: (@Sendable () -> Void)?
    var onState: (@Sendable (String?) -> Void)?

    init(link: EmulatorLink, portrait: (Int, Int)) { self.link = link; self.portrait = portrait }

    func start() { queue.async { [self] in guard !running else { return }; running = true; connect() } }
    func stop() {
        queue.sync { [self] in running = false; generation += 1; call?.cancel(); call = nil }
    }

    var hasFrame: Bool { lock.withLock { frame != nil } }
    /// The latest frame's rotation (0 portrait, 1 and 3 landscape, 2 upside down) and size.
    var current: (rotation: Int, width: Int, height: Int)? { lock.withLock { frame.map { ($0.rotation, $0.width, $0.height) } } }

    func withFrame<T>(_ body: (FrameAccess) throws -> T) rethrows -> T? {
        guard let frame = lock.withLock({ frame }), frame.width > 0, frame.height > 0 else { return nil }
        return try frame.pixels.withUnsafeBytes { raw -> T in
            let sequence = frame.sequence
            return try body(FrameAccess(base: raw.baseAddress!, width: frame.width, height: frame.height, bytesPerRow: frame.width * 4, layout: .rgba, stamp: { sequence }))
        }
    }
    func snapshotCounters() -> ScreenCounters { lock.withLock { counters } }

    /// Frames are requested a little larger than drawn would need only when zoomed; the emulator never sends more than its display.
    func setDisplaySize(width: Int, height: Int) {
        let size = (max(64, width), max(64, height))
        let changed: Bool = lock.withLock {
            guard size != wanted else { return false }
            wanted = size
            return true
        }
        guard changed else { return }
        // Resizing a pane sends many sizes in a row: restart the stream once it settles.
        queue.asyncAfter(deadline: .now() + 0.06) { [self] in
            guard running, lock.withLock({ wanted != requested }) else { return }
            restart()
        }
    }

    // MARK: Streaming (on `queue`)

    private func fail(_ reason: String) {
        connected = false
        failures += 1
        onState?(reason)
        guard running, !retryScheduled else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + (failures < 5 ? 1 : 2)) { [self] in
            retryScheduled = false
            if running, call == nil { connect() }
        }
    }

    private func restart() {
        generation += 1
        call?.cancel(); call = nil
        connect()
    }

    private func connect() {
        let client: EmulatorClient
        do { client = try link.connect() } catch { return fail("\(error)") }
        do {
            let status = try client.status(timeout: 3)
            guard status.booted else { return fail("Android is starting") }
        } catch { link.reset(); return fail("Waiting for the emulator") }
        let size = lock.withLock { () -> (width: Int, height: Int) in
            // Until the viewer says how large it draws, ask for a modest size.
            if wanted.width == 0 { wanted = (portrait.width > 0 ? portrait.width / 2 : 540, portrait.height > 0 ? portrait.height / 2 : 1200) }
            requested = wanted
            return wanted
        }
        // A landscape screen must fit the same box turned sideways.
        let box = max(size.width, size.height)
        let mine = generation
        do {
            call = try client.streamScreen(mmap: nil, width: box, height: box, onFrame: { [weak self] image in
                self?.received(image, generation: mine)
            }, onEnd: { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    guard mine == self.generation else { return }
                    self.call = nil
                    if (error as? GRPCError)?.code == 1 { return }
                    self.link.reset()
                    self.fail("Emulator stopped")
                }
            })
            // A restart for a new size is not news; coming back after a failure is.
            failures = 0
            if !connected { connected = true; onState?(nil) }
        } catch { link.reset(); fail("Waiting for the emulator") }
    }

    private func received(_ image: EmulatorClient.Frame, generation mine: Int) {
        var next: Frame
        if image.width == 0 || image.height == 0 || image.pixels.count < image.width * image.height * 4 {
            // The display is off: show it black, at the last shape.
            let last = lock.withLock { frame }
            let w = last?.width ?? 9, h = last?.height ?? 20
            next = Frame(pixels: Data(repeating: 0, count: 4 * 4), width: w > h ? 2 : 1, height: w > h ? 1 : 2, rotation: last?.rotation ?? 0, sequence: image.sequence)
            next = Frame(pixels: Data(repeating: 0, count: next.width * next.height * 4), width: next.width, height: next.height, rotation: next.rotation, sequence: image.sequence)
        } else {
            next = Frame(pixels: image.pixels, width: image.width, height: image.height, rotation: image.rotation, sequence: image.sequence)
        }
        let stale: Bool = lock.withLock {
            guard mine == generation else { return true }
            frame = next
            counters.notified += 1; counters.changed += 1
            return false
        }
        if !stale { onChange?() }
    }
}

/// Keys for a device with no hardware keyboard, where the emulator drops them: sent with `adb shell input`.
///
/// Each adb call takes a few hundred milliseconds, so keys that arrive meanwhile wait and go together in the next call,
/// in order. Modifiers are held here and sent as key combinations.
final class ShellKeys: @unchecked Sendable {
    enum Command: Equatable { case keys([Int]), combination([Int]) }
    private let link: EmulatorLink
    private let queue = DispatchQueue(label: "simpane.android.keys", qos: .userInteractive)
    private let lock = NSLock()
    private let idle = NSCondition()
    // Guarded by `lock`.
    private var pending: [Command] = []
    private var running = false
    private var held = Set<UInt32>()

    init(link: EmulatorLink) { self.link = link }

    /// Adds a command, joining a run of plain key presses into one.
    static func append(_ command: Command, to list: inout [Command]) {
        if case .keys(let more) = command, case .keys(let earlier)? = list.last { list[list.count - 1] = .keys(earlier + more) }
        else { list.append(command) }
    }
    /// One shell line for the commands, run in order.
    static func script(_ commands: [Command]) -> String {
        commands.map { command in
            switch command {
            case .keys(let codes): return "input keyevent " + codes.map(String.init).joined(separator: " ")
            case .combination(let codes): return "input keycombination " + codes.map(String.init).joined(separator: " ")
            }
        }.joined(separator: "; ")
    }

    func key(usage: UInt32, down: Bool) -> Bool {
        if HIDKeys.isModifier(usage) { lock.withLock { if down { held.insert(usage) } else { held.remove(usage) } }; return true }
        guard down else { return true }
        guard let code = HIDKeys.androidKeyCode(usage) else { return false }
        let modifiers = lock.withLock { held.sorted() }
        // Ctrl+V: Android's own Paste key works in every text field, keyboard or not.
        if modifiers == [HIDKeys.leftControl], usage == HIDKeys.v { send(.keys([279])); return true }
        send(modifiers.isEmpty ? .keys([code]) : .combination(modifiers.compactMap(HIDKeys.androidKeyCode) + [code]))
        return true
    }
    func send(_ command: Command) {
        let start: Bool = lock.withLock {
            Self.append(command, to: &pending)
            guard !running else { return false }
            running = true
            return true
        }
        if start { queue.async { self.drainLoop() } }
    }
    private func drainLoop() {
        while true {
            let batch: [Command] = lock.withLock {
                let taken = pending; pending = []
                if taken.isEmpty { running = false }
                return taken
            }
            if batch.isEmpty { idle.lock(); idle.broadcast(); idle.unlock(); return }
            if let serial = try? link.serial() { _ = try? ADB.shell(serial, Self.script(batch), timeout: 10) }
        }
    }
    /// Waits until every key sent so far has been delivered (before the clipboard changes under a pending paste).
    func flush(timeout: Double = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        idle.lock(); defer { idle.unlock() }
        while lock.withLock({ running }), Date() < deadline { _ = idle.wait(until: min(deadline, Date().addingTimeInterval(0.05))) }
    }
}

/// Touches and keys over one ordered gRPC input stream, reopened when it breaks.
/// On a device without a hardware keyboard, keys go through `ShellKeys` instead.
final class AndroidInput: DeviceInput, @unchecked Sendable {
    private let link: EmulatorLink
    private let portrait: (width: Int, height: Int)
    private let lock = NSLock()
    private var call: GRPCChannel.Call?
    private var streams = 0
    private let keysLock = NSLock()
    private var _shellKeys: ShellKeys?
    private var shellKeys: ShellKeys? { keysLock.withLock { _shellKeys } }
    /// Where the screen's rotation comes from; set by the viewer.
    weak var screen: AndroidScreen?

    init(link: EmulatorLink, portrait: (Int, Int), keyboard: Bool) {
        self.link = link; self.portrait = portrait
        _shellKeys = keyboard ? nil : ShellKeys(link: link)
    }
    /// True when keys go through adb, because the device has no hardware keyboard.
    var keysThroughShell: Bool { shellKeys != nil }
    deinit { call?.finish() }

    var pasteModifier: UInt32 { HIDKeys.leftControl }
    /// Cancels outside the lock: cancelling reports the end at once, and that handler takes the lock too.
    func reconnect() {
        lock.withLock { () -> GRPCChannel.Call? in defer { call = nil }; return call }?.cancel()
        // The device may have come back with different hardware (its keyboard turned on or off).
        if let keyboard = EmulatorRuntime.emulator(avd: link.avd)?.hasKeyboard {
            keysLock.withLock { if keyboard { _shellKeys = nil } else if _shellKeys == nil { _shellKeys = ShellKeys(link: link) } }
        }
    }

    /// Sends one input event, opening the stream first if needed. One retry on a fresh stream.
    @discardableResult
    private func send(_ event: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        for _ in 0..<2 {
            if call == nil {
                guard let client = try? link.connect() else { return false }
                streams += 1
                let mine = streams
                // Ends can arrive from the connection's thread while we hold the lock: forget the call later, and only if it is still this one.
                call = try? client.openInput(onEnd: { [weak self] _ in
                    DispatchQueue.global().async { guard let self else { return }; self.lock.withLock { if self.streams == mine { self.call = nil } } }
                })
            }
            guard let call else { return false }
            do { try call.send(event); return true } catch { self.call = nil }
        }
        return false
    }

    /// The display's native size, read from the emulator when the AVD's config did not say.
    private var native: (width: Int, height: Int) {
        if portrait.width > 0, portrait.height > 0 { return portrait }
        guard let current = screen?.current else { return (1080, 2400) }
        // Frames are scaled down evenly; only the aspect matters for the mapping below, so any portrait size of it works.
        return current.rotation % 2 == 1 ? (current.height * 4, current.width * 4) : (current.width * 4, current.height * 4)
    }

    func touch(down: Bool, x: Double, y: Double, edge: UInt32) -> Bool {
        let point = AndroidTouch.nativePoint(x: x, y: y, rotation: screen?.current?.rotation ?? 0, native: native)
        return send(EmulatorClient.touchEvent(x: point.x, y: point.y, identifier: 1, pressure: down ? 512 : 0))
    }
    func key(usage: UInt32, down: Bool) -> Bool {
        if let shellKeys { return shellKeys.key(usage: usage, down: down) }
        return send(EmulatorClient.keyEvent(usage: usage, type: down ? .down : .up))
    }
    static let namedKeyCodes = ["GoHome": 3, "GoBack": 4, "AppSwitch": 187, "Power": 26]
    @discardableResult func key(named name: String) -> Bool {
        if let shellKeys, let code = Self.namedKeyCodes[name] { shellKeys.send(.keys([code])); return true }
        return send(EmulatorClient.keyEvent(named: name))
    }
    func setPasteboard(_ text: String) throws {
        shellKeys?.flush()
        try link.connect().setClipboard(text)
    }
}

/// Turns on the gRPC endpoint of an emulator that runs without one (started straight from qemu, as avdslim and
/// SimFleet do), through its console. The emulator then writes its discovery file, with a token, like any other.
enum ControlPort {
    /// When each emulator was last asked, so a refusal is not repeated on every reconnect.
    private static let asked = Locked<[Int32: Date]>([:])

    static func open(_ bare: EmulatorInfo.BareRun) throws -> EmulatorInfo.Running? {
        let now = Date()
        guard asked.update({ asked -> Bool in
            if let last = asked[bare.pid], now.timeIntervalSince(last) < 10 { return false }
            asked[bare.pid] = now; return true
        }) else { return nil }
        guard let serial = bare.serial ?? serial(of: bare.avd) else { throw Failure("Emulator \(bare.avd) runs, but adb does not see it yet") }
        let answer = try ADB.run(serial, ["emu", "grpc", String(freePort(from: 8554))], timeout: 10)
        guard !answer.contains("KO") else {
            throw Failure("Emulator \(bare.avd) would not open its gRPC port: \(answer.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        for _ in 0..<50 {
            if let running = EmulatorRuntime.runningInstances().first(where: { $0.avd == bare.avd })?.running { return running }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw Failure("Emulator \(bare.avd) opened its gRPC port but wrote no discovery file")
    }

    /// The serial of a running AVD that was started without -port, from adb.
    static func serial(of avd: String) -> String? {
        guard let adb = EmulatorRuntime.adbPath, let devices = try? Shell.run(adb, ["devices"], timeout: 10) else { return nil }
        for line in devices.split(separator: "\n") where line.hasPrefix("emulator-") {
            let serial = String(line.split(separator: "\t").first ?? "")
            let name = (try? ADB.run(serial, ["emu", "avd", "name"], timeout: 5))?.split(whereSeparator: \.isNewline).first
            if name.map({ $0.trimmingCharacters(in: .whitespaces) }) == avd { return serial }
        }
        return nil
    }

    /// The first port from `start` that nothing listens on, on IPv4 or IPv6 loopback.
    static func freePort(from start: Int) -> Int {
        func bound(_ family: Int32, _ port: Int) -> Bool {
            let socket = Darwin.socket(family, SOCK_STREAM, 0)
            guard socket >= 0 else { return true }
            defer { close(socket) }
            if family == AF_INET {
                var address = sockaddr_in()
                address.sin_family = sa_family_t(AF_INET); address.sin_port = in_port_t(UInt16(port).bigEndian); address.sin_addr.s_addr = inet_addr("127.0.0.1")
                return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
            }
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(AF_INET6); address.sin6_port = in_port_t(UInt16(port).bigEndian); address.sin6_addr = in6addr_loopback
            return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } } == 0
        }
        return (start..<start + 200).first { bound(AF_INET, $0) && bound(AF_INET6, $0) } ?? start
    }
}
