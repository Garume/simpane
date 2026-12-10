import CoreGraphics
import Foundation
import SimpaneCore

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

    private static func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor { Painter.color(hex, alpha) }
    private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let value = Double((a >> shift) & 255) * (1 - t) + Double((b >> shift) & 255) * t
            return UInt32(value.rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}
