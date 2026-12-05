import Foundation

/// One touch event for the simulator. Coordinates are 0...1 across the screen.
public struct TouchOut: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case down, move, up }
    public let phase: Phase
    public let x: Double, y: Double
    /// 0 for an ordinary touch, 3 when the gesture began on the bottom edge (swipe to go home).
    public let edge: UInt32
    public init(_ phase: Phase, _ x: Double, _ y: Double, edge: UInt32 = 0) { self.phase = phase; self.x = x; self.y = y; self.edge = edge }
}

/// Owns the single simulated finger. Mouse presses become touches at once; wheel steps become one
/// continuous drag. Every method returns the touches to send now, in order. Time is passed in,
/// so this runs without a clock in tests.
///
/// ## Settling
///
/// iOS decides how hard to fling from the finger's last movements, and in the simulator it only
/// hears about the finger when it moves. A finger that stops and then lifts, even a second
/// later, is flung at the speed it had before it stopped: measured, a 320-pixel drag carried the
/// content 1,600 pixels. So whenever the finger comes to rest it is reported a few more times,
/// a fraction of a point either side of where it stopped. That tells iOS it is still, and a
/// lift after that leaves the content where it is.
public struct FingerController: Sendable {
    /// Moves are sent at most this often; the latest position waits, it is never dropped.
    public var moveInterval = 0.008
    /// A scroll drag lifts the finger this long after the last wheel step. Long enough that slow, steady
    /// scrolling stays one drag: every new touch loses about 10 points before iOS starts to follow it.
    /// The finger is settled well before this, so lifting late costs nothing.
    public var scrollIdle = 0.3
    /// A scroll drag that gets this close to a screen edge lifts and starts again at its anchor.
    public var scrollEdgeMargin = 0.08
    /// After touching down for a scroll, wait this long before the first move so iOS sees the touch.
    public var scrollSettle = 0.008
    /// A press with no events for this long is released: the release never reached us.
    public var holdTimeout = 30.0
    /// A press that starts below this line is a bottom-edge system gesture.
    public var bottomEdge = 0.965
    /// A dragged finger that has not moved for this long is settled (see above).
    public var restDelay = 0.05
    /// Settling: this many reports, this far apart, this far either side; the last is exactly at rest.
    public var settleSamples = 3
    public var settleInterval = 0.012
    public var settleDistance = 0.0006

    private enum State: Sendable { case idle, touching, scrolling }
    private var state = State.idle
    private var x = 0.5, y = 0.5, edge: UInt32 = 0
    private var pendingMove: (x: Double, y: Double)?
    private var lastSend = -Double.infinity, lastEvent = 0.0
    private var anchorX = 0.5, anchorY = 0.5
    private var pendingDX = 0.0, pendingDY = 0.0
    private var scrollReadyAt = 0.0, scrollLastInput = 0.0
    // Settling: whether the finger has moved since it was last settled, and how far along we are.
    private var unsettled = false, settleIndex = 0, nextSettleAt = 0.0, lastMotion = 0.0
    private var restX = 0.5, restY = 0.5

    public init() {}
    public var isDown: Bool { state != .idle }
    public var isTouching: Bool { state == .touching }

    public mutating func press(x px: Double, y py: Double, now: Double) -> [TouchOut] {
        var out = cancel()
        x = px; y = py; edge = py >= bottomEdge ? 3 : 0
        state = .touching; pendingMove = nil; lastSend = now; lastEvent = now
        unsettled = false; settleIndex = 0
        out.append(TouchOut(.down, x, y, edge: edge))
        return out
    }

    public mutating func drag(x px: Double, y py: Double, now: Double) -> [TouchOut] {
        guard state == .touching else { return [] }
        lastEvent = now
        guard now >= lastSend + moveInterval else { pendingMove = (px, py); return [] }
        return [move(to: px, py, now: now)]
    }

    public mutating func release(x px: Double, y py: Double, now: Double) -> [TouchOut] {
        guard state == .touching else { return [] }
        var out: [TouchOut] = []
        // A settled finger lifts where it is: one more move now would look like a tiny, very fast flick.
        let atRest = settleIndex > 0 && px == restX && py == restY
        // Otherwise the last position must reach the simulator before the finger lifts, or a flick loses its speed.
        if pendingMove != nil || (!atRest && (px != x || py != y)) { out.append(move(to: px, py, now: now)) }
        out.append(TouchOut(.up, x, y, edge: edge))
        state = .idle
        return out
    }

    /// `dx` and `dy` are how far the finger should travel, as fractions of the screen.
    /// `atX`/`atY` is where the pointer is, so the view under it scrolls.
    public mutating func scroll(dx: Double, dy: Double, atX: Double, atY: Double, now: Double) -> [TouchOut] {
        guard state != .touching else { return [] }
        var out: [TouchOut] = []
        if state == .idle {
            anchorX = clampToMargins(atX); anchorY = clampToMargins(atY)
            x = anchorX; y = anchorY; edge = 0
            pendingDX = 0; pendingDY = 0
            state = .scrolling; scrollReadyAt = now + scrollSettle
            unsettled = false; settleIndex = 0
            out.append(TouchOut(.down, x, y))
        }
        pendingDX += dx; pendingDY += dy; scrollLastInput = now
        out += tick(now: now)
        return out
    }

    /// Releases whatever is down. Call when focus is lost and on exit.
    public mutating func cancel() -> [TouchOut] {
        guard state != .idle else { return [] }
        state = .idle; pendingMove = nil; pendingDX = 0; pendingDY = 0; unsettled = false; settleIndex = 0
        return [TouchOut(.up, x, y, edge: edge)]
    }

    /// Sends what was held back. Call at `deadline()`.
    public mutating func tick(now: Double) -> [TouchOut] {
        switch state {
        case .idle: return []
        case .touching:
            if now >= lastEvent + holdTimeout { return cancel() }
            if let pending = pendingMove {
                return now >= lastSend + moveInterval ? [move(to: pending.x, pending.y, now: now)] : []
            }
            if unsettled, now >= settleDue { return [settle(now: now)] }
            return []
        case .scrolling:
            if pendingDX != 0 || pendingDY != 0 {
                guard now >= max(scrollReadyAt, lastSend + moveInterval) else { return [] }
                // Mid-settle the finger is a hair off its resting place; measure from where it rests.
                if settleIndex > 0 { x = restX; y = restY }
                let nextX = x + pendingDX, nextY = y + pendingDY
                let low = scrollEdgeMargin, high = 1 - scrollEdgeMargin
                if nextX < low || nextX > high || nextY < low || nextY > high {
                    // Out of room: lift, go back to the anchor and carry on from there.
                    let lifted = TouchOut(.up, x, y)
                    // A step bigger than the room there is can never fit; cap it so it does.
                    pendingDX = min(max(pendingDX, low - anchorX), high - anchorX)
                    pendingDY = min(max(pendingDY, low - anchorY), high - anchorY)
                    x = anchorX; y = anchorY; scrollReadyAt = now + scrollSettle
                    unsettled = false; settleIndex = 0
                    return [lifted, TouchOut(.down, x, y)]
                }
                pendingDX = 0; pendingDY = 0
                return [move(to: nextX, nextY, now: now)]
            }
            // The wheel has paused: settle the finger where it is. If nothing more comes, lift it.
            if unsettled {
                return now >= settleDue ? [settle(now: now)] : []
            }
            return now >= scrollLastInput + scrollIdle ? cancel() : []
        }
    }

    /// When `tick` next has something to do, or nil when nothing is pending.
    public func deadline() -> Double? {
        switch state {
        case .idle: return nil
        case .touching:
            let watchdog = lastEvent + holdTimeout
            if pendingMove != nil { return min(watchdog, lastSend + moveInterval) }
            if unsettled { return min(watchdog, settleDue) }
            return watchdog
        case .scrolling:
            if pendingDX != 0 || pendingDY != 0 { return max(scrollReadyAt, lastSend + moveInterval) }
            if unsettled { return settleDue }
            return scrollLastInput + scrollIdle
        }
    }

    private mutating func move(to px: Double, _ py: Double, now: Double) -> TouchOut {
        x = px; y = py; pendingMove = nil; lastSend = now
        unsettled = true; settleIndex = 0; lastMotion = now
        return TouchOut(.move, x, y, edge: edge)
    }

    /// When the next settling report is due.
    private var settleDue: Double { max(lastMotion + restDelay, settleIndex > 0 ? nextSettleAt : 0) }

    /// The next of the reports that tell iOS the finger has stopped.
    private mutating func settle(now: Double) -> TouchOut {
        if settleIndex == 0 { restX = x; restY = y }
        settleIndex += 1
        let last = settleIndex >= settleSamples
        let offset = last ? 0 : (settleIndex % 2 == 1 ? settleDistance : -settleDistance)
        x = restX + offset; y = restY + offset
        lastSend = now; nextSettleAt = now + settleInterval
        if last { unsettled = false }
        return TouchOut(.move, x, y, edge: edge)
    }

    private func clampToMargins(_ value: Double) -> Double {
        // Stay under the pointer, but leave a little room to travel on both sides.
        min(max(value, scrollEdgeMargin + 0.04), 1 - scrollEdgeMargin - 0.04)
    }
}
