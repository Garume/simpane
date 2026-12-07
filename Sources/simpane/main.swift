import Foundation
import EmuBridge
import SimBridge
import SimpaneCore

let version = "0.1.0"

let usage = """
simpane \(version) — an iOS Simulator or Android emulator in a Ghostty pane.

  simpane [view] [DEVICE] [options]      Show a running simulator or emulator and control it.
  simpane list                           List simulators and Android virtual devices.
  simpane record [DEVICE] --output FILE [--duration SECONDS]
                                         Record the screen to .mp4, .mov or .gif.
  simpane doctor [DEVICE]                Check that this Mac and terminal can run simpane.
  simpane bench [DEVICE] [--seconds N]
                                         Send a fixed scroll gesture, for measuring.
  simpane --version                      Print the version.

DEVICE is a simulator's name or UDID (or a terminal-phone phone name), or an Android
virtual device's name or AVD name (android:AVD to be exact). Without it, simpane uses
the only running device, or the one it showed last.

View options:
  --split right|left|down|up   Open in a new Ghostty split instead of this pane.
  --read-only                  Show only; ignore clicks and keys.
  --focus                      No header or toolbar (⌃G toggles).
  --frame NAME                 Frame colour: \(FrameFinish.allCases.map(\.rawValue).joined(separator: ", ")).
  --max-fps N                  Upper limit on frames per second (default 60).
  --typing keys|keys-us|keys-jis|paste
                               How text is typed. Default keys: key presses for ASCII (layout from
                               this Mac's keyboard), paste for the rest. paste: everything by paste.
  --app BUNDLE_ID              The app under development (an Android package name on Android):
                               filters logs, enables its tools.
  --scroll-gain X              Wheel and trackpad scroll speed (default 1; also in ⌃T Tools, where it is remembered).
  --no-color-convert           Pass wide-gamut colours through unconverted (slightly faster, slightly oversaturated).
  --stats                      Log timing every 5 s to ~/Library/Logs/simpane/.

Keys: ⌃] quit · ⌃P devices · ⌃B home · ⌃L lock (power) · ⌃S screenshot · ⌃R record
      ⌃F frame · ⌃T tools · ⌃O logs · ⌃G focus · ⌃N timing · ⌃Space device keyboard
      Android: esc is Back.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("simpane: \(message)\n".utf8))
    exit(1)
}

/// Splits arguments into positionals and `--name value` / `--flag` options.
func parse(_ arguments: [String], flags: Set<String>) -> (positional: [String], options: [String: String]) {
    var positional: [String] = [], options: [String: String] = [:], index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument.hasPrefix("--") {
            let body = String(argument.dropFirst(2))
            if let equals = body.firstIndex(of: "=") { options[String(body[..<equals])] = String(body[body.index(after: equals)...]) }
            else if flags.contains(body) { options[body] = "true" }
            else if index + 1 < arguments.count { options[body] = arguments[index + 1]; index += 1 }
            else { fail("--\(body) needs a value") }
        } else { positional.append(argument) }
        index += 1
    }
    return (positional, options)
}

/// Finds the device the user means.
func resolve(_ name: String?) -> DeviceInfo {
    let all = Devices.all()
    guard !all.isEmpty else { fail("No simulators or Android virtual devices found. Is Xcode installed and selected (xcode-select -p), or the Android SDK (ANDROID_HOME)?") }
    let booted = all.filter(\.isBooted)
    if let name {
        if let match = Devices.find(key: name) { return match }
        if let match = all.first(where: { $0.id.caseInsensitiveCompare(name) == .orderedSame }) { return match }
        let named = all.filter { $0.name == name }
        if let match = named.first(where: \.isBooted) ?? named.first { return match }
        // A phone registered with terminal-phone.
        let phone = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/terminal-phone/phones/\(name)/phone.json")
        if let data = try? Data(contentsOf: phone), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let udid = json["udid"] as? String,
           let match = all.first(where: { $0.platform == .ios && $0.id.caseInsensitiveCompare(udid) == .orderedSame }) { return match }
        fail("No simulator or emulator named \(name). Run: simpane list")
    }
    if booted.count == 1 { return booted[0] }
    if let last = Config.load().lastDevice, let match = booted.first(where: { $0.configKey == last }) { return match }
    if booted.isEmpty { fail("Nothing is running. Boot a simulator (xcrun simctl boot NAME) or start an emulator (emulator -avd NAME) first.") }
    fail("Several devices are running; say which one:\n" + booted.map { "  simpane view \"\($0.configKey)\"   # \($0.name)" }.joined(separator: "\n"))
}

func runView(_ arguments: [String]) {
    let (positional, options) = parse(arguments, flags: ["read-only", "focus", "stats", "no-color-convert"])
    let device = resolve(positional.first)
    guard device.isBooted else { fail("\(device.name) is \(device.platform == .ios ? device.state.lowercased() : "not running"). \(device.platform == .ios ? "Boot it" : "Start it (emulator -avd \(device.id))") first.") }
    if let direction = options["split"] {
        var command = [CommandLine.arguments[0].hasPrefix("/") ? CommandLine.arguments[0] : (Bundle.main.executablePath ?? "simpane"), "view", device.configKey]
        for (key, value) in options.sorted(by: { $0.key < $1.key }) where key != "split" { command += value == "true" ? ["--\(key)"] : ["--\(key)", value] }
        do { try Split.open(direction: direction, command: command) } catch { fail("\(error)") }
        return
    }
    var view = ViewOptions()
    view.readOnly = options["read-only"] != nil
    view.focus = options["focus"] != nil
    view.stats = options["stats"] != nil
    view.convertColor = options["no-color-convert"] == nil
    view.app = options["app"]
    if let name = options["frame"] { guard let finish = FrameFinish(named: name) else { fail("--frame must be one of: \(FrameFinish.allCases.map(\.rawValue).joined(separator: ", "))") }; view.frame = finish }
    if let value = options["max-fps"] { guard let fps = Double(value), fps >= 1 else { fail("--max-fps must be a number, 1 or more") }; view.maxFPS = fps }
    if let value = options["scroll-gain"] { guard let gain = Double(value), gain > 0 else { fail("--scroll-gain must be a positive number") }; view.scrollGain = gain }
    switch options["typing"] {
    case nil, "keys": view.typing = .keys(macKeyboardLayout())
    case "keys-us": view.typing = .keys(.us)
    case "keys-jis": view.typing = .keys(.jis)
    case "paste": view.typing = .paste
    default: fail("--typing must be keys, keys-us, keys-jis or paste")
    }
    if device.platform == .ios, SimRuntime.needsNewHIDTransport {
        FileHandle.standardError.write(Data("simpane: CoreSimulator \(SimRuntime.coreSimulatorVersion ?? "?") sends input a new way that simpane does not implement yet. The screen will show; clicks and keys may not work.\n".utf8))
        Thread.sleep(forTimeInterval: 2)
    }
    do { try Viewer(device: device, options: view).run() } catch { fail("\(error)") }
}

func runList() {
    let simulators = SimRuntime.simulators(), emulators = EmulatorRuntime.emulators()
    if !simulators.isEmpty { print("iOS Simulators") }
    for simulator in simulators {
        print("\(simulator.isBooted ? "●" : "○") \(simulator.name)  \(simulator.udid)  \(simulator.deviceType) · \(simulator.runtime) · \(simulator.state)")
    }
    if !emulators.isEmpty { print((simulators.isEmpty ? "" : "\n") + "Android emulators") }
    for emulator in emulators {
        print("\(emulator.isRunning ? "●" : "○") \(emulator.name)  android:\(emulator.avd)  \(emulator.deviceType) · \(emulator.runtime) · \(emulator.isRunning ? "Running" + (emulator.serial.map { " (\($0))" } ?? "") : "Stopped")")
    }
    if simulators.isEmpty && emulators.isEmpty { print("No simulators or Android virtual devices found.") }
}

func runDoctor(_ arguments: [String]) {
    var ok = true
    func check(_ name: String, _ passed: Bool, _ detail: String = "") { if !passed { ok = false }; print("\(passed ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : " — \(detail)")") }
    func note(_ name: String, _ detail: String) { print("· \(name) — \(detail)") }
    let environment = ProcessInfo.processInfo.environment
    check("Terminal", environment["TERM_PROGRAM"] == "ghostty", "\(environment["TERM_PROGRAM"] ?? "unknown") \(environment["TERM_PROGRAM_VERSION"] ?? "")")

    print("\niOS")
    let simulators = SimRuntime.simulators()
    print("Xcode: \(SimRuntime.developerDir)")
    print("CoreSimulator: \(SimRuntime.coreSimulatorVersion ?? "not found")")
    if SimRuntime.coreSimulatorVersion != nil {
        for capability in SimRuntime.capabilities() { check(capability.name, capability.available) }
        check("Input transport", !SimRuntime.needsNewHIDTransport, SimRuntime.needsNewHIDTransport ? "CoreSimulator 1155.4+ needs DTUHID, which simpane does not implement" : "legacy Indigo")
        check("Simulators", !simulators.isEmpty, "\(simulators.filter(\.isBooted).count) booted of \(simulators.count)")
    } else { note("Simulators", "Xcode not found; iOS is unavailable") }

    print("\nAndroid")
    let emulators = EmulatorRuntime.emulators()
    if let sdk = EmulatorRuntime.installedSDK {
        print("SDK: \(sdk.path)")
        check("Emulator", EmulatorRuntime.emulatorPath != nil, EmulatorRuntime.emulatorPath ?? "not found in the SDK")
        check("adb", EmulatorRuntime.adbPath != nil, EmulatorRuntime.adbPath ?? "install Android SDK Platform-Tools")
        check("Virtual devices", !emulators.isEmpty, "\(emulators.filter(\.isRunning).count) running of \(emulators.count)")
    } else { note("SDK", "not found (set ANDROID_HOME); Android is unavailable") }

    let chosen = arguments.first.map { resolve($0) } ?? Devices.booted().first
    if let device = chosen {
        print("\n\(device.name)")
        guard device.isBooted else { check("Running", false, "start it first"); exit(1) }
        let host = device.open()
        let source = host.makeScreen()
        let state = Locked("no answer"), framed = Locked(false)
        source.onState = { reason in state.set(reason ?? "connected") }
        source.onChange = { framed.set(true) }
        source.start()
        let deadline = Date().addingTimeInterval(3)
        while !source.hasFrame, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        check("Screen", source.hasFrame, source.hasFrame ? "connected" : state.get())
        source.stop()
        switch host.makeInput() {
        case .success(let input):
            // A key up for a key nobody holds changes nothing on either platform.
            check("Input", input.key(usage: 0xe1, down: false), "")
            if let android = input as? AndroidInput {
                if android.keysThroughShell { note("Keyboard input", "off in this virtual device (hw.keyboard=no): keys go through adb, a few hundred ms per batch. Turn on \"Enable keyboard input\" in Android Studio's Device Manager for faster typing") }
                else { check("Keyboard input", true, "on") }
            }
        case .failure(let problem): check("Input", false, problem.description)
        }
    }
    exit(ok ? 0 : 1)
}

func runRecord(_ arguments: [String]) {
    let (positional, options) = parse(arguments, flags: [])
    guard let output = options["output"] else { fail("record needs --output FILE (.mp4, .mov or .gif)") }
    let device = resolve(positional.first)
    guard device.isBooted else { fail("\(device.name) is not running. Start it first.") }
    var duration: Double?
    if let value = options["duration"] { guard let seconds = Double(value), seconds > 0 else { fail("--duration must be a positive number of seconds") }; duration = seconds }
    do { try Recording.run(device: device.open(), duration: duration, output: URL(fileURLWithPath: output)) } catch { fail("\(error)") }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "-h", "--help", "help": print(usage)
case "-v", "--version", "version": print("simpane \(version)")
case "list": runList()
case "doctor": runDoctor(Array(arguments.dropFirst()))
case "record": runRecord(Array(arguments.dropFirst()))
case "bench": Bench.run(Array(arguments.dropFirst()))
case "view": runView(Array(arguments.dropFirst()))
default: runView(arguments)
}
