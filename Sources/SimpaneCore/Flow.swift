import Foundation

/// Lets at most one frame be on its way to the terminal. The terminal's reply opens the gate
/// again; so does `timeout`, because a reply can be lost (the pane closed, the image was refused).
///
/// The reply means the terminal has read the image, not that it has drawn it. This only keeps
/// frames from piling up in the terminal's input.
public struct AckGate: Sendable {
    public var timeout = 0.1
    private var sentAt: Double?
    public private(set) var timeouts = 0
    public init() {}

    public func canSend(now: Double) -> Bool {
        guard let sentAt else { return true }
        return now - sentAt >= timeout
    }
    /// When the gate opens by itself, or nil when it is already open.
    public var opensAt: Double? { sentAt.map { $0 + timeout } }

    public mutating func sent(now: Double) {
        // Sending while a reply is still owed only counts as a lost reply once the wait is over;
        // a layout change may draw sooner.
        if let sentAt, now - sentAt >= timeout { timeouts += 1 }
        sentAt = now
    }
    /// Returns how long the reply took, in seconds, or nil when nothing was waiting.
    public mutating func acknowledged(now: Double) -> Double? {
        guard let start = sentAt else { return nil }
        sentAt = nil
        return now - start
    }
}
