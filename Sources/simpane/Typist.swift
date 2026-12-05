import Foundation
import SimBridge
import SimpaneCore

/// Types into the simulator, in order, off the input thread.
///
/// ASCII goes in as key presses, as from a hardware keyboard: instant, and subject to the
/// simulator's own keyboard (with a Japanese keyboard selected there, "a" becomes "あ"; ⌃Space
/// switches it). Anything a key cannot type, such as Japanese committed by the Mac's input
/// method, and anything pasted into the terminal, goes in through the simulator's pasteboard and
/// ⌘V. That costs about 0.1 s and overwrites the simulator's pasteboard.
///
/// Paste is not used for ordinary typing because iOS adds spaces around pasted words: typing
/// "ab" then "XY" as two pastes gives "ab XY". `.paste` forces it anyway, for whole strings.
final class Typist: @unchecked Sendable {
    enum Mode: Equatable, Sendable { case paste, keys(KeyboardLayout) }
    private enum Item { case text(String), paste(String), key(UInt32), chord(UInt32, UInt32) }

    private let udid: String
    private let hid: SimHID
    private let mode: Mode
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "simpane.typing", qos: .userInteractive)
    private var items: [Item] = []
    private var draining = false
    /// Called on the typing queue when something could not be typed.
    var onError: (@Sendable (String) -> Void)?

    init(udid: String, hid: SimHID, mode: Mode) { self.udid = udid; self.hid = hid; self.mode = mode }

    func type(_ text: String) {
        guard !text.isEmpty else { return }
        add(.text(text))
    }
    /// Text that arrived as one paste: goes in as one paste.
    func paste(_ text: String) {
        guard !text.isEmpty else { return }
        add(.paste(text))
    }
    /// A key by HID usage, pressed and released.
    func key(_ usage: UInt32) { add(.key(usage)) }
    /// A key with a modifier held, such as ⌘R.
    func chord(_ modifier: UInt32, _ usage: UInt32) { add(.chord(modifier, usage)) }

    private func add(_ item: Item) {
        lock.lock()
        // Text typed while a paste is on its way joins the next paste.
        if case .text(let more) = item, case .text(let last)? = items.last { items[items.count - 1] = .text(last + more) }
        else { items.append(item) }
        let start = !draining
        draining = true
        lock.unlock()
        if start { queue.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard !items.isEmpty else { draining = false; lock.unlock(); return }
            let item = items.removeFirst()
            lock.unlock()
            switch item {
            case .key(let usage): press(usage)
            case .chord(let modifier, let usage): chord(modifier: modifier, usage)
            case .paste(let text): paste(text: text)
            case .text(let text):
                if case .keys(let layout) = mode, text.allSatisfy({ HIDKeys.stroke(for: $0, layout: layout) != nil }) {
                    for character in text { stroke(HIDKeys.stroke(for: character, layout: layout)!) }
                } else { paste(text: text) }
            }
        }
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    private func press(_ usage: UInt32) {
        hid.key(usage: usage, down: true); pause(0.008); hid.key(usage: usage, down: false); pause(0.008)
    }
    private func chord(modifier: UInt32, _ usage: UInt32) {
        hid.key(usage: modifier, down: true); pause(0.015)
        hid.key(usage: usage, down: true); pause(0.015)
        hid.key(usage: usage, down: false); pause(0.015)
        hid.key(usage: modifier, down: false); pause(0.015)
    }
    private func stroke(_ stroke: KeyStroke) {
        if stroke.shift { chord(modifier: HIDKeys.leftShift, stroke.usage) } else { press(stroke.usage) }
    }
    private func paste(text: String) {
        do { try Shell.simctl(["pbcopy", udid], input: Data(text.utf8), timeout: 10) }
        catch { onError?("Paste failed: \(error)"); return }
        chord(modifier: HIDKeys.leftCommand, HIDKeys.v)
        // The simulator reads the pasteboard a moment after ⌘V. Overwriting it sooner would paste the next text twice.
        pause(0.12)
    }
}
