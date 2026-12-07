import CShim
import CoreGraphics
import Foundation
import SimBridge
import SimpaneCore

/// Serialises everything written to the terminal: the render thread and the UI thread both write.
final class TerminalWriter: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private let descriptor: Int32
    init(descriptor: Int32 = 1) { self.descriptor = descriptor }

    /// Keeps other threads' writes out until `body` returns, so a synchronized update is not split by one.
    func exclusively<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    func write(_ string: String) {
        guard !string.isEmpty else { return }
        var bytes = Array(string.utf8)
        lock.lock(); defer { lock.unlock() }
        bytes.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 { offset += written }
                else if errno != EINTR && errno != EAGAIN { return }
            }
        }
    }
}

/// Metrics shared between threads.
final class MetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var metrics = Metrics()
    func update(_ body: (inout Metrics) -> Void) { lock.lock(); body(&metrics); lock.unlock() }
    func snapshot() -> Metrics { lock.withLock { metrics } }
}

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
        writer.write(Self.delete(Self.bodyID) + Self.delete(Self.screenID) + Self.delete(Self.veilID))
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
        let descriptor = sp_shm_create(name, size)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard let memory = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0), memory != MAP_FAILED else { sp_shm_unlink(name); return nil }
        return (name, memory)
    }

    private static func delete(_ id: Int) -> String { "\u{1b}_Ga=d,d=I,i=\(id),q=2\u{1b}\\" }
    private static func transmit(name: String, width: Int, height: Int, id: Int, z: Int, quiet: Bool, at place: (column: Int, row: Int, offsetX: Int, offsetY: Int)) -> String {
        let offset = (place.offsetX > 0 ? ",X=\(place.offsetX)" : "") + (place.offsetY > 0 ? ",Y=\(place.offsetY)" : "")
        return "\u{1b}[\(place.row);\(place.column)H\u{1b}_Ga=T,f=32,t=s,s=\(width),v=\(height),S=\(width * height * 4),i=\(id),p=1\(offset),C=1,z=\(z)\(quiet ? ",q=2" : "");" +
            Data(name.utf8).base64EncodedString() + "\u{1b}\\"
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
            if layoutChanged { writer.write(Self.delete(Self.bodyID) + Self.delete(Self.screenID) + Self.delete(Self.veilID)) }
            return false
        }
        var output = "", sentNames: [String] = [], sentScreen = false
        if layoutChanged, let body = makeSharedMemory(viewport.canvasWidth * viewport.canvasHeight * 4) {
            BodyArtist.draw(viewport, into: body.memory)
            munmap(body.memory, viewport.canvasWidth * viewport.canvasHeight * 4)
            output += Self.transmit(name: body.name, width: viewport.canvasWidth, height: viewport.canvasHeight, id: Self.bodyID, z: Self.bodyZ, quiet: true,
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
                    output += Self.transmit(name: screen.name, width: visible.width, height: visible.height, id: Self.screenID, z: Self.screenZ, quiet: false,
                                            at: viewport.placement(x: visible.x, y: visible.y))
                    sentNames.append(screen.name); sentScreen = true
                    frameSize = (frame.width, frame.height)
                } catch {
                    sp_shm_unlink(screen.name)
                }
            }
        }
        if !sentScreen, layoutChanged { output += Self.delete(Self.screenID) }
        if layoutChanged {
            if veil, let made = makeVeil(viewport) { output += made.command; sentNames.append(made.name) }
            else { output += Self.delete(Self.veilID) }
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
        guard on, let viewport, let made = makeVeil(viewport) else { writer.write(Self.delete(Self.veilID)); return }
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
        let command = Self.transmit(name: veil.name, width: visible.width, height: visible.height, id: Self.veilID, z: Self.veilZ, quiet: true,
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

/// Draws the phone's metal body, bezel and side buttons, with a black screen.
/// Adapted from terminal-phone's PhoneRenderer.compose (MIT, © 2026 Govijr).
enum BodyArtist {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func draw(_ v: Viewport, into memory: UnsafeMutableRawPointer) {
        guard let context = CGContext(data: memory, width: v.canvasWidth, height: v.canvasHeight, bitsPerComponent: 8, bytesPerRow: v.canvasWidth * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
        let f = v.frame, s = v.scale, height = Double(v.canvasHeight)
        context.clear(CGRect(x: 0, y: 0, width: v.canvasWidth, height: v.canvasHeight))
        // Device points (top-left origin) to canvas pixels (bottom-left origin).
        func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
            CGRect(x: v.originX + x * s, y: height - (v.originY + (y + h) * s), width: w * s, height: h * s)
        }
        func rounded(_ r: CGRect, _ radius: Double) -> CGPath {
            let radius = min(radius * s, r.width / 2, r.height / 2)
            return CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let rim = DeviceFrame.rim, finish = f.finish
        // Side buttons. iPhone: action, volume up, volume down on the left; side button on the right. Pixel: power, then volume, on the right.
        context.setFillColor(color(finish.buttons))
        for b in f.buttons { context.addPath(rounded(rect(b.x, b.y, b.width, b.height), 1.5)) }
        context.fillPath()
        // The metal band: a diagonal sheen, then a polished edge highlight. The black bezel sits on top.
        let outline = f.body
        let body = rect(outline.x, outline.y, outline.width, outline.height)
        context.saveGState()
        context.addPath(rounded(body, f.screenRadius + f.inset)); context.clip()
        let sheen = [mix(finish.band, 0xffffff, 0.22), finish.band, mix(finish.band, 0x000000, 0.12), mix(finish.band, 0xffffff, 0.08), mix(finish.band, 0x000000, 0.22)]
        if let gradient = CGGradient(colorsSpace: space, colors: sheen.map { color($0) } as CFArray, locations: [0, 0.35, 0.6, 0.78, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
        }
        context.restoreGState()
        context.addPath(rounded(body.insetBy(dx: 0.6 * s, dy: 0.6 * s), f.screenRadius + f.inset - 0.6))
        context.setStrokeColor(color(finish.highlight, 0.7)); context.setLineWidth(max(1, 0.8 * s)); context.strokePath()
        // The bezel is black right through, so the screen image's rounded corners blend into it.
        context.addPath(rounded(body.insetBy(dx: rim * s, dy: rim * s), f.screenRadius + DeviceFrame.bezel))
        context.setFillColor(color(0x050506)); context.fillPath()
        context.addPath(rounded(rect(f.screenX, f.screenY, f.screenWidth, f.screenHeight), f.screenRadius))
        context.setFillColor(color(0x000000)); context.fillPath()
        context.flush()
    }

    private static func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
    }
    private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let value = Double((a >> shift) & 255) * (1 - t) + Double((b >> shift) & 255) * t
            return UInt32(value.rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}
