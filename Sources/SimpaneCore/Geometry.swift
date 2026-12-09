import Foundation

// FrameFinish and DeviceFrame are adapted from terminal-phone (MIT, © 2026 Govijr),
// Sources/TerminalPhoneCore/PhoneDisplay.swift, so the phone looks the same. See NOTICE.md.

/// The colour of the phone's metal band and buttons.
public enum FrameFinish: String, CaseIterable, Equatable, Sendable {
    case graphite, black, silver, white, gold, orange, red, pink, yellow, green, blue, purple

    public var band: UInt32 { colors.band }
    public var highlight: UInt32 { colors.highlight }
    public var buttons: UInt32 { colors.buttons }
    public var displayName: String {
        switch self {
        case .graphite: "Graphite"
        case .black: "Space Black"
        case .silver: "Silver"
        case .white: "White"
        case .gold: "Gold"
        case .orange: "Cosmic Orange"
        case .red: "Red"
        case .pink: "Pink"
        case .yellow: "Yellow"
        case .green: "Sage"
        case .blue: "Deep Blue"
        case .purple: "Deep Purple"
        }
    }
    private var colors: (band: UInt32, highlight: UInt32, buttons: UInt32) {
        switch self {
        case .graphite: (0x4a4a50, 0x8e8e96, 0x3a3a40)
        case .black: (0x2a2a2d, 0x5e5e64, 0x1f1f22)
        case .silver: (0xc9cbce, 0xf6f7f8, 0xa9abaf)
        case .white: (0xe9e7e1, 0xffffff, 0xcfccc4)
        case .gold: (0xd9c39b, 0xf8ead0, 0xbea77d)
        case .orange: (0xe0692a, 0xffae78, 0xbf541b)
        case .red: (0xb01e2b, 0xe8636d, 0x8c1621)
        case .pink: (0xedc3c9, 0xfdeaec, 0xd6a5ad)
        case .yellow: (0xefd468, 0xfff1ad, 0xd3b74c)
        case .green: (0x6b8468, 0xa9c0a6, 0x566c54)
        case .blue: (0x2d3f5e, 0x7186ad, 0x22314a)
        case .purple: (0x564773, 0x9a89bf, 0x43375c)
        }
    }
    /// Accepts the raw name or the display name, ignoring case and spaces.
    public init?(named name: String) {
        let key = name.lowercased().filter { $0.isLetter }
        guard let match = Self.allCases.first(where: { $0.rawValue == key || $0.displayName.lowercased().filter(\.isLetter) == key }) else { return nil }
        self = match
    }
}

/// An iPhone-style body drawn around the simulator screen, measured in display points.
public struct DeviceFrame: Equatable, Sendable {
    /// An iPhone (buttons on both sides, large corners) or a Pixel-like Android phone (buttons on the right, smaller corners).
    public enum Style: String, Sendable { case iPhone, pixel }
    public let screenWidth: Double
    public let screenHeight: Double
    public var finish: FrameFinish
    public let style: Style
    /// Quarter turns counterclockwise from portrait, as Android counts its display rotation (1: the phone's top on the left).
    public let turn: Int
    public static let bezel = 9.5, rim = 6.0, button = 3.0
    public init(screenWidth: Double, screenHeight: Double, finish: FrameFinish = .graphite, style: Style = .iPhone, turn: Int = 0) {
        self.screenWidth = screenWidth; self.screenHeight = screenHeight; self.finish = finish; self.style = style; self.turn = ((turn % 4) + 4) % 4
    }
    /// On its side, the buttons stick out above and below rather than left and right.
    public var sideways: Bool { turn % 2 == 1 }
    public var inset: Double { Self.bezel + Self.rim }
    public var width: Double { screenWidth + 2 * inset + (sideways ? 0 : 2 * Self.button) }
    public var height: Double { screenHeight + 2 * inset + (sideways ? 2 * Self.button : 0) }
    public var screenX: Double { inset + (sideways ? 0 : Self.button) }
    public var screenY: Double { inset + (sideways ? Self.button : 0) }
    /// Close to modern Face ID iPhones: about 55 pt on a 402 pt wide screen; Pixels are rounder at the corners than old Androids but less than iPhones.
    public var screenRadius: Double { min(screenWidth, screenHeight) * (style == .iPhone ? 0.137 : 0.095) }
    /// The body without its buttons, in frame points.
    public var body: (x: Double, y: Double, width: Double, height: Double) {
        sideways ? (0, Self.button, width, height - 2 * Self.button) : (Self.button, 0, width - 2 * Self.button, height)
    }

    /// The side buttons, in frame points, as rectangles sticking out of the body.
    public var buttons: [(x: Double, y: Double, width: Double, height: Double)] {
        // Laid out upright first: the phone's own width and height, buttons as (side, top fraction, length fraction).
        let portraitWidth = sideways ? height : width, portraitHeight = sideways ? width : height
        let depth = Self.button + Self.rim + 1
        let layout: [(right: Bool, top: Double, length: Double)] = style == .iPhone
            ? [(false, 0.165, 0.035), (false, 0.225, 0.07), (false, 0.31, 0.07), (true, 0.255, 0.11)]
            : [(true, 0.2, 0.065), (true, 0.31, 0.13)]
        return layout.map { button in
            let r = (x: button.right ? portraitWidth - depth : 0, y: portraitHeight * button.top, width: depth, height: portraitHeight * button.length)
            switch turn {
            case 1: return (r.y, portraitWidth - r.x - r.width, r.height, r.width)
            case 2: return (portraitWidth - r.x - r.width, portraitHeight - r.y - r.height, r.width, r.height)
            case 3: return (portraitHeight - r.y - r.height, r.x, r.height, r.width)
            default: return r
            }
        }
    }
}

public struct PixelRect: Equatable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public func intersection(_ other: PixelRect) -> PixelRect {
        let x0 = max(x, other.x), y0 = max(y, other.y)
        let x1 = min(x + width, other.x + other.width), y1 = min(y + height, other.y + other.height)
        return PixelRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}

/// Where the framed phone sits in the terminal, in whole device pixels.
///
/// The canvas is the block of whole cells the phone occupies. The device is centred in it, or,
/// when zoomed past the region, cropped at the `pan` fraction (0...1).
public struct Viewport: Equatable, Sendable {
    public let frame: DeviceFrame
    /// The canvas in cells (1-based) and in pixels.
    public let column: Int, row: Int, columns: Int, rows: Int
    public let cellWidth: Int, cellHeight: Int
    public let canvasWidth: Int, canvasHeight: Int
    /// Canvas pixels per display point, when fitted and after zoom.
    public let fitScale: Double, scale: Double
    /// The device's top-left corner in canvas pixels. Negative when cropped.
    public let originX: Double, originY: Double
    public let overflowsX: Bool, overflowsY: Bool

    public init(frame: DeviceFrame, column regionColumn: Int, row regionRow: Int, columns regionColumns: Int, rows regionRows: Int,
                cellWidth: Int, cellHeight: Int, zoom: Double = 1, pan: (x: Double, y: Double) = (0.5, 0.5)) {
        self.frame = frame
        let cw = max(1, cellWidth), ch = max(1, cellHeight)
        self.cellWidth = cw; self.cellHeight = ch
        let regionColumns = max(1, regionColumns), regionRows = max(1, regionRows)
        fitScale = max(0.001, min(Double(regionColumns * cw) / frame.width, Double(regionRows * ch) / frame.height))
        scale = fitScale * max(0.05, zoom)
        let fullWidth = frame.width * scale, fullHeight = frame.height * scale
        columns = max(1, min(regionColumns, Int(ceil(fullWidth / Double(cw) - 0.001))))
        rows = max(1, min(regionRows, Int(ceil(fullHeight / Double(ch) - 0.001))))
        column = regionColumn + (regionColumns - columns) / 2
        row = regionRow + (regionRows - rows) / 2
        canvasWidth = columns * cw
        canvasHeight = rows * ch
        overflowsX = fullWidth > Double(canvasWidth) + 0.5
        overflowsY = fullHeight > Double(canvasHeight) + 0.5
        originX = overflowsX ? -(fullWidth - Double(canvasWidth)) * min(1, max(0, pan.x)) : (Double(canvasWidth) - fullWidth) / 2
        originY = overflowsY ? -(fullHeight - Double(canvasHeight)) * min(1, max(0, pan.y)) : (Double(canvasHeight) - fullHeight) / 2
    }

    public var canvas: PixelRect { PixelRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight) }

    /// The whole simulator screen in canvas pixels, snapped to whole pixels. May extend past the canvas.
    public var screenRect: PixelRect {
        let x0 = (originX + frame.screenX * scale).rounded(), y0 = (originY + frame.screenY * scale).rounded()
        let x1 = (originX + (frame.screenX + frame.screenWidth) * scale).rounded()
        let y1 = (originY + (frame.screenY + frame.screenHeight) * scale).rounded()
        return PixelRect(x: Int(x0), y: Int(y0), width: max(1, Int(x1 - x0)), height: max(1, Int(y1 - y0)))
    }
    /// The part of the screen that is inside the canvas.
    public var visibleScreenRect: PixelRect { screenRect.intersection(canvas) }
    public var screenRadiusPixels: Double { frame.screenRadius * scale }

    /// The part of a `nativeWidth` × `nativeHeight` framebuffer shown in `visibleScreenRect`.
    public func sourceRect(nativeWidth: Int, nativeHeight: Int) -> PixelRect {
        let s = screenRect, v = visibleScreenRect
        guard !v.isEmpty else { return PixelRect(x: 0, y: 0, width: 0, height: 0) }
        let fx = Double(nativeWidth) / Double(s.width), fy = Double(nativeHeight) / Double(s.height)
        let x0 = Int((Double(v.x - s.x) * fx).rounded(.down)), y0 = Int((Double(v.y - s.y) * fy).rounded(.down))
        let x1 = Int((Double(v.x + v.width - s.x) * fx).rounded(.up)), y1 = Int((Double(v.y + v.height - s.y) * fy).rounded(.up))
        return PixelRect(x: max(0, x0), y: max(0, y0), width: min(nativeWidth, x1) - max(0, x0), height: min(nativeHeight, y1) - max(0, y0))
    }

    /// The cell an image at canvas pixel (x, y) starts in, and its offset inside that cell.
    public func placement(x: Int, y: Int) -> (column: Int, row: Int, offsetX: Int, offsetY: Int) {
        (column + x / cellWidth, row + y / cellHeight, x % cellWidth, y % cellHeight)
    }

    /// Maps a pixel on the terminal grid (0-based from the grid's top-left) to a position on the
    /// simulator screen, 0...1 on both axes. Nil outside the screen unless `clamp` pins it to the edge.
    public func normalized(pixelX: Int, pixelY: Int, clamp: Bool = false) -> (x: Double, y: Double)? {
        let s = screenRect
        let cx = Double(pixelX - (column - 1) * cellWidth), cy = Double(pixelY - (row - 1) * cellHeight)
        let x = (cx - Double(s.x)) / Double(s.width), y = (cy - Double(s.y)) / Double(s.height)
        let inside = cx >= 0 && cy >= 0 && cx < Double(canvasWidth) && cy < Double(canvasHeight) && x >= 0 && y >= 0 && x < 1 && y < 1
        guard clamp || inside else { return nil }
        return (min(1, max(0, x)), min(1, max(0, y)))
    }
    /// The same for a cell (1-based), using the cell's centre.
    public func normalized(column: Int, row: Int, clamp: Bool = false) -> (x: Double, y: Double)? {
        normalized(pixelX: (column - 1) * cellWidth + cellWidth / 2, pixelY: (row - 1) * cellHeight + cellHeight / 2, clamp: clamp)
    }

    /// Whole cells that lie on the visible part of the screen, for text drawn over it.
    public var screenCells: (column: Int, row: Int, columns: Int, rows: Int) {
        let v = visibleScreenRect
        let c0 = Int(ceil(Double(v.x) / Double(cellWidth))), r0 = Int(ceil(Double(v.y) / Double(cellHeight)))
        return (column + c0, row + r0, max(0, (v.x + v.width) / cellWidth - c0), max(0, (v.y + v.height) / cellHeight - r0))
    }

    /// How far one wheel step moves the pan, as a fraction of the hidden part.
    public func panStep() -> (x: Double, y: Double) {
        let hiddenX = frame.width * scale - Double(canvasWidth), hiddenY = frame.height * scale - Double(canvasHeight)
        return (hiddenX > 0 ? min(1, Double(3 * cellWidth) / hiddenX) : 0, hiddenY > 0 ? min(1, Double(cellHeight) / hiddenY) : 0)
    }
}

/// Anti-aliased coverage of one rounded corner: `size` × `size` bytes, row-major, for the
/// top-left corner (the others mirror it). 255 is inside the screen, 0 outside.
public func cornerCoverage(radius: Double) -> (size: Int, values: [UInt8]) {
    let size = max(0, Int(ceil(radius)))
    guard size > 0 else { return (0, []) }
    var values = [UInt8](repeating: 255, count: size * size)
    for y in 0..<size {
        for x in 0..<size {
            // Distance from the pixel centre to the arc's centre at (radius, radius).
            let dx = radius - (Double(x) + 0.5), dy = radius - (Double(y) + 0.5)
            let distance = (dx * dx + dy * dy).squareRoot()
            values[y * size + x] = UInt8(max(0, min(1, radius - distance + 0.5)) * 255)
        }
    }
    return (size, values)
}

/// The highlighted row of a list panel.
public enum ListCursor {
    /// Where ↑ or ↓ moves the highlight from `index` in a list of `count` rows; nil for any other key.
    public static func step(_ index: Int, key: String, count: Int) -> Int? {
        switch key {
        case "up": return max(0, index - 1)
        case "down": return min(max(0, count - 1), index + 1)
        default: return nil
        }
    }
}
