import Foundation
import SimpaneCore

/// Runs a log stream (`log stream` in a simulator, `adb logcat` for an emulator) and keeps its most recent lines for the logs panel.
/// Adapted from terminal-phone's PhoneLogTail (MIT, © 2026 Govijr).
final class LogTail: @unchecked Sendable {
    typealias Line = LogLine
    private let lock = NSLock()
    private let process = Process()
    private var partial = Data()
    private var stored: [Line] = []
    private var ended: String?
    static let capacity = 500
    /// Called on a background queue when lines arrive.
    var onLines: (@Sendable () -> Void)?

    private let parseLine: @Sendable (String) -> Line?

    /// Runs `executable` and keeps the lines `parse` makes of its output (nil drops a line).
    init(executable: String, arguments: [String], parse: @escaping @Sendable (String) -> Line?) throws {
        parseLine = parse
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe; process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.receive(data)
        }
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.lock.withLock { if self.ended == nil { self.ended = "Log stream ended (status \(process.terminationStatus))" } }
            self.onLines?()
        }
        try process.run()
    }

    /// The newest lines, oldest first, and why the stream ended, if it did.
    var snapshot: (lines: [Line], ended: String?) { lock.withLock { (stored, ended) } }

    func stop() {
        lock.withLock { ended = ended ?? "" }
        if process.isRunning { process.terminate() }
    }

    private func receive(_ data: Data) {
        lock.withLock {
            partial.append(data)
            while let newline = partial.firstIndex(of: 10) {
                let line = String(decoding: partial[partial.startIndex..<newline], as: UTF8.self)
                partial.removeSubrange(partial.startIndex...newline)
                if let parsed = parseLine(line) { stored.append(parsed) }
            }
            if stored.count > Self.capacity { stored.removeFirst(stored.count - Self.capacity) }
        }
        onLines?()
    }
}
