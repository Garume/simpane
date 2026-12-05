import XCTest
@testable import SimpaneCore

final class TerminalInputTests: XCTestCase {
    func feed(_ string: String) -> [TerminalEvent] { var input = TerminalInput(); return input.feed(Array(string.utf8)) }

    func testTextAndKeys() {
        XCTAssertEqual(feed("ab"), [.text("ab")])
        XCTAssertEqual(feed("a\r\u{7f}\t"), [.text("a"), .key("return"), .key("backspace"), .key("tab")])
        XCTAssertEqual(feed("\u{1b}[A\u{1b}[B\u{1b}[3~"), [.key("up"), .key("down"), .key("delete")])
        XCTAssertEqual(feed("\u{10}\u{02}"), [.key("ctrl+p"), .key("ctrl+b")])
        XCTAssertEqual(feed("\u{1d}"), [.quit])
        XCTAssertEqual(feed("日本語"), [.text("日本語")])
    }
    func testMouseInPixelsCanBeNegative() {
        XCTAssertEqual(feed("\u{1b}[<0;120;-4M"), [.mouse(button: 0, x: 120, y: -4, released: false)])
        XCTAssertEqual(feed("\u{1b}[<32;7;9M\u{1b}[<0;7;9m"), [.mouse(button: 32, x: 7, y: 9, released: false), .mouse(button: 0, x: 7, y: 9, released: true)])
        XCTAssertEqual(feed("\u{1b}[<65;1;1M"), [.mouse(button: 65, x: 1, y: 1, released: false)])
    }
    func testReplies() {
        XCTAssertEqual(feed("\u{1b}_Gi=2,p=1;OK\u{1b}\\"), [.graphics(id: 2, placement: 1, message: "OK")])
        XCTAssertEqual(feed("\u{1b}_Gi=2;ENOENT:gone\u{1b}\\"), [.graphics(id: 2, placement: 0, message: "ENOENT:gone")])
        XCTAssertEqual(feed("\u{1b}[6;38;18t"), [.cellPixels(width: 18, height: 38)])
        XCTAssertEqual(feed("\u{1b}[?1016;1$y\u{1b}[?62;22c"), [.mode(1016, 1), .deviceAttributes])
        XCTAssertEqual(feed("\u{1b}]11;rgb:1a1a/1b1b/2626\u{1b}\\"), [.background(0x1a1b26)])
        XCTAssertEqual(feed("\u{1b}[I\u{1b}[O"), [.focus(true), .focus(false)])
    }
    func testSequencesSplitAcrossReads() {
        var input = TerminalInput()
        XCTAssertEqual(input.feed(Array("a\u{1b}[<0;1".utf8)), [.text("a")])
        XCTAssertTrue(input.hasPending)
        XCTAssertEqual(input.feed(Array("0;20M".utf8)), [.mouse(button: 0, x: 10, y: 20, released: false)])
        // A multi-byte character cut in half.
        let bytes = Array("語".utf8)
        XCTAssertEqual(input.feed(Array(bytes[0..<2])), [])
        XCTAssertEqual(input.feed(Array(bytes[2...])), [.text("語")])
    }
    func testLoneEscapeWaitsThenIsEscape() {
        var input = TerminalInput()
        XCTAssertEqual(input.feed([0x1b]), [])
        XCTAssertEqual(input.feed([], flushEscape: true), [.key("escape")])
        XCTAssertFalse(input.hasPending)
    }
    func testBracketedPasteArrivesWhole() {
        XCTAssertEqual(feed("\u{1b}[200~line 1\rline 2\u{1b}[201~x"), [.paste("line 1\rline 2"), .text("x")])
        var input = TerminalInput()
        XCTAssertEqual(input.feed(Array("\u{1b}[200~half".utf8)), [])
        XCTAssertEqual(input.feed(Array(" done\u{1b}[201~".utf8)), [.paste("half done")])
    }
}

final class ViewportTests: XCTestCase {
    let frame = DeviceFrame(screenWidth: 402, screenHeight: 874)

    func testFitsAndCentres() {
        let v = Viewport(frame: frame, column: 1, row: 4, columns: 60, rows: 44, cellWidth: 18, cellHeight: 38)
        XCTAssertLessThanOrEqual(v.canvasWidth, 60 * 18)
        XCTAssertLessThanOrEqual(v.canvasHeight, 44 * 38)
        XCTAssertFalse(v.overflowsX || v.overflowsY)
        XCTAssertEqual(v.visibleScreenRect, v.screenRect)
        // The screen keeps the device's proportions to within a pixel.
        let s = v.screenRect
        XCTAssertEqual(Double(s.width) / Double(s.height), 402.0 / 874.0, accuracy: 0.002)
        XCTAssertEqual(v.sourceRect(nativeWidth: 1206, nativeHeight: 2622), PixelRect(x: 0, y: 0, width: 1206, height: 2622))
    }
    func testPixelMapsToScreenAndBack() {
        let v = Viewport(frame: frame, column: 1, row: 4, columns: 60, rows: 44, cellWidth: 18, cellHeight: 38)
        let s = v.screenRect
        // Grid pixel of the screen's centre: canvas origin is at cell (column, row).
        let gx = (v.column - 1) * 18 + s.x + s.width / 2, gy = (v.row - 1) * 38 + s.y + s.height / 2
        let centre = v.normalized(pixelX: gx, pixelY: gy)!
        XCTAssertEqual(centre.x, 0.5, accuracy: 0.002); XCTAssertEqual(centre.y, 0.5, accuracy: 0.001)
        XCTAssertNil(v.normalized(pixelX: 0, pixelY: 0))
        let clamped = v.normalized(pixelX: -50, pixelY: 100_000, clamp: true)!
        XCTAssertEqual(clamped.x, 0); XCTAssertEqual(clamped.y, 1)
    }
    func testPlacementSplitsIntoCellAndOffset() {
        let v = Viewport(frame: frame, column: 3, row: 4, columns: 60, rows: 44, cellWidth: 18, cellHeight: 38)
        let place = v.placement(x: 40, y: 80)
        XCTAssertEqual(place.column, v.column + 2); XCTAssertEqual(place.offsetX, 4)
        XCTAssertEqual(place.row, v.row + 2); XCTAssertEqual(place.offsetY, 4)
    }
    func testZoomCropsToTheCanvas() {
        let v = Viewport(frame: frame, column: 1, row: 1, columns: 40, rows: 30, cellWidth: 18, cellHeight: 38, zoom: 2, pan: (0.5, 0))
        XCTAssertTrue(v.overflowsY)
        let visible = v.visibleScreenRect
        XCTAssertLessThanOrEqual(visible.y + visible.height, v.canvasHeight)
        let source = v.sourceRect(nativeWidth: 1206, nativeHeight: 2622)
        XCTAssertLessThan(source.height, 2622)
        XCTAssertEqual(source.y, 0)
        XCTAssertGreaterThan(v.panStep().y, 0)
    }
    func testCornerCoverage() {
        let corner = cornerCoverage(radius: 20)
        XCTAssertEqual(corner.size, 20)
        XCTAssertEqual(corner.values[0], 0)                       // the very corner is outside
        XCTAssertEqual(corner.values[19 * 20 + 19], 255)          // towards the centre is inside
        XCTAssertEqual(cornerCoverage(radius: 0).size, 0)
    }
}

final class FingerTests: XCTestCase {
    func testPressDragReleaseAreSentAtOnce() {
        var finger = FingerController()
        XCTAssertEqual(finger.press(x: 0.5, y: 0.5, now: 0), [TouchOut(.down, 0.5, 0.5)])
        XCTAssertEqual(finger.drag(x: 0.5, y: 0.4, now: 0.010), [TouchOut(.move, 0.5, 0.4)])
        XCTAssertEqual(finger.release(x: 0.5, y: 0.4, now: 0.020), [TouchOut(.up, 0.5, 0.4)])
        XCTAssertFalse(finger.isDown)
    }
    func testFastMovesAreHeldNotDropped() {
        var finger = FingerController()
        _ = finger.press(x: 0.5, y: 0.5, now: 0)
        XCTAssertEqual(finger.drag(x: 0.5, y: 0.45, now: 0.002), [])
        XCTAssertEqual(finger.drag(x: 0.5, y: 0.40, now: 0.004), [])
        XCTAssertEqual(finger.deadline(), 0.008)
        XCTAssertEqual(finger.tick(now: 0.008), [TouchOut(.move, 0.5, 0.40)])
    }
    func testReleaseSendsTheLastPositionFirst() {
        var finger = FingerController()
        _ = finger.press(x: 0.5, y: 0.5, now: 0)
        _ = finger.drag(x: 0.5, y: 0.3, now: 0.001)   // held back
        XCTAssertEqual(finger.release(x: 0.5, y: 0.2, now: 0.002), [TouchOut(.move, 0.5, 0.2), TouchOut(.up, 0.5, 0.2)])
    }
    func testBottomEdgePressIsASystemGesture() {
        var finger = FingerController()
        XCTAssertEqual(finger.press(x: 0.5, y: 0.98, now: 0).first?.edge, 3)
        XCTAssertEqual(finger.drag(x: 0.5, y: 0.6, now: 0.02).first?.edge, 3)
        XCTAssertEqual(finger.release(x: 0.5, y: 0.6, now: 0.04).last?.edge, 3)
        XCTAssertEqual(finger.press(x: 0.5, y: 0.5, now: 1).first?.edge, 0)
    }
    func testCancelAndWatchdogLiftTheFinger() {
        var finger = FingerController()
        _ = finger.press(x: 0.2, y: 0.2, now: 0)
        XCTAssertEqual(finger.cancel(), [TouchOut(.up, 0.2, 0.2)])
        XCTAssertEqual(finger.cancel(), [])
        _ = finger.press(x: 0.2, y: 0.2, now: 10)
        XCTAssertEqual(finger.tick(now: 39), [])
        XCTAssertEqual(finger.tick(now: 40.1), [TouchOut(.up, 0.2, 0.2)])
        XCTAssertEqual(finger.release(x: 0.2, y: 0.2, now: 41), [])
    }
    func testWheelBecomesOneContinuousDrag() {
        var finger = FingerController()
        // Touch down under the pointer; the first move waits for the touch to register.
        XCTAssertEqual(finger.scroll(dx: 0, dy: 0.02, atX: 0.5, atY: 0.5, now: 0), [TouchOut(.down, 0.5, 0.5)])
        XCTAssertEqual(finger.tick(now: 0.008), [TouchOut(.move, 0.5, 0.52)])
        // Steps that arrive faster than moves may go out add up.
        XCTAssertEqual(finger.scroll(dx: 0, dy: 0.02, atX: 0.5, atY: 0.5, now: 0.010), [])
        XCTAssertEqual(finger.scroll(dx: 0, dy: 0.02, atX: 0.5, atY: 0.5, now: 0.012), [])
        let moved = finger.tick(now: 0.016)
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(moved[0].y, 0.56, accuracy: 1e-9)
        // No more wheel steps: 50 ms after its last move the finger is reported at rest three times.
        XCTAssertEqual(finger.tick(now: 0.05), [])
        XCTAssertEqual(finger.deadline() ?? 0, 0.066, accuracy: 1e-9)
        var touches: [TouchOut] = [], times: [Double] = []
        while let deadline = finger.deadline() { let sent = finger.tick(now: deadline); touches += sent; times += sent.map { _ in deadline } }
        XCTAssertEqual(touches.map(\.phase), [.move, .move, .move, .up])
        // A hair either side of the resting place, then exactly on it.
        XCTAssertEqual(touches[0].y - 0.56, 0.0006, accuracy: 1e-9)
        XCTAssertEqual(touches[1].y - 0.56, -0.0006, accuracy: 1e-9)
        XCTAssertEqual(touches[2].y, 0.56, accuracy: 1e-9)
        XCTAssertEqual(times[2], 0.066 + 2 * 0.012, accuracy: 1e-9)
        // It stays down a while longer, so slow scrolling is one drag, and lifts 0.3 s after the last step.
        XCTAssertEqual(times[3], 0.012 + 0.3, accuracy: 1e-9)
        XCTAssertEqual(touches[3].y, 0.56, accuracy: 1e-9)
        XCTAssertFalse(finger.isDown)
    }
    func testATickAtItsDeadlineAlwaysActs() {
        // Otherwise the caller, which sleeps until the deadline, would spin.
        var finger = FingerController()
        var sent = finger.scroll(dx: 0, dy: 0.013, atX: 0.37, atY: 0.41, now: 0.1).count
        var now = 0.1, rounds = 0
        while let deadline = finger.deadline(), rounds < 100 {
            XCTAssertGreaterThanOrEqual(deadline, now)
            let out = finger.tick(now: deadline)
            XCTAssertFalse(out.isEmpty, "nothing happened at \(deadline)")
            sent += out.count; now = deadline; rounds += 1
        }
        XCTAssertEqual(sent, 6)   // down, move, three settling reports, up
    }
    func testSlowScrollingStaysOneDrag() {
        var finger = FingerController()
        var phases: [TouchOut.Phase] = []
        var now = 0.0
        for _ in 0..<5 {
            phases += finger.scroll(dx: 0, dy: 0.01, atX: 0.5, atY: 0.5, now: now).map(\.phase)
            let next = now + 0.2                                     // five steps a second
            while let deadline = finger.deadline(), deadline < next { phases += finger.tick(now: deadline).map(\.phase) }
            now = next
        }
        XCTAssertEqual(phases.filter { $0 == .down }.count, 1)
        XCTAssertFalse(phases.contains(.up))
    }
    func testADragThatStopsIsSettledSoALaterReleaseDoesNotFling() {
        var finger = FingerController()
        _ = finger.press(x: 0.5, y: 0.6, now: 0)
        XCTAssertEqual(finger.deadline(), 30, "a press that has not moved needs no settling")
        _ = finger.drag(x: 0.5, y: 0.4, now: 0.02)
        XCTAssertEqual(finger.deadline() ?? 0, 0.07, accuracy: 1e-9)
        XCTAssertEqual(finger.tick(now: 0.06), [])
        var touches: [TouchOut] = []
        for now in [0.070, 0.082, 0.094, 0.106, 0.2] { touches += finger.tick(now: now) }
        XCTAssertEqual(touches.map(\.phase), [.move, .move, .move])
        XCTAssertEqual(touches.last?.y ?? 0, 0.4, accuracy: 1e-9)
        // Released where it rests: just the lift, no extra move.
        XCTAssertEqual(finger.release(x: 0.5, y: 0.4, now: 1.0).map(\.phase), [.up])
    }
    func testAFlickIsNotSettled() {
        var finger = FingerController()
        _ = finger.press(x: 0.5, y: 0.6, now: 0)
        _ = finger.drag(x: 0.5, y: 0.5, now: 0.01)
        _ = finger.drag(x: 0.5, y: 0.4, now: 0.02)
        // Released while moving: the speed is the point.
        XCTAssertEqual(finger.release(x: 0.5, y: 0.35, now: 0.03).map(\.phase), [.move, .up])
    }
    func testScrollReanchorsAtTheEdgeAndAPressEndsIt() {
        var finger = FingerController()
        _ = finger.scroll(dx: 0, dy: 0.3, atX: 0.5, atY: 0.7, now: 0)
        _ = finger.tick(now: 0.008)                                   // moves to y = 1.0? no: out of room
        var phases: [TouchOut.Phase] = []
        var now = 0.008
        for _ in 0..<6 { now += 0.01; phases += finger.scroll(dx: 0, dy: 0.1, atX: 0.5, atY: 0.7, now: now).map(\.phase); phases += finger.tick(now: now + 0.009).map(\.phase) }
        XCTAssertTrue(phases.contains(.up) && phases.contains(.down), "a long scroll lifts and touches down again")
        // A wheel step while the finger is settling carries on with the same drag.
        var again = FingerController()
        _ = again.scroll(dx: 0, dy: 0.02, atX: 0.5, atY: 0.5, now: 0); _ = again.tick(now: 0.008)
        XCTAssertEqual(again.tick(now: 0.07).map(\.phase), [.move])           // first settling report
        let resumed = again.scroll(dx: 0, dy: 0.02, atX: 0.5, atY: 0.5, now: 0.08)
        XCTAssertEqual(resumed.map(\.phase), [.move])
        XCTAssertEqual(resumed.first?.y ?? 0, 0.54, accuracy: 1e-9, "measured from where the finger rests, not from the settling offset")
        XCTAssertTrue(again.isDown)
        let pressed = finger.press(x: 0.1, y: 0.1, now: now + 1)
        XCTAssertEqual(pressed.map(\.phase), [.up, .down])
        XCTAssertTrue(finger.isTouching)
    }
}

final class FlowAndStatsTests: XCTestCase {
    func testGateAllowsOneFrameAtATime() {
        var gate = AckGate()
        XCTAssertTrue(gate.canSend(now: 0))
        gate.sent(now: 0)
        XCTAssertFalse(gate.canSend(now: 0.05))
        XCTAssertEqual(gate.acknowledged(now: 0.004) ?? -1, 0.004, accuracy: 1e-9)
        XCTAssertTrue(gate.canSend(now: 0.005))
        XCTAssertNil(gate.acknowledged(now: 0.006))
    }
    func testGateOpensAfterALostReply() {
        var gate = AckGate()
        gate.sent(now: 0)
        XCTAssertEqual(gate.opensAt, 0.1)
        XCTAssertTrue(gate.canSend(now: 0.1))
        gate.sent(now: 0.1)
        XCTAssertEqual(gate.timeouts, 1)
    }
    func testPercentiles() {
        var samples = Samples(capacity: 100)
        XCTAssertEqual(samples.summary, "–")
        for value in 1...100 { samples.add(Double(value) / 1000) }
        XCTAssertEqual(samples.median, 0.050); XCTAssertEqual(samples.percentile(0.99), 0.099)
        for _ in 0..<100 { samples.add(0.001) }   // the old samples are pushed out
        XCTAssertEqual(samples.maximum, 0.001); XCTAssertEqual(samples.count, 200)
    }
}

final class KeyTests: XCTestCase {
    func testLettersAndDigitsAreTheSameOnBothLayouts() {
        for layout in [KeyboardLayout.us, .jis] {
            XCTAssertEqual(HIDKeys.stroke(for: "a", layout: layout), KeyStroke(0x04))
            XCTAssertEqual(HIDKeys.stroke(for: "Z", layout: layout), KeyStroke(0x1d, shift: true))
            XCTAssertEqual(HIDKeys.stroke(for: "0", layout: layout), KeyStroke(0x27))
        }
    }
    func testSymbolsDependOnTheLayout() {
        XCTAssertEqual(HIDKeys.stroke(for: "@", layout: .us), KeyStroke(0x1f, shift: true))
        XCTAssertEqual(HIDKeys.stroke(for: "@", layout: .jis), KeyStroke(0x2f))
        XCTAssertNil(HIDKeys.stroke(for: "あ", layout: .us))
        XCTAssertEqual(HIDKeys.usage(forKey: "return"), 0x28)
        XCTAssertNil(HIDKeys.usage(forKey: "ctrl+q"))
    }
    func testFrameFinishNames() {
        XCTAssertEqual(FrameFinish(named: "Cosmic Orange"), .orange)
        XCTAssertEqual(FrameFinish(named: "space-black"), .black)
        XCTAssertNil(FrameFinish(named: "plaid"))
    }
}
