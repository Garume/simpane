import CryptoKit
import Foundation

/// An Android Virtual Device: one the emulator can run, and, when it is running, how to reach it.
public struct EmulatorInfo: Equatable, Sendable {
    /// The AVD's name, as `emulator -avd NAME` takes it.
    public let avd: String
    public let name: String
    public let deviceType: String
    public let runtime: String
    /// The display in pixels, as configured, and its pixels per dp.
    public let pixelWidth: Int, pixelHeight: Int
    public let scale: Double
    /// Whether the device has a hardware keyboard (hw.keyboard). Without one the emulator drops every key it is sent,
    /// Home and Back included, and keys have to go through `adb shell input` instead.
    public let hasKeyboard: Bool
    /// Set while the emulator runs with its gRPC endpoint.
    public let running: Running?
    /// Set while the emulator runs without one: started straight from its qemu binary, as avdslim (and so SimFleet)
    /// does. adb reaches it; simpane turns the endpoint on through its console before showing it.
    public let bare: BareRun?

    public struct Running: Equatable, Sendable {
        public let pid: Int32
        /// The console port; adb knows the device as emulator-PORT.
        public let consolePort: Int
        public let grpcPort: Int
        let token: String?
        let jwksDirectory: String?
        /// When this run started (its discovery file's date).
        let started: Date?
        public var serial: String { "emulator-\(consolePort)" }
    }
    public var isRunning: Bool { running != nil || bare != nil }
    /// The adb serial, such as emulator-5554, when it is known.
    public var serial: String? { running?.serial ?? bare?.serial }

    public struct BareRun: Equatable, Sendable {
        public let avd: String
        public let pid: Int32
        /// The console port from -port; nil when the emulator picked its own.
        public let consolePort: Int?
        public var serial: String? { consolePort.map { "emulator-\($0)" } }
        public init(avd: String, pid: Int32, consolePort: Int?) { self.avd = avd; self.pid = pid; self.consolePort = consolePort }
    }
}

/// Finds AVDs and running emulators. Everything here reads files and the process table; nothing starts a process.
public enum EmulatorRuntime {
    /// Where the emulator writes a pid_NNN.ini for each running instance.
    static var discoveryDirectories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var list: [URL] = []
        if let tmp = ProcessInfo.processInfo.environment["ANDROID_EMULATOR_HOME"] { list.append(URL(fileURLWithPath: tmp).appendingPathComponent("running")) }
        list.append(home.appendingPathComponent("Library/Caches/TemporaryItems/avd/running"))
        return list
    }

    /// Where AVD definitions live: $ANDROID_AVD_HOME, $ANDROID_USER_HOME/avd, or ~/.android/avd.
    static var avdHome: URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["ANDROID_AVD_HOME"], !path.isEmpty { return URL(fileURLWithPath: path) }
        if let path = environment["ANDROID_USER_HOME"], !path.isEmpty { return URL(fileURLWithPath: path).appendingPathComponent("avd") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".android/avd")
    }

    /// Every AVD, running ones first.
    public static func emulators() -> [EmulatorInfo] {
        let running = runningInstances()
        var seen = Set<String>(), list: [EmulatorInfo] = []
        for instance in running {
            seen.insert(instance.avd)
            list.append(describe(avd: instance.avd, directory: instance.directory, running: instance.running))
        }
        let bare = Dictionary(bareRuns(known: Set(running.map(\.running.pid))).map { ($0.avd, $0) }, uniquingKeysWith: { first, _ in first })
        let home = avdHome
        let entries = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        for file in entries where file.pathExtension == "ini" {
            let avd = file.deletingPathExtension().lastPathComponent
            guard !seen.contains(avd) else { continue }
            let ini = readINI(file)
            let directory = ini["path"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("\(avd).avd")
            list.append(describe(avd: avd, directory: directory, running: nil, bare: bare[avd]))
        }
        return list.sorted { ($0.isRunning ? 0 : 1, $0.name) < ($1.isRunning ? 0 : 1, $1.name) }
    }

    public static func emulator(avd: String) -> EmulatorInfo? { emulators().first { $0.avd == avd } }

    /// Running instances from the emulator's discovery files, skipping files left behind by a crash.
    public static func runningInstances() -> [(avd: String, directory: URL?, running: EmulatorInfo.Running)] {
        var found: [(String, URL?, EmulatorInfo.Running)] = []
        for directory in discoveryDirectories {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("pid_") && file.pathExtension == "ini" {
                guard let pid = Int32(file.deletingPathExtension().lastPathComponent.dropFirst(4)), kill(pid, 0) == 0 || errno == EPERM else { continue }
                let ini = readINI(file)
                guard let avd = ini["avd.name"] ?? ini["avd.id"], let grpc = ini["grpc.port"].flatMap(Int.init),
                      let console = ini["port.serial"].flatMap(Int.init) else { continue }
                let started = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                let running = EmulatorInfo.Running(pid: pid, consolePort: console, grpcPort: grpc, token: ini["grpc.token"], jwksDirectory: ini["grpc.jwks"], started: started)
                found.append((avd, ini["avd.dir"].map { URL(fileURLWithPath: $0) }, running))
            }
        }
        return found.sorted { $0.2.consolePort < $1.2.consolePort }
    }

    /// Emulators running without a discovery file, from the process table. `known` are the pids that have one.
    public static func bareRuns(known: Set<Int32>? = nil) -> [EmulatorInfo.BareRun] {
        let known = known ?? Set(runningInstances().map(\.running.pid))
        return Processes.list().compactMap { pid, arguments in
            known.contains(pid) ? nil : bareRun(pid: pid, arguments: arguments)
        }.sorted { ($0.consolePort ?? .max, $0.avd) < ($1.consolePort ?? .max, $1.avd) }
    }

    /// One emulator from its command line: a qemu-system binary with -avd NAME, and -port N when given.
    /// The `emulator` launcher is skipped: the qemu it starts is the one that runs.
    static func bareRun(pid: Int32, arguments: [String]) -> EmulatorInfo.BareRun? {
        guard let program = arguments.first, (program as NSString).lastPathComponent.hasPrefix("qemu-system-"),
              let avdFlag = arguments.firstIndex(of: "-avd"), avdFlag + 1 < arguments.count else { return nil }
        let port = arguments.firstIndex(of: "-port").flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil }
        return EmulatorInfo.BareRun(avd: arguments[avdFlag + 1], pid: pid, consolePort: port)
    }

    static func describe(avd: String, directory: URL?, running: EmulatorInfo.Running?, bare: EmulatorInfo.BareRun? = nil) -> EmulatorInfo {
        let folder = directory ?? avdHome.appendingPathComponent("\(avd).avd")
        let config = readINI(folder.appendingPathComponent("config.ini"))
        let name = config["avd.ini.displayname"].flatMap { $0.isEmpty ? nil : $0 } ?? avd
        // A running emulator writes the settings it actually uses to hardware-qemu.ini, except with -read-only,
        // which leaves an older run's file in place: trust it only when this run wrote it.
        let hardwareFile = folder.appendingPathComponent("hardware-qemu.ini")
        let written = (try? hardwareFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let current = running?.started.flatMap { started in written.map { $0 >= started.addingTimeInterval(-120) } } ?? false
        let hardware = current ? readINI(hardwareFile) : [:]
        let keyboard = (hardware["hw.keyboard"] ?? config["hw.keyboard"] ?? "yes").lowercased()
        let width = Int(config["hw.lcd.width"] ?? "") ?? 0, height = Int(config["hw.lcd.height"] ?? "") ?? 0
        let density = Double(config["hw.lcd.density"] ?? "") ?? 0
        var type = config["hw.device.name"].map(prettyDevice) ?? "Android device"
        if let manufacturer = config["hw.device.manufacturer"], manufacturer != "Google", !type.hasPrefix(manufacturer) { type = "\(manufacturer) \(type)" }
        return EmulatorInfo(avd: avd, name: name, deviceType: type, runtime: runtimeName(config), pixelWidth: width, pixelHeight: height,
                            scale: density > 0 ? density / 160 : 0, hasKeyboard: keyboard == "yes" || keyboard == "true", running: running, bare: bare)
    }

    /// "pixel_8_pro" → "Pixel 8 Pro".
    static func prettyDevice(_ id: String) -> String {
        id.split(separator: "_").map { word in
            let w = String(word)
            if w.allSatisfy(\.isNumber) || w.count <= 2 && w.uppercased() == w { return w }
            if ["xl", "xxl"].contains(w) { return w.uppercased() }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    /// "Android 15 (API 35)" from the AVD's system image.
    static func runtimeName(_ config: [String: String]) -> String {
        let image = config["image.sysdir.1"] ?? config["target"] ?? ""
        guard let range = image.range(of: "android-([0-9A-Za-z.]+)", options: .regularExpression) else { return "Android" }
        let level = String(image[range].dropFirst("android-".count))
        let versions = ["36": "16", "35": "15", "34": "14", "33": "13", "32": "12L", "31": "12", "30": "11", "29": "10", "28": "9", "27": "8.1", "26": "8.0"]
        if let version = versions[level] { return "Android \(version) (API \(level))" }
        return "Android API \(level)"
    }

    static func readINI(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces), value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty, !key.hasPrefix("#") { values[key] = value }
        }
        return values
    }

    /// The SDK's platform-tools and emulator folders: $ANDROID_HOME, $ANDROID_SDK_ROOT, or ~/Library/Android/sdk.
    public static var sdkRoot: URL {
        let environment = ProcessInfo.processInfo.environment
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] { if let path = environment[key], !path.isEmpty { return URL(fileURLWithPath: path) } }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk")
    }

    /// The SDK folder, when it exists.
    public static var installedSDK: URL? {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: sdkRoot.path, isDirectory: &directory) && directory.boolValue ? sdkRoot : nil
    }

    /// The emulator program, from the SDK.
    public static var emulatorPath: String? {
        let candidate = sdkRoot.appendingPathComponent("emulator/emulator").path
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }

    /// adb: from the SDK, else from PATH.
    public static var adbPath: String? {
        let candidate = sdkRoot.appendingPathComponent("platform-tools/adb").path
        if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let path = "\(directory)/adb"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        for path in ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"] where FileManager.default.isExecutableFile(atPath: path) { return path }
        return nil
    }
}

/// The gRPC calls simpane makes to one running emulator.
public final class EmulatorClient: @unchecked Sendable {
    static let service = "/android.emulation.control.EmulatorController/"
    public let info: EmulatorInfo.Running
    let channel: GRPCChannel
    private let credentials: Credentials

    public init(_ running: EmulatorInfo.Running) {
        info = running
        let credentials = Credentials(token: running.token, jwks: running.jwksDirectory)
        self.credentials = credentials
        channel = GRPCChannel(port: running.grpcPort, authorization: { credentials.header() })
    }

    deinit { channel.close(); credentials.remove() }

    public func close() { channel.close() }

    public func call(_ method: String, _ request: Data = Data(), timeout: Double = 10) throws -> Data {
        try channel.unary(Self.service + method, request, timeout: timeout)
    }

    // MARK: Status

    public struct Status: Sendable { public let booted: Bool; public let version: String; public let uptime: UInt64; public let guest: [String: String] }
    public func status(timeout: Double = 5) throws -> Status {
        var booted = false, version = "", uptime: UInt64 = 0, guest: [String: String] = [:]
        for (field, value) in try ProtoReader.fields(call("getStatus", timeout: timeout)) {
            switch field {
            case 1: version = value.string
            case 2: uptime = value.uint64
            case 3: booted = value.int != 0
            case 7:
                var key = "", entry = ""
                for (f, v) in try ProtoReader.fields(value.data) { if f == 1 { key = v.string } else if f == 2 { entry = v.string } }
                guest[key] = entry
            default: break
            }
        }
        return Status(booted: booted, version: version, uptime: uptime, guest: guest)
    }

    // MARK: Screen

    public struct Frame: Sendable {
        public let width: Int, height: Int
        /// 0 portrait, 1 landscape (90°), 2 upside down, 3 landscape (-90°).
        public let rotation: Int
        public let sequence: UInt64
        public let timestampUs: UInt64
        public let pixels: Data
    }

    static func imageFormat(rgba: Bool, mmap handle: String?, width: Int = 0, height: Int = 0) -> Data {
        var format = ProtoWriter()
        format.int(1, rgba ? 1 : 0)
        format.int(3, width); format.int(4, height)
        if let handle { format.message(6) { $0.int(1, 1); $0.string(2, handle) } }
        return format.data
    }

    static func parseImage(_ data: Data) throws -> Frame {
        var width = 0, height = 0, rotation = 0, sequence: UInt64 = 0, stamp: UInt64 = 0, pixels = Data()
        for (field, value) in try ProtoReader.fields(data) {
            switch field {
            case 1:
                for (f, v) in try ProtoReader.fields(value.data) {
                    switch f {
                    case 2: for (rf, rv) in try ProtoReader.fields(v.data) where rf == 1 { rotation = rv.int }
                    case 3: width = v.int
                    case 4: height = v.int
                    default: break
                    }
                }
            case 2: if width == 0 { width = value.int }
            case 3: if height == 0 { height = value.int }
            case 4: pixels = value.data
            case 5: sequence = value.uint64
            case 6: stamp = value.uint64
            default: break
            }
        }
        return Frame(width: width, height: height, rotation: rotation, sequence: sequence, timestampUs: stamp, pixels: pixels)
    }

    /// One screenshot: PNG bytes, or RGBA pixels.
    public func screenshot(png: Bool) throws -> Frame {
        try Self.parseImage(call("getScreenshot", Self.imageFormat(rgba: !png, mmap: nil), timeout: 20))
    }

    public func screenshotRaw(handle: String?, width: Int = 0, height: Int = 0) throws -> Frame {
        try Self.parseImage(call("getScreenshot", Self.imageFormat(rgba: true, mmap: handle, width: width, height: height), timeout: 20))
    }

    /// Frames as the emulator draws them, written into the file at `handle` (a file:// URL) when given.
    public func streamScreen(mmap handle: String?, width: Int = 0, height: Int = 0, onFrame: @escaping @Sendable (Frame) -> Void, onEnd: @escaping @Sendable (Error?) -> Void) throws -> GRPCChannel.Call {
        try channel.serverStream(Self.service + "streamScreenshot", Self.imageFormat(rgba: true, mmap: handle, width: width, height: height), onMessage: { data in
            if let frame = try? Self.parseImage(data) { onFrame(frame) }
        }, onEnd: onEnd)
    }

    // MARK: Input

    /// One ordered stream of touches and keys. Sending is cheap; the emulator applies events in order.
    public func openInput(onEnd: @escaping @Sendable (Error?) -> Void) throws -> GRPCChannel.Call {
        try channel.clientStream(Self.service + "streamInputEvent", onEnd: onEnd)
    }

    /// A touch at (x, y) device pixels. Pressure 0 lifts the finger.
    public static func touchEvent(x: Int, y: Int, identifier: Int, pressure: Int) -> Data {
        var event = ProtoWriter()
        event.message(2) { touchEvent in
            touchEvent.message(1) { touch in
                touch.int(1, x); touch.int(2, y); touch.int(3, identifier); touch.int(4, pressure)
                if pressure > 0 { touch.int(5, 10) }
                // Never let the emulator lift a finger that is held still for a long time.
                touch.int(7, 1)
            }
        }
        return event.data
    }

    /// A key by USB HID usage (page 7), down, up, or both.
    public static func keyEvent(usage: UInt32, type: KeyEventType) -> Data {
        var event = ProtoWriter()
        event.message(1) { key in key.int(1, 0); key.int(2, type.rawValue); key.int(3, Int(0x0007_0000 | usage)) }
        return event.data
    }
    /// A named key, as the emulator understands it: "GoHome", "GoBack", "AppSwitch", "Power", "AudioVolumeUp".
    public static func keyEvent(named name: String, type: KeyEventType = .press) -> Data {
        var event = ProtoWriter()
        event.message(1) { key in key.int(2, type.rawValue); key.string(4, name) }
        return event.data
    }
    public enum KeyEventType: Int, Sendable { case down = 0, up = 1, press = 2 }

    // MARK: Device

    public func setClipboard(_ text: String) throws {
        var clip = ProtoWriter(); clip.string(1, text)
        _ = try call("setClipboard", clip.data)
    }

    public func setLocation(latitude: Double, longitude: Double) throws {
        var gps = ProtoWriter()
        gps.double(2, latitude); gps.double(3, longitude); gps.double(6, 10); gps.int(7, 12)
        _ = try call("setGps", gps.data)
    }
}

/// How the emulator knows us: the token from its discovery file, or, for an emulator that only takes
/// JWTs (started by Android Studio), a key of our own that we register in its jwks folder.
final class Credentials: @unchecked Sendable {
    private let token: String?
    private let jwks: String?
    private let lock = NSLock()
    private var key: P256.Signing.PrivateKey?
    private var keyFile: URL?
    private var cached: (value: String, expires: Date)?

    init(token: String?, jwks: String?) { self.token = token; self.jwks = jwks }

    func header() -> String? {
        if let token, !token.isEmpty { return "Bearer \(token)" }
        guard let jwks else { return nil }
        return lock.withLock {
            if let cached, cached.expires.timeIntervalSinceNow > 60 { return cached.value }
            guard let jwt = makeJWT(directory: jwks) else { return nil }
            cached = (jwt, Date().addingTimeInterval(3600))
            return cached!.value
        }
    }

    /// Takes our public key back out of the emulator's folder.
    func remove() { lock.withLock { if let keyFile { try? FileManager.default.removeItem(at: keyFile) } } }

    /// Caller holds `lock`.
    private func makeJWT(directory: String) -> String? {
        let kid = "simpane-\(getpid())"
        if key == nil {
            let fresh = P256.Signing.PrivateKey()
            let raw = fresh.publicKey.x963Representation   // 0x04 || x || y
            let jwk: [String: String] = ["kty": "EC", "crv": "P-256", "alg": "ES256", "use": "sig", "kid": kid,
                                         "x": Self.base64URL(raw.subdata(in: 1..<33)), "y": Self.base64URL(raw.subdata(in: 33..<65))]
            let file = URL(fileURLWithPath: directory).appendingPathComponent("\(kid).jwk")
            guard let data = try? JSONSerialization.data(withJSONObject: jwk, options: [.sortedKeys]), (try? data.write(to: file)) != nil else { return nil }
            key = fresh; keyFile = file
            // The emulator notices new keys by watching the folder.
            Thread.sleep(forTimeInterval: 0.3)
        }
        guard let key else { return nil }
        let now = Int(Date().timeIntervalSince1970)
        let header: [String: Any] = ["alg": "ES256", "kid": kid, "typ": "JWT"]
        let claims: [String: Any] = ["iss": "android-studio", "aud": ["/android.emulation.control.EmulatorController/getStatus"], "iat": now, "exp": now + 3600]
        guard let h = try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]),
              let c = try? JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys]) else { return nil }
        let signingInput = Self.base64URL(h) + "." + Self.base64URL(c)
        guard let signature = try? key.signature(for: Data(signingInput.utf8)) else { return nil }
        return "Bearer " + signingInput + "." + Self.base64URL(signature.rawRepresentation)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
