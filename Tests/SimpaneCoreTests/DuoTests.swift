import XCTest
@testable import SimpaneCore

final class DuoTests: XCTestCase {
    func testPanelsAreKnownBySizeEitherWayRound() {
        XCTAssertEqual(DuoPanel(width: 1398, height: 2034), .cover)
        XCTAssertEqual(DuoPanel(width: 2853, height: 2007), .inner)
        XCTAssertNil(DuoPanel(width: 1206, height: 2622))
    }

    func testEachPanelHasItsOwnDigitizer() {
        XCTAssertEqual(DuoPanel.cover.touchTarget, 0x4000_0001)
        XCTAssertEqual(DuoPanel.inner.touchTarget, 0x4000_0003)
        XCTAssertEqual(DuoPanel.inner.simctlDisplay, "primary-1")
    }

    func testSpringBoardSaysWhichPanelIsPrimary() {
        // Lines as SpringBoard logs them in Xcode 27.2 while the Duo unfolds.
        let done = "2026-12-08 16:44:15.179 Df SpringBoard[847:1a0a] [com.apple.SpringBoard:DisplayContentMode] COMPLETED:     .inner:pri .cover:aux | 180.0° (1.00 fold:1.00): openFlat [device:Pu]"
        XCTAssertEqual(DuoPanel.primary(inLogLine: done), .inner)
        XCTAssertEqual(DuoPanel.primary(inLogLine: "[com.apple.SpringBoard:DisplayContentMode] .cover:pri .inner:aux"), .cover)
        XCTAssertNil(DuoPanel.primary(inLogLine: "[com.apple.SpringBoard:DisplayContentMode] Not prewarming: a transition is already in flight"))
        XCTAssertNil(DuoPanel.primary(inLogLine: "some other process .inner:pri"))
    }

    func testOrientationComesFromSimctlEnumerate() {
        // Abridged from `simctl io <udid> enumerate` on an open iPhone Duo.
        let text = """
        Port:
            UUID: X
            Class: Display
            Screen:
            (1) LCD:
                Device Name: primary
                Screen Type: Integrated
                Pixel Size: {1398, 2034}
                UI Orientation: Portrait
            (2) TVOut:
                Device Name: external-0
                Screen Type: TVOut
                UI Orientation: Ambiguous
            (3) LCD-1:
                Device Name: primary-1
                Screen Type: Integrated
                Pixel Size: {2007, 2853}
                UI Orientation: Landscape Left
        """
        let turns = DuoPanel.turns(inEnumeration: text.replacingOccurrences(of: "        ", with: "    "))
        XCTAssertEqual(turns[.cover], 0)
        XCTAssertEqual(turns[.inner], 3)
    }

    func testPointsMapBackToTheFramebuffer() {
        // No turn: unchanged.
        XCTAssertEqual(DuoPanel.framebufferPoint(x: 0.2, y: 0.7, turns: 0).x, 0.2)
        // Three quarter turns counterclockwise (Landscape Left): the upright top-left corner is the framebuffer's bottom-left.
        let corner = DuoPanel.framebufferPoint(x: 0, y: 0, turns: 3)
        XCTAssertEqual(corner.x, 0); XCTAssertEqual(corner.y, 1)
        // Every mapping is undone by the opposite one.
        for turns in 0..<4 {
            let there = DuoPanel.framebufferPoint(x: 0.3, y: 0.8, turns: turns)
            let back = DuoPanel.framebufferPoint(x: there.x, y: there.y, turns: (4 - turns) % 4)
            XCTAssertEqual(back.x, 0.3, accuracy: 1e-9); XCTAssertEqual(back.y, 0.8, accuracy: 1e-9)
        }
    }

    // Indigo's edges (1 left, 2 top, 3 bottom, 4 right) are the framebuffer's. A swipe up from the bottom of the
    // upright inner screen (Landscape Left) starts at the framebuffer's right edge, or iOS takes it for a drag.
    func testEdgesTurnWithThePicture() {
        XCTAssertEqual(DuoPanel.framebufferEdge(3, turns: 0), 3)
        XCTAssertEqual(DuoPanel.framebufferEdge(3, turns: 3), 4)
        XCTAssertEqual(DuoPanel.framebufferEdge(3, turns: 1), 1)
        XCTAssertEqual(DuoPanel.framebufferEdge(3, turns: 2), 2)
        XCTAssertEqual(DuoPanel.framebufferEdge(1, turns: 3), 3)
        XCTAssertEqual(DuoPanel.framebufferEdge(0, turns: 3), 0)
    }

    func testFoldCyclesThroughThePoses() {
        XCTAssertEqual(FoldPose.closed.next, .open)
        XCTAssertEqual(FoldPose.open.next, .book)
        XCTAssertEqual(FoldPose.book.next, .closed)
        XCTAssertEqual(FoldPose.book.panel, .inner)
        XCTAssertEqual(FoldPose.closed.panel, .cover)
    }

    func testTheDuoIsKnownByNameOrIdentifier() {
        XCTAssertTrue(DuoPanel.isDuo(deviceType: "iPhone Duo"))
        XCTAssertTrue(DuoPanel.isDuo(deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"))
        XCTAssertFalse(DuoPanel.isDuo(deviceType: "iPhone 17 Pro"))
    }
}
