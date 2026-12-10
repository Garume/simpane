import Foundation
import SimBridge
import SimpaneCore

struct ViewOptions {
    var readOnly = false
    var focus = false
    var frame: FrameFinish?
    var maxFPS = 60.0
    var stats = false
    var app: String?
    var typing = Typist.Mode.keys(macKeyboardLayout())
    /// Nil: use the speed saved from the Tools panel, or the default.
    var scrollGain: Double?
    var convertColor = true
}

/// When the last touch was sent, so the next screen change can be timed against it.
final class TouchClock: @unchecked Sendable {
    private let lock = NSLock()
    private var sentAt: Double?
    func mark(_ now: Double) { lock.withLock { sentAt = now } }
    func take() -> Double? { lock.withLock { defer { sentAt = nil }; return sentAt } }
}

/// The interactive viewer. All of its state belongs to the main thread, which sleeps in `poll`
/// until the terminal sends something or another thread posts work.

/// Lets a busy thread wake the UI once instead of once per event. The UI lowers it when it has caught up.
final class FrameFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    /// True when this call raised it.
    func raise() -> Bool { lock.withLock { if raised { return false }; raised = true; return true } }
    func lower() { lock.withLock { raised = false } }
}
