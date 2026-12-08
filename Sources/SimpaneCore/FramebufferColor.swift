import CoreGraphics
import Foundation

/// The colour space of the simulator's framebuffer, from the tag on its IOSurface (`kIOSurfaceColorSpace`,
/// a CGColorSpace property list).
///
/// Measured against `simctl io screenshot` (sRGB) and a page with both sRGB and Display P3 green:
/// - Xcode 26 tags the framebuffer sRGB, and the values in it are sRGB.
/// - Xcode 27 tags it Display P3, but the values in it are still sRGB: P3 green comes out as sRGB green.
///   Converting them as P3 oversaturates every colour, so a Display P3 tag is taken as sRGB.
/// Any other tag is believed; no tag, or one that cannot be read, is sRGB.
public enum FramebufferColor {
    public static func space(forTag tag: Any?) -> CGColorSpace {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let tag, let space = readable(tag as AnyObject) else { return sRGB }
        if space.name == CGColorSpace.displayP3 { return sRGB }
        return space
    }

    /// CoreGraphics' own property lists are numbers, data or dictionaries. Anything else goes by name:
    /// on macOS 27, CGColorSpace(propertyListPlist:) crashes on a string instead of returning nil.
    private static func readable(_ tag: AnyObject) -> CGColorSpace? {
        let type = CFGetTypeID(tag)
        if type == CFStringGetTypeID() { return CGColorSpace(name: tag as! CFString) }
        guard type == CFNumberGetTypeID() || type == CFDataGetTypeID() || type == CFDictionaryGetTypeID() else { return nil }
        return CGColorSpace(propertyListPlist: tag)
    }
}
