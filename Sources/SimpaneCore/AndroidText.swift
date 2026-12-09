import Foundation

/// What simpane reads from and writes to `adb shell`.
public enum AndroidPackage {
    /// Whether `name` can be a package name, and so is safe to put in a shell command.
    public static func isName(_ name: String) -> Bool { name.range(of: "^[A-Za-z0-9_.]+$", options: .regularExpression) != nil }

    /// The runtime permissions an app asks for, from `dumpsys package <app>`.
    public static func runtimePermissions(inDump dump: String) -> [String] {
        var found: [String] = [], inRuntime = false
        for line in dump.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("runtime permissions:") { inRuntime = true; continue }
            if inRuntime {
                guard text.contains(": granted=") else { if !text.isEmpty, !text.hasPrefix("android.permission"), !text.contains(".permission.") { inRuntime = false }; continue }
                if let name = text.split(separator: ":").first { found.append(String(name)) }
            }
        }
        return Array(Set(found)).sorted()
    }
}

/// Android's text sizes (`settings system font_scale`), as Settings offers them.
public enum FontScale {
    public static let steps = [0.85, 1.0, 1.15, 1.3, 1.5, 1.8, 2.0]
    public static func describe(_ scale: Double) -> String { "\(Int((scale * 100).rounded()))%" }
    /// The next step up or down from `current`, staying at the ends.
    public static func next(after current: Double, larger: Bool) -> Double {
        larger ? steps.first { $0 > current + 0.001 } ?? steps.last! : steps.last { $0 < current - 0.001 } ?? steps.first!
    }
}

/// Keys for `adb shell input`: plain presses, or a combination held together.
public enum AndroidKeyCommand: Equatable, Sendable {
    case keys([Int]), combination([Int])

    /// Adds a command, joining a run of plain key presses into one.
    public static func append(_ command: AndroidKeyCommand, to list: inout [AndroidKeyCommand]) {
        if case .keys(let more) = command, case .keys(let earlier)? = list.last { list[list.count - 1] = .keys(earlier + more) }
        else { list.append(command) }
    }
    /// One shell line for the commands, run in order.
    public static func script(_ commands: [AndroidKeyCommand]) -> String {
        commands.map { command in
            switch command {
            case .keys(let codes): return "input keyevent " + codes.map(String.init).joined(separator: " ")
            case .combination(let codes): return "input keycombination " + codes.map(String.init).joined(separator: " ")
            }
        }.joined(separator: "; ")
    }
}

public enum ShellQuote {
    /// `value` as one shell word: bare when it is safe, otherwise in single quotes.
    public static func quote(_ value: String) -> String {
        value.range(of: "^[A-Za-z0-9_./:=@%+-]+$", options: .regularExpression) != nil ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public enum Elapsed {
    /// Minutes and seconds, as the recording timer shows them: `1:05`.
    public static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
}
