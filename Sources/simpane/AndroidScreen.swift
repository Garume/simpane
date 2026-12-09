import EmuBridge
import Foundation
import SimpaneCore

/// The emulator's screen, streamed over gRPC at the size it is drawn.
///
/// The emulator scales frames itself, so a phone drawn 600 pixels tall costs 600-pixel frames.
/// Frames are immutable once received, so reading one never tears.
final class AndroidScreen: ScreenFeed, @unchecked Sendable {
    struct Frame { let pixels: Data; let width: Int; let height: Int; let rotation: Int; let sequence: UInt64 }

    private let link: EmulatorLink
    private let portrait: (width: Int, height: Int)
    private let queue = DispatchQueue(label: "simpane.android.screen", qos: .userInteractive)
    private let lock = NSLock()
    // Guarded by `lock`.
    private var frame: Frame?
    private var counters = ScreenCounters()
    private var requested = (width: 0, height: 0)
    private var wanted = (width: 0, height: 0)
    // On `queue`.
    private var running = false, retryScheduled = false, connected = false
    /// Failed attempts since the last connection: an emulator that is off is looked for less often.
    private var failures = 0
    private var call: GRPCChannel.Call?
    private var generation = 0

    var onChange: (@Sendable () -> Void)?
    var onState: (@Sendable (String?) -> Void)?

    init(link: EmulatorLink, portrait: (Int, Int)) { self.link = link; self.portrait = portrait }

    func start() { queue.async { [self] in guard !running else { return }; running = true; connect() } }
    func stop() {
        queue.sync { [self] in running = false; generation += 1; call?.cancel(); call = nil }
    }

    var hasFrame: Bool { lock.withLock { frame != nil } }
    /// The latest frame's rotation (0 portrait, 1 and 3 landscape, 2 upside down) and size.
    var current: (rotation: Int, width: Int, height: Int)? { lock.withLock { frame.map { ($0.rotation, $0.width, $0.height) } } }

    func withFrame<T>(_ body: (FrameAccess) throws -> T) rethrows -> T? {
        guard let frame = lock.withLock({ frame }), frame.width > 0, frame.height > 0 else { return nil }
        return try frame.pixels.withUnsafeBytes { raw -> T in
            let sequence = frame.sequence
            return try body(FrameAccess(base: raw.baseAddress!, width: frame.width, height: frame.height, bytesPerRow: frame.width * 4, layout: .rgba, stamp: { sequence }))
        }
    }
    func snapshotCounters() -> ScreenCounters { lock.withLock { counters } }

    /// Frames are requested a little larger than drawn would need only when zoomed; the emulator never sends more than its display.
    func setDisplaySize(width: Int, height: Int) {
        let size = (max(64, width), max(64, height))
        let changed: Bool = lock.withLock {
            guard size != wanted else { return false }
            wanted = size
            return true
        }
        guard changed else { return }
        // Resizing a pane sends many sizes in a row: restart the stream once it settles.
        queue.asyncAfter(deadline: .now() + 0.06) { [self] in
            guard running, lock.withLock({ wanted != requested }) else { return }
            restart()
        }
    }

    // MARK: Streaming (on `queue`)

    private func fail(_ reason: String) {
        connected = false
        failures += 1
        onState?(reason)
        guard running, !retryScheduled else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + (failures < 5 ? 1 : 2)) { [self] in
            retryScheduled = false
            if running, call == nil { connect() }
        }
    }

    private func restart() {
        generation += 1
        call?.cancel(); call = nil
        connect()
    }

    private func connect() {
        let client: EmulatorClient
        do { client = try link.connect() } catch { return fail("\(error)") }
        do {
            let status = try client.status(timeout: 3)
            guard status.booted else { return fail("Android is starting") }
        } catch { link.reset(); return fail("Waiting for the emulator") }
        let size = lock.withLock { () -> (width: Int, height: Int) in
            // Until the viewer says how large it draws, ask for a modest size.
            if wanted.width == 0 { wanted = (portrait.width > 0 ? portrait.width / 2 : 540, portrait.height > 0 ? portrait.height / 2 : 1200) }
            requested = wanted
            return wanted
        }
        // A landscape screen must fit the same box turned sideways.
        let box = max(size.width, size.height)
        let mine = generation
        do {
            call = try client.streamScreen(mmap: nil, width: box, height: box, onFrame: { [weak self] image in
                self?.received(image, generation: mine)
            }, onEnd: { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    guard mine == self.generation else { return }
                    self.call = nil
                    if (error as? GRPCError)?.code == 1 { return }
                    self.link.reset()
                    self.fail("Emulator stopped")
                }
            })
            // A restart for a new size is not news; coming back after a failure is.
            failures = 0
            if !connected { connected = true; onState?(nil) }
        } catch { link.reset(); fail("Waiting for the emulator") }
    }

    private func received(_ image: EmulatorClient.Frame, generation mine: Int) {
        var next: Frame
        if image.width == 0 || image.height == 0 || image.pixels.count < image.width * image.height * 4 {
            // The display is off: show it black, at the last shape.
            let last = lock.withLock { frame }
            let w = last?.width ?? 9, h = last?.height ?? 20
            next = Frame(pixels: Data(repeating: 0, count: 4 * 4), width: w > h ? 2 : 1, height: w > h ? 1 : 2, rotation: last?.rotation ?? 0, sequence: image.sequence)
            next = Frame(pixels: Data(repeating: 0, count: next.width * next.height * 4), width: next.width, height: next.height, rotation: next.rotation, sequence: image.sequence)
        } else {
            next = Frame(pixels: image.pixels, width: image.width, height: image.height, rotation: image.rotation, sequence: image.sequence)
        }
        let stale: Bool = lock.withLock {
            guard mine == generation else { return true }
            frame = next
            counters.notified += 1; counters.changed += 1
            return false
        }
        if !stale { onChange?() }
    }
}
