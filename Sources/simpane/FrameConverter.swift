import Accelerate
import CoreGraphics
import Foundation
import IOSurface
import SimpaneCore

/// Turns part of the simulator's framebuffer into the pixels the terminal wants: scaled to the
/// pane, RGBA instead of BGRA, sRGB instead of Display P3. Owned by the render thread.
final class FrameConverter {
    /// Convert Display P3 to sRGB. Off, colours are passed through untouched (slightly oversaturated).
    var convertsColor = true
    private var scratch: UnsafeMutableRawPointer?
    private var scratchSize = 0
    private var converter: vImageConverter?
    private var converterSpace: CGColorSpace?

    deinit { free(scratch) }

    enum Failure: Error { case scale, convert }

    /// Writes `width` × `height` RGBA pixels into `destination` from the `source` rectangle of `frame`.
    /// The caller holds the frame for the duration (see `ScreenFeed.withFrame`); a simulator can still
    /// redraw it, which the caller detects by comparing stamps.
    func convert(_ frame: FrameAccess, source: PixelRect, into destination: UnsafeMutableRawPointer, width: Int, height: Int) throws {
        let stride = frame.bytesPerRow
        let base = UnsafeMutableRawPointer(mutating: frame.base) + source.y * stride + source.x * 4
        var input = vImage_Buffer(data: base, height: vImagePixelCount(source.height), width: vImagePixelCount(source.width), rowBytes: stride)
        var output = vImage_Buffer(data: destination, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
        let scales = source.width != width || source.height != height

        guard case .bgra(let space) = frame.layout else {
            // RGBA in sRGB already (the Android emulator): scale, then make it opaque. vImage's channel order does not matter for scaling.
            if scales {
                guard vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.scale }
            } else {
                guard vImageCopyBuffer(&input, &output, 4, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.convert }
            }
            vImageOverwriteChannelsWithScalar_ARGB8888(255, &output, &output, 0x1, vImage_Flags(kvImageNoFlags))
            return
        }
        if convertsColor, let converter = colorConverter(for: space) {
            // A wide-gamut surface: scale into a scratch buffer, then convert colours and channel order together.
            var scaled = input
            if scales {
                let size = width * height * 4
                if scratchSize < size { free(scratch); scratch = malloc(size); scratchSize = size }
                scaled = vImage_Buffer(data: scratch, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                guard vImageScale_ARGB8888(&input, &scaled, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.scale }
            }
            guard vImageConvert_AnyToAny(converter, &scaled, &output, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.convert }
            vImageOverwriteChannelsWithScalar_ARGB8888(255, &output, &output, 0x1, vImage_Flags(kvImageNoFlags))
            return
        }
        // sRGB already: scale straight into the destination, then swap B and R and set alpha in one pass, in place.
        // The framebuffer's fourth byte is padding; the terminal reads it as alpha.
        if scales {
            guard vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.scale }
            input = output
        }
        let map: [UInt8] = [2, 1, 0, 3], opaque: [UInt8] = [0, 0, 0, 255]
        guard vImagePermuteChannelsWithMaskedInsert_ARGB8888(&input, &output, map, 0x1, opaque, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Failure.convert }
    }

    /// The simulator renders in Display P3; the terminal treats images as sRGB.
    private func colorConverter(for space: CGColorSpace) -> vImageConverter? {
        if let converter, converterSpace == space { return converter }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB), space != sRGB else { converter = nil; converterSpace = space; return nil }
        var from = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passUnretained(space),
                                        bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                        version: 0, decode: nil, renderingIntent: .defaultIntent)
        var to = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passUnretained(sRGB),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      version: 0, decode: nil, renderingIntent: .defaultIntent)
        converter = vImageConverter_CreateWithCGImageFormat(&from, &to, nil, vImage_Flags(kvImageNoFlags), nil)?.takeRetainedValue()
        converterSpace = space
        return converter
    }

    static func colorSpace(of surface: IOSurface) -> CGColorSpace {
        if let value = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace), let space = CGColorSpace(propertyListPlist: value) { return space }
        return CGColorSpace(name: CGColorSpace.displayP3)!
    }

    /// Makes the four corners outside the rounded screen transparent. `screen` and `visible`
    /// are in the same pixel space; the buffer holds `visible`. `coverage` is from `cornerCoverage`.
    static func roundCorners(_ pixels: UnsafeMutableRawPointer, visible: PixelRect, screen: PixelRect, coverage: (size: Int, values: [UInt8])) {
        let size = coverage.size
        guard size > 0 else { return }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        coverage.values.withUnsafeBufferPointer { mask in
            for corner in 0..<4 {
                let right = corner & 1 == 1, bottom = corner & 2 == 2
                let cornerX = right ? screen.x + screen.width - size : screen.x, cornerY = bottom ? screen.y + screen.height - size : screen.y
                let area = PixelRect(x: cornerX, y: cornerY, width: size, height: size).intersection(visible)
                guard !area.isEmpty else { continue }
                for y in area.y..<(area.y + area.height) {
                    let maskRow = (bottom ? size - 1 - (y - cornerY) : y - cornerY) * size
                    let row = (y - visible.y) * visible.width - visible.x
                    for x in area.x..<(area.x + area.width) {
                        let alpha = mask[maskRow + (right ? size - 1 - (x - cornerX) : x - cornerX)]
                        // Each mask row is transparent on the outside and solid from there in: stop at the first solid pixel.
                        if alpha == 255 { if right { continue } else { break } }
                        bytes[(row + x) * 4 + 3] = alpha
                    }
                }
            }
        }
    }
}

/// Seconds on a clock that does not jump.
func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
