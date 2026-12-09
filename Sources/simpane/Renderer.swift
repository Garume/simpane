import CShim
import CoreGraphics
import Foundation
import SimBridge
import SimpaneCore

/// Draws the phone in the terminal with the kitty graphics protocol, over shared memory.
///
/// Two images: the body (id 1), redrawn only when the layout changes, and the screen (id 2),
/// redrawn when the simulator says its pixels changed. While the device is away a third, a dark veil
/// (id 7), keeps its last frame visible but dimmed. One thread; it sleeps unless there is
/// something to draw and the terminal has taken the previous frame.
final class Renderer: @unchecked Sendable {
    static let bodyID = 1, screenID = 2, veilID = 7
    /// Below cell backgrounds, so panels and menus cover the phone and plain text stays readable on it.
    private static let bodyZ = -1_073_741_828, screenZ = -1_073_741_827, veilZ = -1_073_741_826
    /// How dark the veil is, out of 255.
    private static let veilAlpha = 170

    private let writer: TerminalWriter
    private let source: ScreenFeed
    private let metrics: MetricsBox
    private let condition = NSCondition()
    private let converter = FrameConverter()
    private var thread: Thread?

    // Guarded by `condition`.
    private var running = false, finished = false
    private var viewport: Viewport?
    private var layoutDirty = false, screenDirty = false
    private var veiled = false, veilDirty = false
    private var changeNoticedAt: Double?
    /// A frame read while the simulator was redrawing may be half old; if nothing newer arrives by this time, read again.
    private var settleAt: Double?
    private var gate = AckGate()
    private var nextAllowed = 0.0
    private var minimumInterval = 1.0 / 60
    private var outstanding: [(name: String, sentAt: Double)] = []
    private var sequence = 0
    private var frames = 0

    /// Called on the render thread after each frame, to let the UI update its frame counter.
    var onFrame: (@Sendable () -> Void)?
    /// Called on the render thread with each drawn frame's size, so the UI can notice a turned screen.
    var onFrameSize: (@Sendable (Int, Int) -> Void)?

    init(writer: TerminalWriter, source: ScreenFeed, metrics: MetricsBox) {
        self.writer = writer; self.source = source; self.metrics = metrics
    }

    var maxFPS: Double {
        get { condition.withLock { 1 / minimumInterval } }
        set { condition.withLock { minimumInterval = 1 / min(120, max(1, newValue)) } }
    }
    var convertsColor: Bool {
        get { converter.convertsColor }
        set { converter.convertsColor = newValue }
    }
    var framesDrawn: Int { condition.withLock { frames } }

    func start() {
        condition.lock(); running = true; condition.unlock()
        let thread = Thread { [self] in loop() }
        thread.name = "simpane.render"; thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    /// Removes the images and frees any shared memory the terminal has not picked up.
    func stop() {
        condition.lock()
        running = false
        condition.broadcast()
        while !finished && thread != nil { condition.wait() }
        let names = outstanding.map(\.name); outstanding = []
        condition.unlock()
        writer.write(KittyGraphics.delete(id: Self.bodyID) + KittyGraphics.delete(id: Self.screenID) + KittyGraphics.delete(id: Self.veilID))
        for name in names { sp_shm_unlink(name) }
    }

    /// Where to draw, or nil to draw nothing. Any change redraws the body and the screen.
    func setViewport(_ next: Viewport?) {
        condition.lock()
        if next != viewport { viewport = next; layoutDirty = true; condition.signal() }
        condition.unlock()
    }
    /// Redraw everything: the terminal cleared the screen.
    func invalidate() {
        condition.lock(); layoutDirty = true; condition.signal(); condition.unlock()
    }
    /// The simulator has new pixels. Called on the capture queue.
    func noteChange() {
        let now = uptime()
        condition.lock()
        if screenDirty { metrics.update { $0.coalesced += 1 } } else { changeNoticedAt = now }
        screenDirty = true
        condition.signal()
        condition.unlock()
    }
    /// Dims the screen while the device is away. Its last frame stays where it was, under the veil.
    func setVeiled(_ on: Bool) {
        condition.lock()
        if on != veiled { veiled = on; veilDirty = true; condition.signal() }
        condition.unlock()
    }
    /// The terminal answered a graphics command.
    func acknowledged(id: Int, at now: Double) {
        guard id == Self.screenID else { return }
        condition.lock()
        if let elapsed = gate.acknowledged(now: now) { metrics.update { $0.ack.add(elapsed) } }
        condition.signal()
        condition.unlock()
    }

    // MARK: Render thread

    private func loop() {
        // Without a work interval the system keeps this thread, which works for a millisecond or two per frame,
        // on a slow core at low clock speed, where converting a frame takes about 6 ms instead of under 2.
        interval = sp_interval_create("simpane.render")
        if let interval, sp_interval_join(interval) != 0 { self.interval = nil }
        mach_timebase_info(&timebase)
        condition.lock()
        while running {
            let now = uptime()
            reapSharedMemory(now: now)
            if let settle = settleAt, now >= settle { settleAt = nil; screenDirty = true }
            let wantsScreen = (screenDirty || layoutDirty) && viewport != nil
            let maySend = gate.canSend(now: now) && now >= nextAllowed
            // The veil on its own: no reply is asked for, so it does not wait for the terminal.
            if veilDirty, !layoutDirty {
                let view = viewport, on = veiled
                veilDirty = false
                condition.unlock()
                drawVeil(view, on: on)
                condition.lock()
                continue
            }
            if layoutDirty || (wantsScreen && maySend) {
                let layout = layoutDirty, view = viewport, noticed = changeNoticedAt, veil = veiled
                layoutDirty = false; screenDirty = false; changeNoticedAt = nil; settleAt = nil; veilDirty = false
                condition.unlock()
                let sent = draw(view, layoutChanged: layout, veil: veil, noticedAt: noticed)
                condition.lock()
                if sent {
                    frames += 1
                    // Paced from the start of the draw: a simulator at 60 frames a second is then never made to wait.
                    nextAllowed = now + minimumInterval * 0.9
                }
                continue
            }
            if wantsScreen {
                // Waiting for the terminal's reply or for the frame interval.
                let wake = max(nextAllowed, gate.opensAt ?? 0)
                condition.wait(until: Date(timeIntervalSinceNow: max(0.0005, wake - now)))
            } else if let settle = settleAt {
                condition.wait(until: Date(timeIntervalSinceNow: max(0.0005, settle - now)))
            } else if let oldest = outstanding.first {
                condition.wait(until: Date(timeIntervalSinceNow: max(0.05, oldest.sentAt + 2 - now)))
            } else {
                condition.wait()
            }
        }
        finished = true
        condition.broadcast()
        condition.unlock()
        if let interval { sp_interval_leave(interval) }
    }

    /// Shared memory the terminal never picked up would outlive us. Caller holds `condition`.
    private func reapSharedMemory(now: Double) {
        while let first = outstanding.first, now - first.sentAt > 2 {
            sp_shm_unlink(first.name)
            outstanding.removeFirst()
        }
    }

    /// A new shared memory object of `size` bytes, mapped for writing.
    private func makeSharedMemory(_ size: Int) -> (name: String, memory: UnsafeMutableRawPointer)? {
        condition.lock(); sequence = (sequence + 1) % 1_000_000; let number = sequence; condition.unlock()
        // macOS limits names to 31 characters.
        let name = "/simpane.\(getpid()).\(number)"
        return SharedMemory.create(name: name, size: size).map { (name, $0) }
    }


    private var interval: UnsafeMutableRawPointer?
    private var timebase = mach_timebase_info_data_t()

    /// Returns true when a screen frame went out (and a reply is expected).
    private func draw(_ viewport: Viewport?, layoutChanged: Bool, veil: Bool, noticedAt: Double?) -> Bool {
        if let interval {
            // "This has to be finished within 3 ms."
            let now = mach_absolute_time()
            _ = sp_interval_start(interval, now, now + UInt64(0.003 * 1e9 * Double(timebase.denom) / Double(max(1, timebase.numer))))
        }
        defer { if let interval { _ = sp_interval_finish(interval) } }
        guard let viewport else {
            if layoutChanged { writer.write(KittyGraphics.delete(id: Self.bodyID) + KittyGraphics.delete(id: Self.screenID) + KittyGraphics.delete(id: Self.veilID)) }
            return false
        }
        var output = "", sentNames: [String] = [], sentScreen = false
        if layoutChanged, let body = makeSharedMemory(viewport.canvasWidth * viewport.canvasHeight * 4) {
            BodyArtist.draw(viewport, into: body.memory)
            munmap(body.memory, viewport.canvasWidth * viewport.canvasHeight * 4)
            output += KittyGraphics.transmit(name: body.name, width: viewport.canvasWidth, height: viewport.canvasHeight, id: Self.bodyID, z: Self.bodyZ, quiet: true,
                                    at: (viewport.column, viewport.row, 0, 0))
            sentNames.append(body.name)
        }

        let visible = viewport.visibleScreenRect
        var convertStarted = 0.0, convertEnded = 0.0, torn = false, frameSize: (width: Int, height: Int)?
        if !visible.isEmpty {
            source.withFrame { frame in
                let from = viewport.sourceRect(nativeWidth: frame.width, nativeHeight: frame.height)
                let size = visible.width * visible.height * 4
                guard !from.isEmpty, let screen = makeSharedMemory(size) else { return }
                defer { munmap(screen.memory, size) }
                convertStarted = uptime()
                let stamp = frame.stamp()
                do {
                    try converter.convert(frame, source: from, into: screen.memory, width: visible.width, height: visible.height)
                    // The simulator redrew while we were reading: this frame may mix two.
                    torn = frame.stamp() != stamp
                    FrameConverter.roundCorners(screen.memory, visible: visible, screen: viewport.screenRect, coverage: corners(for: viewport))
                    convertEnded = uptime()
                    output += KittyGraphics.transmit(name: screen.name, width: visible.width, height: visible.height, id: Self.screenID, z: Self.screenZ, quiet: false,
                                            at: viewport.placement(x: visible.x, y: visible.y))
                    sentNames.append(screen.name); sentScreen = true
                    frameSize = (frame.width, frame.height)
                } catch {
                    sp_shm_unlink(screen.name)
                }
            }
        }
        if !sentScreen, layoutChanged { output += KittyGraphics.delete(id: Self.screenID) }
        if layoutChanged {
            if veil, let made = makeVeil(viewport) { output += made.command; sentNames.append(made.name) }
            else { output += KittyGraphics.delete(id: Self.veilID) }
        }
        guard !output.isEmpty else { return false }
        // Synchronized output: the terminal shows the body and the screen together, never one without the other.
        writer.write("\u{1b}[?2026h" + output + "\u{1b}[?2026l")
        let written = uptime()

        condition.lock()
        for name in sentNames { outstanding.append((name, written)) }
        if sentScreen { gate.sent(now: written) }
        // Usually the next frame is already on its way and replaces this one. Reading again at once would take its turn.
        if torn, !screenDirty { settleAt = written + 0.025 }
        let timeouts = gate.timeouts
        condition.unlock()
        if sentScreen {
            metrics.update {
                $0.drawn += 1; $0.ackTimeouts = timeouts
                if torn { $0.torn += 1 }
                $0.convert.add(convertEnded - convertStarted)
                if let noticedAt { $0.changeToCommand.add(written - noticedAt) }
            }
            onFrame?()
            if let frameSize { onFrameSize?(frameSize.width, frameSize.height) }
        }
        return sentScreen
    }

    /// Shows or takes away the veil, outside a screen frame.
    private func drawVeil(_ viewport: Viewport?, on: Bool) {
        guard on, let viewport, let made = makeVeil(viewport) else { writer.write(KittyGraphics.delete(id: Self.veilID)); return }
        writer.write(made.command)
        condition.lock(); outstanding.append((made.name, uptime())); condition.unlock()
    }

    /// A dark, see-through image the shape of the screen, rounded corners included.
    private func makeVeil(_ viewport: Viewport) -> (command: String, name: String)? {
        let visible = viewport.visibleScreenRect, count = visible.width * visible.height
        guard !visible.isEmpty, let veil = makeSharedMemory(count * 4) else { return nil }
        defer { munmap(veil.memory, count * 4) }
        // RGBA black, opaque; the corners cut, then all of it made see-through.
        veil.memory.assumingMemoryBound(to: UInt32.self).initialize(repeating: 0xFF00_0000, count: count)
        FrameConverter.roundCorners(veil.memory, visible: visible, screen: viewport.screenRect, coverage: corners(for: viewport))
        let bytes = veil.memory.assumingMemoryBound(to: UInt8.self)
        for index in stride(from: 3, to: count * 4, by: 4) { bytes[index] = UInt8(Int(bytes[index]) * Self.veilAlpha / 255) }
        let command = KittyGraphics.transmit(name: veil.name, width: visible.width, height: visible.height, id: Self.veilID, z: Self.veilZ, quiet: true,
                                    at: viewport.placement(x: visible.x, y: visible.y))
        return (command, veil.name)
    }

    private var cornerCache: (radius: Double, coverage: (size: Int, values: [UInt8]))?
    private func corners(for viewport: Viewport) -> (size: Int, values: [UInt8]) {
        let radius = viewport.screenRadiusPixels
        if let cornerCache, cornerCache.radius == radius { return cornerCache.coverage }
        let coverage = cornerCoverage(radius: radius)
        cornerCache = (radius, coverage)
        return coverage
    }
}
