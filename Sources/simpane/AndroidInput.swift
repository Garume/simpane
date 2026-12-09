import EmuBridge
import Foundation
import SimpaneCore

/// Keys for a device with no hardware keyboard, where the emulator drops them: sent with `adb shell input`.
///
/// Each adb call takes a few hundred milliseconds, so keys that arrive meanwhile wait and go together in the next call,
/// in order. Modifiers are held here and sent as key combinations.
final class ShellKeys: @unchecked Sendable {
    typealias Command = AndroidKeyCommand
    private let link: EmulatorLink
    private let queue = DispatchQueue(label: "simpane.android.keys", qos: .userInteractive)
    private let lock = NSLock()
    private let idle = NSCondition()
    // Guarded by `lock`.
    private var pending: [Command] = []
    private var running = false
    private var held = Set<UInt32>()

    init(link: EmulatorLink) { self.link = link }

    func key(usage: UInt32, down: Bool) -> Bool {
        if HIDKeys.isModifier(usage) { lock.withLock { if down { held.insert(usage) } else { held.remove(usage) } }; return true }
        guard down else { return true }
        guard let code = HIDKeys.androidKeyCode(usage) else { return false }
        let modifiers = lock.withLock { held.sorted() }
        // Ctrl+V: Android's own Paste key works in every text field, keyboard or not.
        if modifiers == [HIDKeys.leftControl], usage == HIDKeys.v { send(.keys([279])); return true }
        send(modifiers.isEmpty ? .keys([code]) : .combination(modifiers.compactMap(HIDKeys.androidKeyCode) + [code]))
        return true
    }
    func send(_ command: Command) {
        let start: Bool = lock.withLock {
            Command.append(command, to: &pending)
            guard !running else { return false }
            running = true
            return true
        }
        if start { queue.async { self.drainLoop() } }
    }
    private func drainLoop() {
        while true {
            let batch: [Command] = lock.withLock {
                let taken = pending; pending = []
                if taken.isEmpty { running = false }
                return taken
            }
            if batch.isEmpty { idle.lock(); idle.broadcast(); idle.unlock(); return }
            if let serial = try? link.serial() { _ = try? ADB.shell(serial, Command.script(batch), timeout: 10) }
        }
    }
    /// Waits until every key sent so far has been delivered (before the clipboard changes under a pending paste).
    func flush(timeout: Double = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        idle.lock(); defer { idle.unlock() }
        while lock.withLock({ running }), Date() < deadline { _ = idle.wait(until: min(deadline, Date().addingTimeInterval(0.05))) }
    }
}

/// Touches and keys over one ordered gRPC input stream, reopened when it breaks.
/// On a device without a hardware keyboard, keys go through `ShellKeys` instead.
final class AndroidInput: DeviceInput, @unchecked Sendable {
    private let link: EmulatorLink
    private let portrait: (width: Int, height: Int)
    private let lock = NSLock()
    private var call: GRPCChannel.Call?
    private var streams = 0
    private let keysLock = NSLock()
    private var _shellKeys: ShellKeys?
    private var shellKeys: ShellKeys? { keysLock.withLock { _shellKeys } }
    /// Where the screen's rotation comes from; set by the viewer.
    weak var screen: AndroidScreen?

    init(link: EmulatorLink, portrait: (Int, Int), keyboard: Bool) {
        self.link = link; self.portrait = portrait
        _shellKeys = keyboard ? nil : ShellKeys(link: link)
    }
    /// True when keys go through adb, because the device has no hardware keyboard.
    var keysThroughShell: Bool { shellKeys != nil }
    deinit { call?.finish() }

    var pasteModifier: UInt32 { HIDKeys.leftControl }
    /// Cancels outside the lock: cancelling reports the end at once, and that handler takes the lock too.
    func reconnect() {
        lock.withLock { () -> GRPCChannel.Call? in defer { call = nil }; return call }?.cancel()
        // The device may have come back with different hardware (its keyboard turned on or off).
        if let keyboard = EmulatorRuntime.emulator(avd: link.avd)?.hasKeyboard {
            keysLock.withLock { if keyboard { _shellKeys = nil } else if _shellKeys == nil { _shellKeys = ShellKeys(link: link) } }
        }
    }

    /// Sends one input event, opening the stream first if needed. One retry on a fresh stream.
    @discardableResult
    private func send(_ event: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        for _ in 0..<2 {
            if call == nil {
                guard let client = try? link.connect() else { return false }
                streams += 1
                let mine = streams
                // Ends can arrive from the connection's thread while we hold the lock: forget the call later, and only if it is still this one.
                call = try? client.openInput(onEnd: { [weak self] _ in
                    DispatchQueue.global().async { guard let self else { return }; self.lock.withLock { if self.streams == mine { self.call = nil } } }
                })
            }
            guard let call else { return false }
            do { try call.send(event); return true } catch { self.call = nil }
        }
        return false
    }

    /// The display's native size, read from the emulator when the AVD's config did not say.
    private var native: (width: Int, height: Int) {
        if portrait.width > 0, portrait.height > 0 { return portrait }
        guard let current = screen?.current else { return (1080, 2400) }
        // Frames are scaled down evenly; only the aspect matters for the mapping below, so any portrait size of it works.
        return current.rotation % 2 == 1 ? (current.height * 4, current.width * 4) : (current.width * 4, current.height * 4)
    }

    func touch(down: Bool, x: Double, y: Double, edge: UInt32) -> Bool {
        let point = AndroidTouch.nativePoint(x: x, y: y, rotation: screen?.current?.rotation ?? 0, native: native)
        return send(EmulatorClient.touchEvent(x: point.x, y: point.y, identifier: 1, pressure: down ? 512 : 0))
    }
    func key(usage: UInt32, down: Bool) -> Bool {
        if let shellKeys { return shellKeys.key(usage: usage, down: down) }
        return send(EmulatorClient.keyEvent(usage: usage, type: down ? .down : .up))
    }
    static let namedKeyCodes = ["GoHome": 3, "GoBack": 4, "AppSwitch": 187, "Power": 26]
    @discardableResult func key(named name: String) -> Bool {
        if let shellKeys, let code = Self.namedKeyCodes[name] { shellKeys.send(.keys([code])); return true }
        return send(EmulatorClient.keyEvent(named: name))
    }
    func setPasteboard(_ text: String) throws {
        shellKeys?.flush()
        try link.connect().setClipboard(text)
    }
}
