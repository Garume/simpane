import Foundation

/// A simulator's screen recording made by Apple's `simctl io recordVideo`. simpane only starts and stops it.
final class IOSRecording: ScreenRecording {
    let started = Date()
    let movie: URL
    private let process = Process()

    init(udid: String, movie: URL, options: [String] = []) throws {
        self.movie = movie
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "io", udid, "recordVideo", "--codec=h264", "--force"] + options + [movie.path]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Asks simctl to finish the file (it does so on SIGINT) and waits for it. Blocks for up to `timeout` seconds.
    @discardableResult
    func stop(timeout: Double) -> Bool {
        guard process.isRunning else { return FileManager.default.fileExists(atPath: movie.path) }
        process.interrupt()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); return false }
        return FileManager.default.fileExists(atPath: movie.path)
    }
}
