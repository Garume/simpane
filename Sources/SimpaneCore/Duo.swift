/// The iPhone Duo (Xcode 27): a foldable with a cover screen outside and a larger one inside.
///
/// Measured with Xcode 27.2 (iOS 27.2, iPhone Duo runtime) and cross-checked with serve-sim's
/// DevicePose.swift and duo-state.ts (Apache-2.0, © Evan Bacon).
public enum DuoPanel: String, Sendable, Equatable {
    /// The screen outside, in use while the phone is folded shut.
    case cover
    /// The screen inside, in use while the phone is open.
    case inner

    /// The framebuffer's size in pixels, portrait.
    public var size: (width: Int, height: Int) { self == .cover ? (1398, 2034) : (2007, 2853) }

    /// The digitizer that touches on this screen go to. Single-screen devices use 0x32; the
    /// Duo drops touches sent there.
    public var touchTarget: UInt32 { self == .cover ? 0x4000_0001 : 0x4000_0003 }

    /// The name `simctl io screenshot --display` and `recordVideo --display` take. Without it
    /// simctl captures the cover even while the inner screen is in use.
    public var simctlDisplay: String { self == .cover ? "primary" : "primary-1" }

    /// The panel a framebuffer of this size belongs to, either way round.
    public init?(width: Int, height: Int) {
        let sorted = [width, height].sorted()
        if sorted == [1398, 2034] { self = .cover } else if sorted == [2007, 2853] { self = .inner } else { return nil }
    }

    /// The panel SpringBoard made primary, from a line of its `DisplayContentMode` log, for
    /// example `COMPLETED: .inner:pri .cover:aux | 180.0° …`. Nil for other lines.
    public static func primary(inLogLine line: String) -> DuoPanel? {
        guard line.contains("DisplayContentMode") else { return nil }
        if line.contains(".inner:pri") { return .inner }
        if line.contains(".cover:pri") { return .cover }
        return nil
    }

    /// Quarter turns counterclockwise that stand this screen's picture upright, from
    /// `simctl io enumerate`. The framebuffer stays portrait; in landscape the picture inside it
    /// lies on its side. The inner screen's home screen is "Landscape Left", and its picture
    /// stands up after three quarter turns (one clockwise).
    public static func turns(inEnumeration text: String) -> [DuoPanel: Int] {
        var result: [DuoPanel: Int] = [:]
        for block in text.components(separatedBy: "\n    (").dropFirst() {
            guard block.contains("Screen Type: Integrated") else { continue }
            func value(_ key: String) -> String? {
                block.components(separatedBy: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix(key + ":") }
                    .map { $0.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces) }
            }
            let panel: DuoPanel
            switch value("Device Name") {
            case "primary": panel = .cover
            case "primary-1": panel = .inner
            default: continue
            }
            switch value("UI Orientation") {
            case "Landscape Left": result[panel] = 3
            case "Landscape Right": result[panel] = 1
            case "Portrait Upside Down": result[panel] = 2
            case "Portrait": result[panel] = 0
            default: continue
            }
        }
        return result
    }

    /// Maps a point on the upright picture (0...1 each way) back to the framebuffer, when the
    /// upright picture is the framebuffer turned `turns` quarter turns counterclockwise.
    public static func framebufferPoint(x: Double, y: Double, turns: Int) -> (x: Double, y: Double) {
        switch ((turns % 4) + 4) % 4 {
        case 1: return (1 - y, x)
        case 2: return (1 - x, 1 - y)
        case 3: return (y, 1 - x)
        default: return (x, y)
        }
    }

    /// Maps an edge of the upright picture to the framebuffer's, like `framebufferPoint`.
    /// Edges are Indigo's: 0 none, 1 left, 2 top, 3 bottom, 4 right.
    public static func framebufferEdge(_ edge: UInt32, turns: Int) -> UInt32 {
        let middles: [UInt32: (Double, Double)] = [1: (0, 0.5), 2: (0.5, 0), 3: (0.5, 1), 4: (1, 0.5)]
        guard let (x, y) = middles[edge] else { return edge }
        let point = framebufferPoint(x: x, y: y, turns: turns)
        if point.x == 0 { return 1 }
        if point.y == 0 { return 2 }
        if point.y == 1 { return 3 }
        return 4
    }

    /// Whether a device type is the Duo, by its name or identifier.
    public static func isDuo(deviceType: String) -> Bool {
        deviceType.lowercased().filter(\.isLetter).contains("iphoneduo")
    }
}

/// The poses simpane offers, with Xcode Device Hub's hinge angles.
public enum FoldPose: String, CaseIterable, Sendable {
    case closed, book, open

    public var degrees: Double {
        switch self {
        case .closed: 0
        case .book: 130
        case .open: 180
        }
    }

    /// The screen in use at this angle until SpringBoard says otherwise: past 90° the inner one.
    public var panel: DuoPanel { degrees >= 90 ? .inner : .cover }

    public var displayName: String {
        switch self {
        case .closed: "Closed"
        case .book: "Half open"
        case .open: "Open flat"
        }
    }

    /// The next pose the Fold tool moves to.
    public var next: FoldPose {
        switch self {
        case .closed: .open
        case .open: .book
        case .book: .closed
        }
    }
}
