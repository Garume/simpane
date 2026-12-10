import Foundation

/// One line of the logs panel: a time, a level letter, and the message.
public struct LogLine: Equatable, Sendable {
    public let time: String
    public let level: Character?
    public let text: String
    public init(time: String, level: Character?, text: String) { self.time = time; self.level = level; self.text = text }

    /// `log stream --style compact` lines look like `2026-11-05 01:03:10.659 I  Hello[99037:58e128] message`.
    @Sendable public static func parseAppleLog(_ raw: String) -> LogLine? {
        let line = raw.replacingOccurrences(of: "\u{1b}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\t", with: "  ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("getpwuid_r"), !line.hasPrefix("Filtering the log data"), !line.hasPrefix("Timestamp ") else { return nil }
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        if parts.count == 4, parts[0].range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil,
           parts[1].range(of: "^\\d{2}:\\d{2}:\\d{2}", options: .regularExpression) != nil, parts[2].count <= 2 {
            return LogLine(time: String(parts[1].prefix(12)), level: parts[2].first, text: String(parts[3]).trimmingCharacters(in: .whitespaces))
        }
        return LogLine(time: "", level: nil, text: line)
    }

    /// `logcat -v threadtime`: `12-07 13:40:01.123  1234  1250 I Tag     : message`.
    @Sendable public static func parseLogcat(_ raw: String) -> LogLine? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("--------- beginning of") else { return nil }
        let parts = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        if parts.count == 6, parts[0].range(of: "^\\d{2}-\\d{2}$", options: .regularExpression) != nil, parts[4].count == 1 {
            return LogLine(time: String(parts[1].prefix(12)), level: parts[4].first, text: String(parts[5]).trimmingCharacters(in: .whitespaces))
        }
        return LogLine(time: "", level: nil, text: line)
    }
}
