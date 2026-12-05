import AppKit
import CShim
import Foundation
import SimpaneCore

/// Draws the image-based chrome (header and side bar) into RGBA pixels, with a top-left origin.
struct Painter {
    let context: CGContext
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init?(memory: UnsafeMutableRawPointer, width: Int, height: Int) {
        guard let context = CGContext(data: memory, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        self.context = context
    }

    static func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
    }

    func fill(_ rect: CGRect, radius: CGFloat = 0, _ hex: UInt32, alpha: Double = 1) {
        context.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil))
        context.setFillColor(Self.color(hex, alpha)); context.fillPath()
    }

    func stroke(_ rect: CGRect, radius: CGFloat = 0, _ hex: UInt32, alpha: Double = 1, width: CGFloat = 1) {
        let inset = rect.insetBy(dx: width / 2, dy: width / 2)
        context.addPath(CGPath(roundedRect: inset, cornerWidth: min(radius, inset.width / 2), cornerHeight: min(radius, inset.height / 2), transform: nil))
        context.setStrokeColor(Self.color(hex, alpha)); context.setLineWidth(width); context.strokePath()
    }

    func circle(center: CGPoint, radius: CGFloat, _ hex: UInt32, alpha: Double = 1) {
        context.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.setFillColor(Self.color(hex, alpha)); context.fillPath()
    }

    /// An SF Symbol, fitted into a square of `size` points around `center`.
    func symbol(_ name: String, size: CGFloat, center: CGPoint, _ hex: UInt32, weight: NSFont.Weight = .medium) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        var proposed = CGRect(origin: .zero, size: symbol.size)
        // Render at 2x so the edges are smooth, then let CoreGraphics scale it into place.
        guard let image = symbol.cgImage(forProposedRect: &proposed, context: nil, hints: [.ctm: NSAffineTransform(transform: AffineTransform(scale: 2))]) else { return }
        let fit = min(size * 1.25 / symbol.size.width, size * 1.25 / symbol.size.height, 1.6)
        let w = symbol.size.width * fit, h = symbol.size.height * fit
        let target = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        context.saveGState()
        // The context is flipped; flip back locally so the mask is upright.
        context.translateBy(x: 0, y: target.midY * 2); context.scaleBy(x: 1, y: -1)
        context.clip(to: target, mask: image)
        context.setFillColor(Self.color(hex)); context.fill(target)
        context.restoreGState()
    }

    /// A line of text whose left edge is `x` and whose capitals are centred on `midY`.
    func text(_ text: Label, x: CGFloat, midY: CGFloat, _ hex: UInt32) {
        let line = text.line(color: Self.color(hex))
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: x, y: midY + text.font.capHeight / 2)
        context.scaleBy(x: 1, y: -1)
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// Text with its font, measurable before it is drawn.
struct Label: Equatable {
    enum Style: Equatable { case regular, medium, semibold, digits, heading }
    let string: String
    let size: CGFloat
    let style: Style

    var font: NSFont {
        switch style {
        case .regular: return .systemFont(ofSize: size, weight: .regular)
        case .medium: return .systemFont(ofSize: size, weight: .medium)
        case .semibold, .heading: return .systemFont(ofSize: size, weight: .semibold)
        case .digits: return .monospacedDigitSystemFont(ofSize: size, weight: .medium)
        }
    }
    func line(color: CGColor? = nil) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if let color { attributes[.foregroundColor] = NSColor(cgColor: color) ?? .gray }
        if style == .heading { attributes[.kern] = size * 0.12 }
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }
    var width: CGFloat { CGFloat(CTLineGetTypographicBounds(line(), nil, nil, nil)) }
}

/// Sends images that the UI thread draws (header, side bar) to the terminal over shared memory.
final class ImageUploader {
    private let writer: TerminalWriter
    private var sequence = 0
    private var outstanding: [(name: String, at: Double)] = []
    init(writer: TerminalWriter) { self.writer = writer }

    /// Draws `width` × `height` pixels with `draw` and shows them as image `id` at cell (column, row).
    func show(id: Int, z: Int, column: Int, row: Int, width: Int, height: Int, draw: (UnsafeMutableRawPointer) -> Void) {
        reap()
        sequence = (sequence + 1) % 1_000_000
        let name = "/simpane.\(getpid()).u\(sequence)", size = width * height * 4
        let descriptor = sp_shm_create(name, size)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard let memory = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0), memory != MAP_FAILED else { sp_shm_unlink(name); return }
        draw(memory)
        munmap(memory, size)
        writer.write("\u{1b}7\u{1b}[\(row);\(column)H\u{1b}_Ga=T,f=32,t=s,s=\(width),v=\(height),S=\(size),i=\(id),p=1,C=1,z=\(z),q=2;" +
                     Data(name.utf8).base64EncodedString() + "\u{1b}\\\u{1b}8")
        outstanding.append((name, uptime()))
    }

    func remove(id: Int) { writer.write("\u{1b}_Ga=d,d=I,i=\(id),q=2\u{1b}\\") }

    /// Frees shared memory the terminal never picked up.
    func reap(all: Bool = false) {
        let now = uptime()
        while let first = outstanding.first, all || now - first.at > 2 { sp_shm_unlink(first.name); outstanding.removeFirst() }
    }
}
