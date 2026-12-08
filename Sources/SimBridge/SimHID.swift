import Foundation
import CoreGraphics

/// Sends touches, keys and buttons straight to a booted simulator through the legacy Indigo
/// HID transport. Xcode 27 still ships it (checked with Xcode 27.2, CoreSimulator 1174.21).
///
/// Based on serve-sim's HIDInjector.swift (Apache-2.0, © Evan Bacon), which in turn follows idb.
public final class SimHID: @unchecked Sendable {
    public enum Button: Sendable {
        case lock, siri, softwareKeyboard
        /// The first argument of IndigoHIDMessageForButton.
        var source: Int32 { switch self { case .lock: 0x1; case .siri: 0x400002; case .softwareKeyboard: 0x3f0 } }
    }

    // IndigoHIDMessageForMouseNSEvent(CGPoint*, CGPoint*, target, NSEventType, NSSize, edge).
    // On arm64 the two CGFloats of NSSize travel in d0/d1, independent of the integer registers.
    private typealias MouseFunction = @convention(c) (UnsafePointer<CGPoint>, UnsafePointer<CGPoint>?, UInt32, Int32, CGFloat, CGFloat, UInt32) -> UnsafeMutableRawPointer?
    private typealias ButtonFunction = @convention(c) (Int32, Int32, Int32) -> UnsafeMutableRawPointer?
    private typealias KeyboardFunction = @convention(c) (UInt32, UInt32) -> UnsafeMutableRawPointer?
    private typealias SendFunction = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer, ObjCBool, AnyObject?, AnyObject?) -> Void

    private static let sendSelector = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
    private static let buttonTarget: Int32 = 0x33
    /// The digitizer that touches go to. 0x32 is the screen of every single-screen device; the
    /// iPhone Duo has one per panel (see `DuoPanel.touchTarget`).
    public static let defaultTouchTarget: UInt32 = 0x32
    private var target = SimHID.defaultTouchTarget
    public var touchTarget: UInt32 {
        get { lock.withLock { target } }
        set { lock.withLock { target = newValue } }
    }

    public let udid: String
    private let lock = NSLock()
    private let completionQueue = DispatchQueue(label: "simpane.hid")
    private var device: NSObject?
    private var client: NSObject?
    private var stale = true
    private var mouse: MouseFunction?, button: ButtonFunction?, keyboard: KeyboardFunction?

    public init(udid: String) throws {
        self.udid = udid
        SimRuntime.load()
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let mousePointer = dlsym(handle, "IndigoHIDMessageForMouseNSEvent") else {
            throw SimBridgeError("This Xcode's SimulatorKit has no IndigoHIDMessageForMouseNSEvent; simpane cannot send touches")
        }
        mouse = unsafeBitCast(mousePointer, to: MouseFunction.self)
        button = dlsym(handle, "IndigoHIDMessageForButton").map { unsafeBitCast($0, to: ButtonFunction.self) }
        keyboard = dlsym(handle, "IndigoHIDMessageForKeyboardArbitrary").map { unsafeBitCast($0, to: KeyboardFunction.self) }
        guard NSClassFromString("_TtC12SimulatorKit24SimDeviceLegacyHIDClient") != nil else {
            throw SimBridgeError("This Xcode's SimulatorKit has no SimDeviceLegacyHIDClient; simpane cannot send input")
        }
    }

    /// The client belongs to one boot of the simulator. Call this when it boots again.
    public func reconnect() { lock.withLock { stale = true } }

    /// `x` and `y` are 0...1 across the screen. A move is a "down" at a new position.
    @discardableResult
    public func touch(down: Bool, x: Double, y: Double, edge: UInt32 = 0) -> Bool {
        guard let mouse else { return false }
        var point = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
        // NSSize(1, 1) makes the point a ratio of the screen, as Simulator.app does.
        return send(mouse(&point, nil, touchTarget, down ? 1 : 2, 1.0, 1.0, edge))
    }

    /// A USB HID keyboard usage (page 7).
    @discardableResult
    public func key(usage: UInt32, down: Bool) -> Bool {
        guard let keyboard else { return false }
        return send(keyboard(usage, down ? 1 : 2))
    }

    @discardableResult
    public func press(_ which: Button, down: Bool) -> Bool {
        guard let button else { return false }
        return send(button(which.source, down ? 1 : 2, Self.buttonTarget))
    }

    /// The hardware Home button as Indigo sends it. Xcode 26 and later drop this silently on
    /// Face ID devices; `showHomeScreen` is what works there.
    @discardableResult
    public func pressHomeButton(down: Bool) -> Bool {
        guard let button else { return false }
        return send(button(0x0, down ? 1 : 2, Self.buttonTarget))
    }

    /// Brings SpringBoard to the front, which is what the Home button does from inside an app.
    /// Blocks until CoreSimulator answers: call it off the input thread.
    @discardableResult
    public func showHomeScreen() -> Bool {
        guard let device = currentDevice() else { return false }
        let sel = NSSelectorFromString("launchApplicationWithID:options:pid:error:")
        guard device.responds(to: sel) else { return false }
        typealias Launch = @convention(c) (AnyObject, Selector, NSString, NSDictionary, UnsafeMutablePointer<pid_t>, AutoreleasingUnsafeMutablePointer<NSError?>?) -> ObjCBool
        var pid: pid_t = 0
        return unsafeBitCast(device.method(for: sel), to: Launch.self)(device, sel, "com.apple.springboard", [:], &pid, nil).boolValue
    }

    // MARK: Transport

    private func currentDevice() -> NSObject? {
        lock.lock(); defer { lock.unlock() }
        if device == nil { device = SimRuntime.device(udid: udid) }
        return device
    }

    /// Caller holds `lock`.
    private func makeClient() -> NSObject? {
        if device == nil { device = SimRuntime.device(udid: udid) }
        guard let device else { return nil }
        guard (device.value(forKey: "state") as? NSNumber)?.intValue == SimRuntime.bootedState else { return nil }
        guard let hidClass: AnyClass = NSClassFromString("_TtC12SimulatorKit24SimDeviceLegacyHIDClient") else { return nil }
        let sel = NSSelectorFromString("initWithDevice:error:")
        typealias Initializer = @convention(c) (AnyObject, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>) -> AnyObject?
        guard let imp = class_getMethodImplementation(hidClass, sel) else { return nil }
        var error: NSError?
        return unsafeBitCast(imp, to: Initializer.self)(hidClass.alloc(), sel, device, &error) as? NSObject
    }

    /// Hands an Indigo message to the simulator. The client frees the message.
    private func send(_ message: UnsafeMutableRawPointer?) -> Bool {
        guard let message else { return false }
        lock.lock(); defer { lock.unlock() }
        if stale || client == nil { client = makeClient(); stale = client == nil }
        guard let client, let imp = class_getMethodImplementation(object_getClass(client), Self.sendSelector) else { free(message); return false }
        // A dead Mach port (the simulator rebooted) is reported here, after the fact; the next send rebuilds the client.
        let completion: @convention(block) (NSError?) -> Void = { [weak self] error in
            guard let self, error != nil else { return }
            self.lock.withLock { self.stale = true }
        }
        unsafeBitCast(imp, to: SendFunction.self)(client, Self.sendSelector, message, ObjCBool(true), completionQueue, completion as AnyObject)
        return true
    }
}
