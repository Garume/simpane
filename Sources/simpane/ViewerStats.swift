import Foundation
import SimpaneCore

extension Viewer {
    // MARK: Stats

    func logStats() {
        let m = metrics.snapshot(), usage = processUsage(), counters = source?.snapshotCounters()
        var line = ""
        if !loggedTerminal, let v = viewport {
            loggedTerminal = true
            line = "\(ISO8601DateFormatter().string(from: Date())) terminal \(columns)x\(rows) cells of \(v.cellWidth)x\(v.cellHeight) px (\(cell == nil ? "from the window size" : "reported")), pixel mouse \(pixelMouse), phone drawn \(v.screenRect.width)x\(v.screenRect.height) px at \(String(format: "%.2f", v.scale / (device.scale > 0 ? device.scale : 3))) of native, max \(Int(options.maxFPS)) fps\n"
        }
        line += String(format: "%@ fps=%.0f notified=%d changed=%d drawn=%d folded=%d torn=%d ackTimeouts=%d change→command=[%@] convert=[%@] reply=[%@] input→touch=[%@] touch→change=[%@] cpu=%.1f%% mem=%.0fMB\n",
                          ISO8601DateFormatter().string(from: Date()), fps, counters?.notified ?? 0, m.changed, m.drawn, m.coalesced, m.torn, m.ackTimeouts,
                          m.changeToCommand.summary, m.convert.summary, m.ack.summary, m.inputToTouch.summary, m.touchToChange.summary, cpuPercent, Double(usage.memory) / 1_048_576)
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/simpane")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(device.configKey.replacingOccurrences(of: ":", with: "-")).log")
        if let handle = try? FileHandle(forWritingTo: url) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
        else { try? Data(line.utf8).write(to: url) }
        sampleUsage()
    }
    /// Updates `cpuPercent` from the CPU time used since the last sample.
    func sampleUsage() {
        let usage = processUsage(), now = uptime()
        if usageSample.at > 0, now > usageSample.at { cpuPercent = (usage.cpu - usageSample.cpu) / (now - usageSample.at) * 100 }
        usageSample = (usage.cpu, now)
    }
}
