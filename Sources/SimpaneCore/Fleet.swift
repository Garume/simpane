import Foundation

/// An agent session that SimFleet has on a device: one that claimed it, drove it lately, or runs a lane on it.
public struct FleetAgent: Equatable, Sendable {
    /// "claude" or "codex", as SimFleet names them.
    public let kind: String
    /// The session's title, or what its claim says.
    public let title: String
    /// How SimFleet knows: "claim", "touch" (it drove the device lately) or "lane-worktree".
    public let via: String

    public init(kind: String, title: String, via: String) { self.kind = kind; self.title = title; self.via = via }

    public var kindName: String { kind == "claude" ? "Claude" : kind == "codex" ? "Codex" : kind.capitalized }
    public var label: String { "\(kindName) · \(title)" + (via == "claim" ? " (claim)" : "") }

    /// The agents on each device in SimFleet's `/api/v1/status`, keyed by simulator UDID (upper case) or AVD
    /// name. Claims come first: they hold the device, where a touch only says who drove it last.
    public static func byDevice(_ status: [String: Any]) -> [String: [FleetAgent]] {
        var result: [String: [FleetAgent]] = [:]
        func agents(_ device: [String: Any]) -> [FleetAgent] {
            let list = (device["agents"] as? [[String: Any]] ?? []).compactMap { entry -> FleetAgent? in
                guard let kind = entry["kind"] as? String else { return nil }
                let title = [entry["title"], entry["note"], entry["sessionId"]].compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }.first ?? kind
                return FleetAgent(kind: kind, title: title, via: entry["via"] as? String ?? "")
            }
            return list.enumerated().sorted { ($0.element.via == "claim" ? 0 : 1, $0.offset) < ($1.element.via == "claim" ? 0 : 1, $1.offset) }.map(\.element)
        }
        for simulator in status["simulators"] as? [[String: Any]] ?? [] {
            if let udid = simulator["udid"] as? String { result[udid.uppercased()] = agents(simulator) }
        }
        for emulator in status["emulators"] as? [[String: Any]] ?? [] {
            if let avd = emulator["avd"] as? String { result[avd] = agents(emulator) }
        }
        return result
    }
}
