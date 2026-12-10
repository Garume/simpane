import Foundation
import IOSurface

/// The simulator's screen, without copies and without polling.
///
/// SimulatorKit tells us when the screen changes; `onChange` then fires and the caller reads the
/// framebuffer IOSurface in place with `current()`. Nothing runs while the screen is still. When
/// the simulator shuts down, this waits and reconnects by itself once it is booted again.
///
/// Based on serve-sim's FrameCapture.swift (Apache-2.0, © Evan Bacon).
public final class ScreenSource: @unchecked Sendable {
    public struct Counters: Sendable {
        /// Frame callbacks received, and how many found new pixels (at once or on a re-check).
        public var notified = 0, changed = 0, rechecks = 0
    }

    private let udid: String
    private let queue = DispatchQueue(label: "simpane.capture", qos: .userInteractive)
    private let lock = NSLock()

    // Guarded by `lock`: read by the render thread.
    private var surface: IOSurface?
    private var counters = Counters()

    // Only touched on `queue`.
    private var device: NSObject?
    private var descriptors: [NSObject] = []
    private var callbackIDs: [ObjectIdentifier: UUID] = [:]
    private var notificationID: UInt?
    private var lastStamp: (id: IOSurfaceID, seed: UInt32)?
    private var resolvedAt = DispatchTime(uptimeNanoseconds: 0)
    private var recheckGeneration: UInt64 = 0
    private var expected: (width: Int, height: Int)?
    /// A display to show over the native one, for a device with more than one (the iPhone Duo).
    private var preferred: (width: Int, height: Int)?
    private var running = false, connected = false, retryScheduled = false
    /// Failed attempts since the last connection. A shut down simulator is retried less often:
    /// its boot arrives as a device notification anyway.
    private var failures = 0

    /// New pixels are available. Called on the capture queue; do no work here, just wake the reader.
    public var onChange: (@Sendable () -> Void)?
    /// Connected (nil) or not, with the reason. Called on the capture queue.
    public var onState: (@Sendable (String?) -> Void)?

    public init(udid: String) { self.udid = udid }

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            connect()
        }
    }

    public func stop() {
        queue.sync { [self] in
            running = false
            disconnect()
            if let id = notificationID, let device {
                let sel = NSSelectorFromString("unregisterNotificationHandler:error:")
                if device.responds(to: sel) {
                    typealias Unregister = @convention(c) (AnyObject, Selector, UInt, AutoreleasingUnsafeMutablePointer<NSError?>?) -> ObjCBool
                    _ = unsafeBitCast(device.method(for: sel), to: Unregister.self)(device, sel, id, nil)
                }
            }
            notificationID = nil
        }
    }

    /// Shows the display of this size (either way round) when it is live, over the device's
    /// native one. The iPhone Duo has two: the cover screen and the larger inner one.
    public func prefer(width: Int, height: Int) {
        queue.async { [self] in
            preferred = (width, height)
            guard connected else { return }
            resolveSurface()
            lastStamp = nil
            noteIfChanged()
        }
    }

    /// The framebuffer as it is right now. The surface is recycled in place by the simulator:
    /// read it at once, under `IOSurfaceLock`, and compare `IOSurfaceGetSeed` before and after.
    public func current() -> IOSurface? { lock.withLock { surface } }
    public func snapshotCounters() -> Counters { lock.withLock { counters } }

    // MARK: Connecting

    private func fail(_ reason: String) {
        disconnect()
        failures += 1
        onState?(reason)
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard running, !retryScheduled else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + (failures < 5 ? 1 : 3)) { [self] in
            retryScheduled = false
            if running, !connected { connect() }
        }
    }

    private func connect() {
        SimRuntime.load()
        guard let device = SimRuntime.device(udid: udid) else { return fail("Simulator \(udid) not found") }
        if self.device !== device { self.device = device; notificationID = nil }
        watchDeviceState(device)
        let state = device.value(forKey: "stateString") as? String ?? "unknown"
        guard state == "Booted" else { return fail("Simulator is \(state.lowercased())") }
        let info = SimRuntime.info(device)
        expected = info.pixelWidth > 0 ? (info.pixelWidth, info.pixelHeight) : nil

        guard let io = device.perform(NSSelectorFromString("io"))?.takeUnretainedValue() as? NSObject else { return fail("Simulator has no IO client") }
        // Ports are created lazily.
        if io.responds(to: NSSelectorFromString("updateIOPorts")) { io.perform(NSSelectorFromString("updateIOPorts")) }
        guard let ports = io.value(forKey: "deviceIOPorts") as? [NSObject] else { return fail("Simulator has no IO ports") }
        let identifier = NSSelectorFromString("portIdentifier"), descriptor = NSSelectorFromString("descriptor")
        let surfaceSelector = NSSelectorFromString("framebufferSurface")
        let register = #selector(FramebufferDescriptor.registerScreenCallbacks(uuid:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:))
        var found: [NSObject] = []
        for port in ports {
            guard port.responds(to: identifier), let name = port.perform(identifier)?.takeUnretainedValue(),
                  "\(name)" == "com.apple.framebuffer.display", port.responds(to: descriptor),
                  let desc = port.perform(descriptor)?.takeUnretainedValue() as? NSObject,
                  desc.responds(to: surfaceSelector) else { continue }
            found.append(desc)
        }
        guard !found.isEmpty else { return fail("Simulator has no display yet") }
        guard found.allSatisfy({ $0.responds(to: register) }) else {
            return fail("This Xcode's SimulatorKit has no registerScreenCallbacks; simpane cannot read the screen")
        }
        descriptors = found
        // Registering is also what makes SimulatorKit attach the display and fill in the surface.
        for desc in found {
            let id = UUID()
            callbackIDs[ObjectIdentifier(desc)] = id
            let frame: @convention(block) () -> Void = { [weak self] in self?.frameCallback() }
            let surfaces: @convention(block) () -> Void = { [weak self] in self?.surfacesChanged() }
            let properties: @convention(block) () -> Void = {}
            (desc as AnyObject).registerScreenCallbacks(uuid: id, callbackQueue: queue, frameCallback: frame,
                                                        surfacesChangedCallback: surfaces, propertiesChangedCallback: properties)
        }
        resolveSurface()
        guard current() != nil else { return fail("Waiting for the simulator's screen") }
        connected = true; failures = 0
        onState?(nil)
        onChange?()
    }

    private func disconnect() {
        let unregister = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
        for desc in descriptors {
            if let id = callbackIDs[ObjectIdentifier(desc)], desc.responds(to: unregister) { desc.perform(unregister, with: id) }
        }
        descriptors = []; callbackIDs = [:]; lastStamp = nil; connected = false
        lock.withLock { surface = nil }
    }

    /// A shutdown arrives as a device notification, so nothing has to poll while connected.
    private func watchDeviceState(_ device: NSObject) {
        guard notificationID == nil else { return }
        let sel = NSSelectorFromString("registerNotificationHandlerOnQueue:handler:")
        guard device.responds(to: sel) else { return }
        let handler: @convention(block) (NSDictionary?) -> Void = { [weak self] info in
            guard let self, self.running, info?["notification"] as? String == "device_state",
                  let state = (info?["new_state"] as? NSNumber)?.intValue else { return }
            if state != SimRuntime.bootedState, self.connected { self.fail("Simulator shut down") }
            else if state == SimRuntime.bootedState, !self.connected { self.connect() }
        }
        typealias Register = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> UInt
        notificationID = unsafeBitCast(device.method(for: sel), to: Register.self)(device, sel, queue, handler as AnyObject)
    }

    /// Picks the preferred display, else the one that matches the device's native size, else the largest live one.
    /// Each `framebufferSurface` read is an XPC round trip, so the result is cached.
    private func resolveSurface() {
        let selector = NSSelectorFromString("framebufferSurface")
        var best: IOSurface?, bestScore = -1
        for desc in descriptors {
            guard let object = desc.perform(selector)?.takeUnretainedValue() else { continue }
            let candidate = unsafeBitCast(object, to: IOSurface.self)
            let w = IOSurfaceGetWidth(candidate), h = IOSurfaceGetHeight(candidate)
            guard w > 0, h > 0 else { continue }
            func matches(_ size: (width: Int, height: Int)?) -> Bool {
                size.map { ($0.width == w && $0.height == h) || ($0.width == h && $0.height == w) } ?? false
            }
            // The preferred display wins, then a native-size one; among the rest, the largest.
            let score = matches(preferred) ? Int.max : matches(expected) ? Int.max - 1 : w * h
            if score > bestScore { best = candidate; bestScore = score }
        }
        resolvedAt = .now()
        lock.withLock { surface = best }
    }

    // MARK: Callbacks (on `queue`)

    private func surfacesChanged() {
        guard connected else { return }
        resolveSurface()
        lastStamp = nil
        noteIfChanged()
    }

    private func frameCallback() {
        guard connected else { return }
        lock.withLock { counters.notified += 1 }
        // A safety net for a display that became live without a surfacesChanged callback.
        if DispatchTime.now().uptimeNanoseconds - resolvedAt.uptimeNanoseconds > 1_000_000_000 { resolveSurface() }
        recheckGeneration &+= 1
        if !noteIfChanged() { scheduleRecheck(generation: recheckGeneration, attempt: 0) }
    }

    /// The callback can arrive before the surface's seed moves (about 13 % of the time in
    /// serve-sim's measurements, 1–16 ms early). Without this the last frame of an animation
    /// would stay stale on screen.
    private static let recheckDelaysMs = [1, 1, 2, 4, 8, 16]
    private func scheduleRecheck(generation: UInt64, attempt: Int) {
        guard attempt < Self.recheckDelaysMs.count else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.recheckDelaysMs[attempt])) { [self] in
            guard connected, recheckGeneration == generation else { return }
            lock.withLock { counters.rechecks += 1 }
            if !noteIfChanged() { scheduleRecheck(generation: generation, attempt: attempt + 1) }
        }
    }

    @discardableResult
    private func noteIfChanged() -> Bool {
        guard let surface = current() else { return false }
        let stamp = (IOSurfaceGetID(surface), IOSurfaceGetSeed(surface))
        if let last = lastStamp, last == stamp { return false }
        lastStamp = stamp
        lock.withLock { counters.changed += 1 }
        onChange?()
        return true
    }
}

@objc private protocol FramebufferDescriptor {
    @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
    func registerScreenCallbacks(uuid: UUID, callbackQueue: DispatchQueue,
                                 frameCallback: @convention(block) @escaping () -> Void,
                                 surfacesChangedCallback: @convention(block) @escaping () -> Void,
                                 propertiesChangedCallback: @convention(block) @escaping () -> Void)
}
