// Renders a fake terminal's screen (text and kitty images) to a PNG, roughly as Ghostty draws it.
// Usage: swift render_screen.swift screen.json out.png
import AppKit

struct Cell: Decodable { let r: Int; let c: Int; let t: String; let fg: [Int]?; let bg: [Int]?; let b: Bool }
struct Image: Decodable { let file: String; let x: Int; let y: Int; let width: Int; let height: Int; let z: Int }
struct Screen: Decodable {
    let columns: Int, rows: Int, cellWidth: Int, cellHeight: Int
    let background: [Int], foreground: [Int]
    let images: [Image], cells: [Cell]
}

let arguments = CommandLine.arguments
let screen = try JSONDecoder().decode(Screen.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
let width = screen.columns * screen.cellWidth, height = screen.rows * screen.cellHeight
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ rgb: [Int], _ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: alpha) }
// Top-left origin.
context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
context.setFillColor(color(screen.background)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))

func cellRect(_ r: Int, _ c: Int) -> CGRect {
    CGRect(x: (c - 1) * screen.cellWidth, y: (r - 1) * screen.cellHeight, width: screen.cellWidth, height: screen.cellHeight)
}
// Images with negative z sit below cell backgrounds, as in Ghostty.
func draw(_ image: Image) {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: image.file)), let provider = CGDataProvider(data: data as CFData),
          let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return }
    context.saveGState()
    let rect = CGRect(x: image.x, y: image.y, width: image.width, height: image.height)
    context.translateBy(x: 0, y: rect.midY * 2); context.scaleBy(x: 1, y: -1)
    context.draw(cg, in: rect)
    context.restoreGState()
}
for image in screen.images where image.z < -1_073_741_824 { draw(image) }
for cell in screen.cells { if let bg = cell.bg { context.setFillColor(color(bg)); context.fill(cellRect(cell.r, cell.c)) } }
for image in screen.images where image.z >= -1_073_741_824 { draw(image) }

let size = CGFloat(screen.cellHeight) * 0.62
let regular = NSFont.monospacedSystemFont(ofSize: size, weight: .regular), bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
for cell in screen.cells where cell.t != " " {
    let font = cell.b ? bold : regular
    let attributed = NSAttributedString(string: cell.t, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color(cell.fg ?? screen.foreground))!])
    let line = CTLineCreateWithAttributedString(attributed)
    let rect = cellRect(cell.r, cell.c)
    context.saveGState()
    context.textMatrix = .identity
    context.translateBy(x: rect.minX, y: rect.minY + rect.height * 0.72)
    context.scaleBy(x: 1, y: -1)
    context.textPosition = .zero
    CTLineDraw(line, context)
    context.restoreGState()
}
let output = context.makeImage()!
let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(destination, output, nil)
CGImageDestinationFinalize(destination)
