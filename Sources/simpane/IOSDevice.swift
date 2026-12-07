import Foundation
import IOSurface
import SimBridge
import SimpaneCore

/// An iOS Simulator: the screen and input through SimBridge, everything else through simctl.
final class IOSDevice: Device {
    let info: DeviceInfo
    var platform: Platform { .ios }
    private var udid: String { info.id }

    init(_ info: DeviceInfo) { self.info = info }

    func makeScreen() -> ScreenFeed { IOSScreen(udid: udid) }
    func makeInput() -> Result<DeviceInput, Failure> {
        do { return .success(IOSInput(try SimHID(udid: udid))) }
        catch { return .failure(Failure(SimRuntime.needsNewHIDTransport ? "this Xcode needs a newer simpane" : "the simulator is not reachable")) }
    }
    func refreshedInfo() -> DeviceInfo? { SimRuntime.simulator(udid: udid).map(DeviceInfo.init) }
    func boot() throws {
        do { try Shell.simctl(["boot", udid], timeout: 120) }
        // Already booted (someone else was quicker) is what we wanted.
        catch let error as Failure where error.description.contains("current state: Booted") {}
    }

    var buttons: [Viewer.Action] { [.home, .lock, .reload] }
    var tools: Set<Viewer.Tool> { [.reload, .devMenu, .shake, .statusBar, .dark, .textLarger, .textSmaller, .location, .push, .grant, .resetPermissions, .logs, .scrollSpeed, .fleet, .simulatorApp] }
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

    func screenshot(to url: URL) throws { try Shell.simctl(["io", udid, "screenshot", "--type=png", url.path], timeout: 20) }
    func startRecording() throws -> ScreenRecording {
        try Recording(udid: udid, movie: FileManager.default.temporaryDirectory.appendingPathComponent("simpane-\(UUID().uuidString).mov"))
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
    init(udid: String) { source = ScreenSource(udid: udid) }

    var onChange: (@Sendable () -> Void)? { get { source.onChange } set { source.onChange = newValue } }
    var onState: (@Sendable (String?) -> Void)? { get { source.onState } set { source.onState = newValue } }
    func start() { source.start() }
    func stop() { source.stop() }
    var hasFrame: Bool { source.current() != nil }
    func setDisplaySize(width: Int, height: Int) {}

    func withFrame<T>(_ body: (FrameAccess) throws -> T) rethrows -> T? {
        guard let surface = source.current() else { return nil }
        guard IOSurfaceGetPixelFormat(surface) == 0x42475241 /* 'BGRA' */, IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { return nil }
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
    private let udid: String
    init(_ hid: SimHID) { self.hid = hid; udid = hid.udid }
    func touch(down: Bool, x: Double, y: Double, edge: UInt32) -> Bool { hid.touch(down: down, x: x, y: y, edge: edge) }
    func key(usage: UInt32, down: Bool) -> Bool { hid.key(usage: usage, down: down) }
    func reconnect() { hid.reconnect() }
    func setPasteboard(_ text: String) throws { try Shell.simctl(["pbcopy", udid], input: Data(text.utf8), timeout: 10) }
    var pasteModifier: UInt32 { HIDKeys.leftCommand }
}
