import Foundation

// Everything in this module talks to Apple's private CoreSimulator and SimulatorKit frameworks
// through the Objective-C runtime. Nothing outside this module does. The calls follow
// serve-sim (Apache-2.0, © Evan Bacon) and idb (MIT, © Meta); see NOTICE.md.

public struct SimBridgeError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct SimulatorInfo: Equatable, Sendable {
    public let udid: String, name: String, state: String, deviceType: String, runtime: String
    /// The main screen in pixels and its pixels per point. Zero when CoreSimulator does not say.
    public let pixelWidth: Int, pixelHeight: Int
    public let scale: Double
    public var isBooted: Bool { state == "Booted" }
}

public enum SimRuntime {
    /// CoreSimulator's device state for a booted simulator.
    static let bootedState = 3

    private static let loaded: Void = {
        let dev = developerDir
        // CoreSimulator is installed system-wide; SimulatorKit lives inside Xcode and moved in Xcode 27.
        for path in ["/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
                     "\(dev)/Library/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
                     "\(dev)/../SharedFrameworks/SimulatorKit.framework/SimulatorKit",
                     "\(dev)/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit"] {
            _ = dlopen(path, RTLD_NOW)
        }
    }()
    public static func load() { _ = loaded }

    /// The active Xcode's Developer directory (`xcode-select -p`).
    public static let developerDir: String = {
        let fallback = "/Applications/Xcode.app/Contents/Developer"
        if let override = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !override.isEmpty { return override }
        let pipe = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return fallback }
        process.waitUntilExit()
        let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? fallback : path
    }()

    /// CoreSimulator's bundle version, for example "1051.55".
    public static let coreSimulatorVersion: String? = {
        Bundle(path: "/Library/Developer/PrivateFrameworks/CoreSimulator.framework")?.infoDictionary?["CFBundleVersion"] as? String
    }()

    /// From CoreSimulator 1155.4 (Xcode 27) input moves from the legacy Indigo transport, which
    /// simpane uses, to DTUHID, which it does not implement.
    public static var needsNewHIDTransport: Bool {
        guard let version = coreSimulatorVersion else { return false }
        return version.compare("1155.4", options: .numeric) != .orderedAscending
    }

    static func allDevices() -> [NSObject] {
        load()
        guard let contextClass = NSClassFromString("SimServiceContext") as? NSObject.Type else { return [] }
        let shared = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
        guard contextClass.responds(to: shared),
              let context = contextClass.perform(shared, with: developerDir, with: nil)?.takeUnretainedValue() as? NSObject else { return [] }
        let defaultSet = NSSelectorFromString("defaultDeviceSetWithError:")
        guard context.responds(to: defaultSet),
              let set = context.perform(defaultSet, with: nil)?.takeUnretainedValue() as? NSObject else { return [] }
        return set.value(forKey: "devices") as? [NSObject] ?? []
    }

    static func device(udid: String) -> NSObject? {
        allDevices().first { ($0.value(forKey: "UDID") as? NSUUID)?.uuidString.caseInsensitiveCompare(udid) == .orderedSame }
    }

    static func info(_ device: NSObject) -> SimulatorInfo {
        let type = device.value(forKey: "deviceType") as? NSObject
        let runtime = device.value(forKey: "runtime") as? NSObject
        var width = 0, height = 0, scale = 0.0
        if let type {
            if type.responds(to: NSSelectorFromString("mainScreenSize")), let size = (type.value(forKey: "mainScreenSize") as? NSValue)?.sizeValue {
                width = Int(size.width.rounded()); height = Int(size.height.rounded())
            }
            if type.responds(to: NSSelectorFromString("mainScreenScale")) { scale = (type.value(forKey: "mainScreenScale") as? NSNumber)?.doubleValue ?? 0 }
        }
        return SimulatorInfo(udid: (device.value(forKey: "UDID") as? NSUUID)?.uuidString ?? "",
                             name: device.value(forKey: "name") as? String ?? "",
                             state: device.value(forKey: "stateString") as? String ?? "Unknown",
                             deviceType: type?.value(forKey: "name") as? String ?? "",
                             runtime: runtime?.value(forKey: "name") as? String ?? "",
                             pixelWidth: width, pixelHeight: height, scale: scale)
    }

    /// Every simulator CoreSimulator knows, booted ones first.
    public static func simulators() -> [SimulatorInfo] {
        allDevices().map(info).sorted { ($0.isBooted ? 0 : 1, $0.name) < ($1.isBooted ? 0 : 1, $1.name) }
    }
    public static func simulator(udid: String) -> SimulatorInfo? { device(udid: udid).map(info) }

    /// What simpane needs from the private frameworks, and whether this Xcode has it.
    public static func capabilities() -> [(name: String, available: Bool)] {
        load()
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        func symbol(_ name: String) -> Bool { dlsym(handle, name) != nil }
        return [
            ("SimServiceContext", NSClassFromString("SimServiceContext") != nil),
            ("SimDeviceLegacyHIDClient", NSClassFromString("_TtC12SimulatorKit24SimDeviceLegacyHIDClient") != nil),
            ("IndigoHIDMessageForMouseNSEvent", symbol("IndigoHIDMessageForMouseNSEvent")),
            ("IndigoHIDMessageForButton", symbol("IndigoHIDMessageForButton")),
            ("IndigoHIDMessageForKeyboardArbitrary", symbol("IndigoHIDMessageForKeyboardArbitrary")),
        ]
    }
}
