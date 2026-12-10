import CoreGraphics
import XCTest
@testable import SimpaneCore

final class ColorTagTests: XCTestCase {
    private func name(_ tag: Any?) -> String? { FramebufferColor.space(forTag: tag).name as String? }
    private func plist(_ name: CFString) -> Any { CGColorSpace(name: name)!.copyPropertyList()! }

    // Xcode 26 tags the framebuffer sRGB, and it is.
    func testAnSRGBTagIsSRGB() {
        XCTAssertEqual(name(plist(CGColorSpace.sRGB)), CGColorSpace.sRGB as String)
    }

    // Xcode 27 tags it Display P3, but the values in it are sRGB: a page's Display P3 green comes out
    // as plain sRGB green, and simctl's screenshot (sRGB) has the same values. Converting them as P3
    // turned rgb(40, 244, 0) into (0, 247, 0).
    func testADisplayP3TagIsTakenAsSRGB() {
        XCTAssertEqual(name(plist(CGColorSpace.displayP3)), CGColorSpace.sRGB as String)
    }

    // Any other colour space is believed.
    func testOtherTagsAreBelieved() {
        XCTAssertEqual(name(plist(CGColorSpace.linearSRGB)), CGColorSpace.linearSRGB as String)
    }

    func testNoTagOrAnUnreadableOneIsSRGB() {
        XCTAssertEqual(name(nil), CGColorSpace.sRGB as String)
        XCTAssertEqual(name("not a colour space"), CGColorSpace.sRGB as String)   // crashed CoreGraphics on macOS 27
        XCTAssertEqual(name([1, 2, 3]), CGColorSpace.sRGB as String)
    }
}
