import XCTest
@testable import SimpaneCore

final class AndroidTests: XCTestCase {
    /// Measured on a Pixel 8 emulator with pointer_location on: a touch sent at native (100, 300) shows at these display points.
    func testTouchesMapThroughRotation() {
        let native = (width: 1080, height: 2400)
        func check(_ rotation: Int, display: (Double, Double), size: (Double, Double)) {
            let p = AndroidTouch.nativePoint(x: display.0 / size.0, y: display.1 / size.1, rotation: rotation, native: native)
            XCTAssertEqual(p.x, 100, accuracy: 2, "rotation \(rotation)"); XCTAssertEqual(p.y, 300, accuracy: 2, "rotation \(rotation)")
        }
        check(0, display: (100, 300), size: (1080, 2400))
        check(1, display: (299.8, 980), size: (2400, 1080))
        check(3, display: (2100, 100), size: (2400, 1080))
        check(2, display: (980, 2100), size: (1080, 2400))
    }

    func testTouchesStayOnTheScreen() {
        let p = AndroidTouch.nativePoint(x: 1.4, y: -0.2, rotation: 0, native: (1080, 2400))
        XCTAssertEqual(p.x, 1079); XCTAssertEqual(p.y, 0)
    }

    func testAndroidKeyCodes() {
        XCTAssertEqual(HIDKeys.androidKeyCode(0x04), 29)   // A
        XCTAssertEqual(HIDKeys.androidKeyCode(0x1d), 54)   // Z
        XCTAssertEqual(HIDKeys.androidKeyCode(0x1e), 8)    // 1
        XCTAssertEqual(HIDKeys.androidKeyCode(0x27), 7)    // 0
        XCTAssertEqual(HIDKeys.androidKeyCode(0x28), 66)   // Enter
        XCTAssertEqual(HIDKeys.androidKeyCode(0x2a), 67)   // Backspace is DEL
        XCTAssertEqual(HIDKeys.androidKeyCode(0x4c), 112)  // Delete is FORWARD_DEL
        XCTAssertEqual(HIDKeys.androidKeyCode(HIDKeys.leftShift), 59)
        XCTAssertNil(HIDKeys.androidKeyCode(0x68))         // F13
        XCTAssertTrue(HIDKeys.isModifier(HIDKeys.leftControl)); XCTAssertFalse(HIDKeys.isModifier(0x04))
    }

    func testPixelFrameHasButtonsOnTheRight() {
        let frame = DeviceFrame(screenWidth: 411, screenHeight: 914, style: .pixel)
        XCTAssertEqual(frame.buttons.count, 2)
        for b in frame.buttons { XCTAssertGreaterThan(b.x, frame.width / 2) }
        XCTAssertLessThan(frame.screenRadius, DeviceFrame(screenWidth: 411, screenHeight: 914).screenRadius)
    }

    func testTurnedFrameIsSidewaysWithButtonsAboveOrBelow() {
        let left = DeviceFrame(screenWidth: 914, screenHeight: 411, style: .pixel, turn: 1)
        XCTAssertTrue(left.sideways)
        XCTAssertEqual(left.width, 914 + 2 * left.inset, accuracy: 0.001)
        XCTAssertEqual(left.height, 411 + 2 * left.inset + 2 * DeviceFrame.button, accuracy: 0.001)
        // Top on the left: the right-hand buttons are on top, near the left end.
        for b in left.buttons { XCTAssertEqual(b.y, 0, accuracy: 0.001); XCTAssertLessThan(b.x, left.width / 2) }
        let right = DeviceFrame(screenWidth: 914, screenHeight: 411, style: .pixel, turn: 3)
        for b in right.buttons { XCTAssertEqual(b.y + b.height, right.height, accuracy: 0.001); XCTAssertGreaterThan(b.x, right.width / 2) }
        XCTAssertEqual(left.screenY, left.inset + DeviceFrame.button, accuracy: 0.001)
    }
}
