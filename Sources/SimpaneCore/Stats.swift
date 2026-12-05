import Foundation

/// The most recent samples of one timing, for a median and a 99th percentile.
public struct Samples: Sendable {
    private var values: [Double] = []
    private var next = 0
    private let capacity: Int
    public private(set) var count = 0
    public init(capacity: Int = 2048) { self.capacity = capacity; values.reserveCapacity(capacity) }

    public mutating func add(_ value: Double) {
        if values.count < capacity { values.append(value) } else { values[next] = value }
        next = (next + 1) % capacity; count += 1
    }
    public var isEmpty: Bool { values.isEmpty }
    /// `p` in 0...1. Nearest-rank on the kept samples.
    public func percentile(_ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[Swift.min(sorted.count - 1, Swift.max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1))]
    }
    public var median: Double? { percentile(0.5) }
    public var maximum: Double? { values.max() }
    public mutating func reset() { values.removeAll(keepingCapacity: true); next = 0; count = 0 }

    /// "4.1 / 7.9 ms" (median / 99th percentile), or "–" with no samples. Samples are seconds.
    public var summary: String {
        guard let median, let p99 = percentile(0.99) else { return "–" }
        return String(format: "%.1f / %.1f ms", median * 1000, p99 * 1000)
    }
}

/// Everything simpane measures about itself. One instance, guarded by its owner's lock.
public struct Metrics: Sendable {
    /// Screen changes the simulator reported.
    public var changed = 0
    /// Frames sent to the terminal, and changes that were folded into a later frame.
    public var drawn = 0, coalesced = 0
    /// Frames re-read because the simulator redrew while we were reading.
    public var torn = 0
    public var ackTimeouts = 0
    /// Screen change noticed → draw command written.
    public var changeToCommand = Samples()
    /// Just the scale, colour conversion and copy into shared memory.
    public var convert = Samples()
    /// Draw command written → terminal's reply read.
    public var ack = Samples()
    /// Mouse bytes read → touch handed to the simulator.
    public var inputToTouch = Samples()
    /// Touch handed to the simulator → next screen change.
    public var touchToChange = Samples()
    public init() {}
}
