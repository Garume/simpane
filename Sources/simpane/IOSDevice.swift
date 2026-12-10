import Accelerate
import Foundation
import IOSurface
import SimBridge
import SimpaneCore

/// An iOS Simulator: the screen and input through SimBridge, everything else through simctl.
final class IOSDevice: Device {
    let info: DeviceInfo
    var platform: Platform { .ios }
    private var udid: String { info.id }

    /// An iPhone Duo's hinge and screens; nil for every other device.
    let duo: DuoController?
    /// iPhone Duo support is experimental; `--no-duo` turns it off for the whole run, and a Duo is then shown like any iPhone.
    static let duoSupport = Locked(true)

    init(_ info: DeviceInfo) {
        self.info = info
        duo = Self.duoSupport.get() && (DuoPanel.isDuo(deviceType: info.deviceType) || DuoPanel.isDuo(deviceType: info.name)) ? DuoController(udid: info.id) : nil
    }

    func makeScreen() -> ScreenFeed { IOSScreen(udid: udid, duo: duo) }
    func makeInput() -> Result<DeviceInput, Failure> {
        do { return .success(IOSInput(try SimHID(udid: udid), duo: duo)) }
        catch { return .failure(Failure("the simulator is not reachable")) }
    }
    func refreshedInfo() -> DeviceInfo? { SimRuntime.simulator(udid: udid).map(DeviceInfo.init) }
    func boot() throws {
        do { try Shell.simctl(["boot", udid], timeout: 120) }
        // Already booted (someone else was quicker) is what we wanted.
        catch let error as Failure where error.description.contains("current state: Booted") {}
    }

    /// A Duo gets a Fold button too, so folding does not hide in Tools.
    var buttons: [Viewer.Action] { duo == nil ? [.home, .lock, .reload] : [.home, .lock, .fold, .reload] }
    var tools: Set<Viewer.Tool> {
        var tools: Set<Viewer.Tool> = [.reload, .devMenu, .shake, .statusBar, .dark, .textLarger, .textSmaller, .location, .push, .grant, .resetPermissions, .logs, .scrollSpeed, .fleet, .simulatorApp]
        if duo != nil { tools.insert(.fold) }
        return tools
    }
    var keyboardLayout: KeyboardLayout? { nil }
    var movieExtension: String { "mov" }

    func press(_ button: DeviceButton, input: DeviceInput) {
        guard let hid = (input as? IOSInput)?.hid else { return }
        switch button {
        case .home: hid.pressHomeButton(down: true); hid.pressHomeButton(down: false)
        case .lock: hid.press(.lock, down: true); hid.press(.lock, down: false)
        case .back, .overview: break
        }
    }
    /// Xcode 26 can drop the Home button on Face ID devices; bringing SpringBoard forward is what works there.
    var homeNeedsCheck: Bool { true }
    func homeFallback() { (try? SimHID(udid: udid))?.showHomeScreen() }

    func reload(_ typist: Typist) { typist.chord(HIDKeys.leftCommand, 0x15) }
    func developerMenu(_ typist: Typist) throws { typist.chord(HIDKeys.leftCommand, 0x07) }

    func isDark() throws -> Bool? {
        let value = try Shell.simctl(["ui", udid, "appearance"], timeout: 10).trimmingCharacters(in: .whitespacesAndNewlines)
        return value == "dark" ? true : value == "light" ? false : nil
    }
    func setDark(_ dark: Bool) throws { try Shell.simctl(["ui", udid, "appearance", dark ? "dark" : "light"], timeout: 10) }

    func statusBarIsClean() throws -> Bool? { try Shell.simctl(["status_bar", udid, "list"], timeout: 10).contains("9:41") }
    func setStatusBar(clean: Bool) throws {
        if clean {
            try Shell.simctl(["status_bar", udid, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
                              "--cellularMode", "active", "--cellularBars", "4", "--operatorName", "", "--batteryState", "charged", "--batteryLevel", "100"])
        } else { try Shell.simctl(["status_bar", udid, "clear"]) }
    }

    func textSize() throws -> String { try Shell.simctl(["ui", udid, "content_size"], timeout: 10).trimmingCharacters(in: .whitespacesAndNewlines) }
    func changeTextSize(larger: Bool) throws -> String {
        try Shell.simctl(["ui", udid, "content_size", larger ? "increment" : "decrement"])
        return try textSize()
    }

    func setLocation(latitude: Double, longitude: Double) throws { try Shell.simctl(["location", udid, "set", "\(latitude),\(longitude)"]) }
    func clearLocation() throws { try Shell.simctl(["location", udid, "clear"]) }
    func shake() throws { try Shell.simctl(["spawn", udid, "notifyutil", "-p", "com.apple.UIKit.SimulatorShake"]) }

    func sendTestNotification(app: String?) throws -> String {
        guard let app else { throw Failure("needs --app") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simpane-push-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONSerialization.data(withJSONObject: ["aps": ["alert": ["title": "simpane", "body": "Test notification"], "sound": "default"]]).write(to: file)
        try Shell.simctl(["push", udid, app, file.path])
        return "Notification sent to \(app)"
    }
    func setPermissions(app: String, grant: Bool) throws -> String {
        try Shell.simctl(["privacy", udid, grant ? "grant" : "reset", "all", app])
        return grant ? "\(app) may use everything" : "\(app) will ask for permissions again"
    }

    /// simctl captures the Duo's cover screen unless told otherwise, even while the inner one is in use.
    private var displayArgument: [String] { duo.map { ["--display=\($0.current.simctlDisplay)"] } ?? [] }
    func screenshot(to url: URL) throws { try Shell.simctl(["io", udid, "screenshot", "--type=png"] + displayArgument + [url.path], timeout: 20) }
    func startRecording() throws -> ScreenRecording {
        try Recording(udid: udid, movie: FileManager.default.temporaryDirectory.appendingPathComponent("simpane-\(UUID().uuidString).mov"), options: displayArgument)
    }

    func logTail(app: String?) throws -> LogTail {
        var arguments = ["simctl", "spawn", udid, "log", "stream", "--style", "compact", "--level", "info"]
        if let app {
            var predicate = "subsystem == \"\(app)\""
            if let info = try? Shell.simctl(["appinfo", udid, app]),
               let plist = try? PropertyListSerialization.propertyList(from: Data(info.utf8), format: nil) as? [String: Any],
               let executable = plist["CFBundleExecutable"] as? String, executable.range(of: "^[A-Za-z0-9 ._-]+$", options: .regularExpression) != nil {
                predicate = "process == \"\(executable)\" OR " + predicate
            }
            arguments += ["--predicate", predicate]
        }
        return try LogTail(executable: "/usr/bin/xcrun", arguments: arguments, parse: LogTail.parseAppleLog)
    }
}

/// SimBridge's ScreenSource as a ScreenFeed.
final class IOSScreen: ScreenFeed, @unchecked Sendable {
    private let source: ScreenSource
    private let duo: DuoController?
    private let turned = TurnedFrame()
    init(udid: String, duo: DuoController?) {
        source = ScreenSource(udid: udid)
        self.duo = duo
        // Show whichever Duo screen is in use.
        duo?.observe { [source] panel in source.prefer(width: panel.size.width, height: panel.size.height) }
        // A turn changes the picture without new pixels: draw it again.
        duo?.observeTurns { [source] in source.onChange?() }
    }

    var onChange: (@Sendable () -> Void)? { get { source.onChange } set { source.onChange = newValue } }
    var onState: (@Sendable (String?) -> Void)? { get { source.onState } set { source.onState = newValue } }
    func start() { source.start(); duo?.start() }
    func stop() { source.stop(); duo?.stop() }
    var hasFrame: Bool { source.current() != nil }
    func setDisplaySize(width: Int, height: Int) {}

    func withFrame<T>(_ body: (FrameAccess) throws -> T) rethrows -> T? {
        guard let surface = source.current() else { return nil }
        guard IOSurfaceGetPixelFormat(surface) == 0x42475241 /* 'BGRA' */, IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { return nil }
        // A Duo screen in landscape: stand the picture upright in a copy.
        let shown = DuoPanel(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
        if let duo, let shown { duo.noteShown(shown) }
        if let duo, let shown, case let turns = duo.turns(for: shown), turns != 0 {
            let rotated = turned.rotate(surface, turns: turns)
            IOSurfaceUnlock(surface, .readOnly, nil)
            guard let rotated else { return nil }
            return try turned.lock.withLock {
                try body(FrameAccess(base: UnsafeRawPointer(rotated.base), width: rotated.width, height: rotated.height, bytesPerRow: rotated.width * 4,
                                     layout: .bgra(FrameConverter.colorSpace(of: surface)), stamp: { rotated.stamp }))
            }
        }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        // The surface is recycled in place: the simulator can redraw while we read. Its seed tells.
        let frame = FrameAccess(base: UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)), width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface),
                                bytesPerRow: IOSurfaceGetBytesPerRow(surface), layout: .bgra(FrameConverter.colorSpace(of: surface)),
                                stamp: { UInt64(IOSurfaceGetSeed(surface)) })
        return try body(frame)
    }

    func snapshotCounters() -> ScreenCounters {
        let c = source.snapshotCounters()
        return ScreenCounters(notified: c.notified, changed: c.changed, rechecks: c.rechecks)
    }
}

/// SimBridge's SimHID as a DeviceInput.
final class IOSInput: DeviceInput, @unchecked Sendable {
    let hid: SimHID
    private let duo: DuoController?
    private let udid: String
    init(_ hid: SimHID, duo: DuoController?) {
        self.hid = hid; udid = hid.udid; self.duo = duo
    }
    func touch(down: Bool, x: Double, y: Double, edge: UInt32) -> Bool {
        // The picture was stood upright for a Duo screen in landscape; touches go to the framebuffer's own axes.
        // On a Duo, touches go to the screen being shown.
        // The edge turns too, or a swipe up from the bottom of the landscape inner screen is not a system gesture.
        var point = (x: x, y: y), edge = edge
        if let duo {
            let screen = duo.touchPanel, turns = duo.turns(for: screen)
            hid.touchTarget = screen.touchTarget
            point = DuoPanel.framebufferPoint(x: x, y: y, turns: turns)
            edge = DuoPanel.framebufferEdge(edge, turns: turns)
        }
        return hid.touch(down: down, x: point.x, y: point.y, edge: edge)
    }
    func key(usage: UInt32, down: Bool) -> Bool { hid.key(usage: usage, down: down) }
    func reconnect() { hid.reconnect() }
    func setPasteboard(_ text: String) throws { try Shell.simctl(["pbcopy", udid], input: Data(text.utf8), timeout: 10) }
    var pasteModifier: UInt32 { HIDKeys.leftCommand }
}

/// A framebuffer's picture turned upright, kept until the framebuffer changes.
final class TurnedFrame: @unchecked Sendable {
    struct Pixels { let base: UnsafeMutableRawPointer; let width: Int; let height: Int; let stamp: UInt64 }
    let lock = NSLock()
    private var buffer: UnsafeMutableRawPointer?, capacity = 0
    private var last: (id: IOSurfaceID, seed: UInt32, turns: Int)?
    private var pixels: Pixels?

    deinit { buffer?.deallocate() }

    /// Call with the surface locked for reading. Nil when vImage fails.
    func rotate(_ surface: IOSurface, turns: Int) -> Pixels? {
        lock.withLock { () -> Pixels? in
            let id = IOSurfaceGetID(surface), seed = IOSurfaceGetSeed(surface)
            if let last, last.id == id, last.seed == seed, last.turns == turns, let pixels { return pixels }
            let w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface)
            let (outW, outH) = turns % 2 == 1 ? (h, w) : (w, h)
            if capacity < outW * outH * 4 {
                buffer?.deallocate()
                capacity = outW * outH * 4
                buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 64)
            }
            guard let buffer else { return nil }
            var input = vImage_Buffer(data: IOSurfaceGetBaseAddress(surface), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: IOSurfaceGetBytesPerRow(surface))
            var output = vImage_Buffer(data: buffer, height: vImagePixelCount(outH), width: vImagePixelCount(outW), rowBytes: outW * 4)
            // Quarter turns counterclockwise, as vImage counts them.
            let rotation = UInt8(((turns % 4) + 4) % 4)
            var black: [UInt8] = [0, 0, 0, 255]
            guard vImageRotate90_ARGB8888(&input, &output, rotation, &black, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
            last = (id, seed, turns)
            pixels = Pixels(base: buffer, width: outW, height: outH, stamp: UInt64(seed) | (UInt64(turns) << 40))
            return pixels
        }
    }
}

