import EmuBridge
import Foundation
import SimpaneCore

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
    var homeNeedsCheck: Bool { false }
    func homeFallback() {}

    func press(_ button: DeviceButton, input: DeviceInput) {
        guard let input = input as? AndroidInput else { return }
        switch button {
        case .home: input.key(named: "GoHome")
        case .back: input.key(named: "GoBack")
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

    private func fontScale() throws -> Double { Double(try ADB.shell(link.serial(), "settings get system font_scale").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1 }
    func textSize() throws -> String { FontScale.describe(try fontScale()) }
    func changeTextSize(larger: Bool) throws -> String {
        let next = FontScale.next(after: try fontScale(), larger: larger)
        _ = try ADB.shell(link.serial(), "settings put system font_scale \(next)")
        return FontScale.describe(next)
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
        guard AndroidPackage.isName(app) else { throw Failure("\(app) is not a package name") }
        let dump = try ADB.shell(serial, "dumpsys package \(app)")
        guard dump.contains("Package [\(app)]") else { throw Failure("\(app) is not installed") }
        return AndroidPackage.runtimePermissions(inDump: dump)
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
            guard AndroidPackage.isName(app) else { throw Failure("\(app) is not a package name") }
            let listing = try ADB.shell(serial, "pm list packages -U \(app)")
            guard let line = listing.split(separator: "\n").first(where: { $0.hasPrefix("package:\(app) ") }),
                  let uid = line.split(separator: ":").last.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) else { throw Failure("\(app) is not installed") }
            arguments += ["--uid=\(uid)"]
        }
        return try LogTail(executable: adb, arguments: arguments, parse: LogLine.parseLogcat)
    }
}
