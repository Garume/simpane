import Foundation
import SimBridge
import SimpaneCore

let version = "0.1.0"

let usage = """
simpane \(version) — an iOS Simulator in a Ghostty pane.

  simpane [view] [SIMULATOR] [options]   Show a booted simulator and control it.
  simpane list                           List simulators.
  simpane record [SIMULATOR] --output FILE [--duration SECONDS]
                                         Record the screen to .mp4, .mov or .gif.
  simpane doctor [SIMULATOR]             Check that this Xcode and terminal can run simpane.
  simpane bench [SIMULATOR] [--seconds N]
                                         Send a fixed scroll gesture, for measuring.
  simpane --version                      Print the version.

SIMULATOR is a name or UDID (or a terminal-phone phone name). Without it, simpane uses
the only booted simulator, or the one it showed last.

View options:
  --split right|left|down|up   Open in a new Ghostty split instead of this pane.
  --read-only                  Show only; ignore clicks and keys.
  --focus                      No header or toolbar (⌃G toggles).
  --frame NAME                 Frame colour: \(FrameFinish.allCases.map(\.rawValue).joined(separator: ", ")).
  --max-fps N                  Upper limit on frames per second (default 60).
  --typing keys|keys-us|keys-jis|paste
                               How text is typed. Default keys: key presses for ASCII (layout from
                               this Mac's keyboard), paste for the rest. paste: everything by paste.
  --app BUNDLE_ID              The app under development: filters logs, enables its tools.
  --scroll-gain X              Wheel and trackpad scroll speed (default 1; also in ⌃T Tools, where it is remembered).
  --no-color-convert           Pass wide-gamut colours through unconverted (slightly faster, slightly oversaturated).
  --stats                      Log timing every 5 s to ~/Library/Logs/simpane/.

Keys: ⌃] quit · ⌃P simulators · ⌃B home · ⌃L lock · ⌃S screenshot · ⌃R record
      ⌃F frame · ⌃T tools · ⌃O logs · ⌃G focus · ⌃N timing · ⌃Space simulator keyboard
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

/// Finds the simulator the user means.
func resolve(_ name: String?) -> SimulatorInfo {
    let all = SimRuntime.simulators()
    guard !all.isEmpty else { fail("CoreSimulator returned no simulators. Is Xcode installed and selected (xcode-select -p)?") }
    let booted = all.filter(\.isBooted)
    if let name {
        if let match = all.first(where: { $0.udid.caseInsensitiveCompare(name) == .orderedSame }) { return match }
        let named = all.filter { $0.name == name }
        if let match = named.first(where: \.isBooted) ?? named.first { return match }
        // A phone registered with terminal-phone.
        let phone = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/terminal-phone/phones/\(name)/phone.json")
        if let data = try? Data(contentsOf: phone), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let udid = json["udid"] as? String,
           let match = all.first(where: { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }) { return match }
        fail("No simulator named \(name). Run: simpane list")
    }
    if booted.count == 1 { return booted[0] }
    if let last = Config.load().lastDevice, let match = booted.first(where: { $0.udid == last }) { return match }
    if booted.isEmpty { fail("No simulator is booted. Boot one first (for example with SimFleet or: xcrun simctl boot NAME).") }
    fail("Several simulators are booted; say which one:\n" + booted.map { "  simpane view \"\($0.name)\"" }.joined(separator: "\n"))
}

func runView(_ arguments: [String]) {
    let (positional, options) = parse(arguments, flags: ["read-only", "focus", "stats", "no-color-convert"])
    let device = resolve(positional.first)
    guard device.isBooted else { fail("\(device.name) is \(device.state.lowercased()). Boot it first.") }
    if let direction = options["split"] {
        var command = [CommandLine.arguments[0].hasPrefix("/") ? CommandLine.arguments[0] : (Bundle.main.executablePath ?? "simpane"), "view", device.udid]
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
    if SimRuntime.needsNewHIDTransport {
        FileHandle.standardError.write(Data("simpane: CoreSimulator \(SimRuntime.coreSimulatorVersion ?? "?") sends input a new way that simpane does not implement yet. The screen will show; clicks and keys may not work.\n".utf8))
        Thread.sleep(forTimeInterval: 2)
    }
    do { try Viewer(device: device, options: view).run() } catch { fail("\(error)") }
}

func runList() {
    for simulator in SimRuntime.simulators() {
        print("\(simulator.isBooted ? "●" : "○") \(simulator.name)  \(simulator.udid)  \(simulator.deviceType) · \(simulator.runtime) · \(simulator.state)")
    }
}

func runDoctor(_ arguments: [String]) {
    var ok = true
    func check(_ name: String, _ passed: Bool, _ detail: String = "") { if !passed { ok = false }; print("\(passed ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : " — \(detail)")") }
    print("Xcode: \(SimRuntime.developerDir)")
    print("CoreSimulator: \(SimRuntime.coreSimulatorVersion ?? "not found")")
    for capability in SimRuntime.capabilities() { check(capability.name, capability.available) }
    check("Input transport", !SimRuntime.needsNewHIDTransport, SimRuntime.needsNewHIDTransport ? "CoreSimulator 1155.4+ needs DTUHID, which simpane does not implement" : "legacy Indigo")
    let environment = ProcessInfo.processInfo.environment
    check("Terminal", environment["TERM_PROGRAM"] == "ghostty", "\(environment["TERM_PROGRAM"] ?? "unknown") \(environment["TERM_PROGRAM_VERSION"] ?? "")")
    let simulators = SimRuntime.simulators()
    check("Simulators", !simulators.isEmpty, "\(simulators.filter(\.isBooted).count) booted of \(simulators.count)")
    if let name = arguments.first ?? simulators.first(where: \.isBooted)?.udid {
        let device = resolve(name)
        let source = ScreenSource(udid: device.udid)
        let state = Locked("no answer")
        source.onState = { reason in state.set(reason ?? "connected") }
        source.start(); Thread.sleep(forTimeInterval: 1.5)
        let connected = source.current() != nil
        check("Screen of \(device.name)", connected, state.get())
        source.stop()
        check("Input to \(device.name)", (try? SimHID(udid: device.udid)) != nil)
    }
    exit(ok ? 0 : 1)
}

func runRecord(_ arguments: [String]) {
    let (positional, options) = parse(arguments, flags: [])
    guard let output = options["output"] else { fail("record needs --output FILE (.mp4, .mov or .gif)") }
    let device = resolve(positional.first)
    guard device.isBooted else { fail("\(device.name) is \(device.state.lowercased()). Boot it first.") }
    var duration: Double?
    if let value = options["duration"] { guard let seconds = Double(value), seconds > 0 else { fail("--duration must be a positive number of seconds") }; duration = seconds }
    do { try Recording.run(udid: device.udid, duration: duration, output: URL(fileURLWithPath: output)) } catch { fail("\(error)") }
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
