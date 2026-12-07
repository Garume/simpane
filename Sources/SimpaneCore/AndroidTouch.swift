import Foundation

public enum AndroidTouch {
    /// The emulator takes touches in the display's native, portrait pixels, while frames come turned to match the device.
    /// `x` and `y` are 0...1 across the frame as shown; `rotation` is the frame's (0 portrait, 1 the phone's top on the left, 3 on the right).
    public static func nativePoint(x u: Double, y v: Double, rotation: Int, native: (width: Int, height: Int)) -> (x: Int, y: Int) {
        let w = Double(native.width), h = Double(native.height)
        let u = min(1, max(0, u)), v = min(1, max(0, v))
        let (nx, ny): (Double, Double)
        switch rotation {
        case 1: (nx, ny) = ((1 - v) * w, u * h)
        case 2: (nx, ny) = ((1 - u) * w, (1 - v) * h)
        case 3: (nx, ny) = (v * w, (1 - u) * h)
        default: (nx, ny) = (u * w, v * h)
        }
        return (min(native.width - 1, max(0, Int(nx))), min(native.height - 1, max(0, Int(ny))))
    }
}
