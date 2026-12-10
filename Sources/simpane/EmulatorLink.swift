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
