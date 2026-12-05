import Carbon.HIToolbox
import Foundation
import SimpaneCore

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

enum Shell {
    /// Runs a command to completion and returns its standard output. Throws with its standard error on failure.
    @discardableResult
    static func run(_ executable: String, _ arguments: [String], input: Data? = nil, timeout: Double = 30) throws -> String {
        let process = Process(), output = Pipe(), errors = Pipe(), stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output; process.standardError = errors
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        try process.run()
        if let input {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message.isEmpty ? "\(URL(fileURLWithPath: executable).lastPathComponent) \(arguments.first ?? "") failed (\(process.terminationStatus))" : message)
        }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func simctl(_ arguments: [String], input: Data? = nil, timeout: Double = 30) throws -> String {
        try run("/usr/bin/xcrun", ["simctl"] + arguments, input: input, timeout: timeout)
    }
}

/// What simpane remembers between runs: each simulator's frame colour, and the last one viewed.
struct Config: Codable {
    var frames: [String: String] = [:]
    var lastDevice: String?
    /// Wheel and trackpad scroll speed, as chosen in the Tools panel.
    var scrollGain: Double?
    /// The side bar folded to its handle.
    var sidebarHidden: Bool?

    /// `$SIMPANE_CONFIG` names another file, so tests leave the real one alone.
    private static var url: URL {
        if let path = ProcessInfo.processInfo.environment["SIMPANE_CONFIG"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/simpane/config.json")
    }
    static func load() -> Config {
        (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: url))) ?? Config()
    }
    func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: Self.url, options: .atomic)
    }
}

/// Where screenshots and recordings go: the Desktop, or the current directory without one.
func outputURL(device: String, kind: String, ext: String) -> URL {
    let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    let folder = FileManager.default.fileExists(atPath: desktop.path) ? desktop : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    let safe = device.replacingOccurrences(of: "/", with: "-")
    return folder.appendingPathComponent("simpane \(safe) \(kind) \(formatter.string(from: Date())).\(ext)")
}

/// This process's CPU time in seconds and its memory footprint in bytes.
func processUsage() -> (cpu: Double, memory: UInt64) {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return (cpu, result == KERN_SUCCESS ? info.phys_footprint : 0)
}

/// The Mac's physical keyboard decides which key positions the simulator expects for symbols.
func macKeyboardLayout() -> KeyboardLayout {
    KBGetLayoutType(Int16(LMGetKbdType())) == kKeyboardJIS ? .jis : .us
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ new: Value) { lock.withLock { value = new } }
    func update<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
}
