import CoreGraphics
import EmuBridge
import Foundation
import SimBridge
import SimpaneCore

// What the viewer needs from a device, whatever runs it: an iOS Simulator (IOSDevice) or an
// Android emulator (AndroidDevice). The viewer, the renderer and the commands use only these.

enum Platform: String, Sendable {
    case ios, android
    var deviceWord: String { self == .ios ? "simulator" : "emulator" }
}

struct DeviceInfo: Equatable, Sendable {
    let platform: Platform
    /// A simulator's UDID, or an AVD's name.
    let id: String
    let name: String
    let state: String
    let deviceType: String
    let runtime: String
    /// The screen in pixels as the device is set up (portrait), and its pixels per point (iOS) or per dp (Android). Zero when unknown.
    let pixelWidth: Int, pixelHeight: Int
    let scale: Double
    var isBooted: Bool { state == "Booted" }
    /// Shut down, or on its way there: nothing will come back until someone starts it.
    var isOff: Bool { state == "Shutdown" || state == "Shutting Down" }
    /// Unique across platforms: a simulator's UDID, or android:AVD. Also what `simpane view` accepts.
    var configKey: String { platform == .ios ? id : "android:\(id)" }

    init(_ simulator: SimulatorInfo) {
        platform = .ios; id = simulator.udid; name = simulator.name; state = simulator.state
        deviceType = simulator.deviceType; runtime = simulator.runtime
        pixelWidth = simulator.pixelWidth; pixelHeight = simulator.pixelHeight; scale = simulator.scale
    }
    init(_ emulator: EmulatorInfo) {
        platform = .android; id = emulator.avd; name = emulator.name; state = emulator.isRunning ? "Booted" : "Shutdown"
        deviceType = emulator.deviceType; runtime = emulator.runtime
        pixelWidth = emulator.pixelWidth; pixelHeight = emulator.pixelHeight; scale = emulator.scale
    }

    /// The device itself, for this platform.
    func open() -> Device { platform == .ios ? IOSDevice(self) : AndroidDevice(self) }
}

enum Devices {
    /// Every simulator and AVD, booted ones first.
    static func all() -> [DeviceInfo] {
        let list = SimRuntime.simulators().map(DeviceInfo.init) + EmulatorRuntime.emulators().map(DeviceInfo.init)
        return list.sorted { ($0.isBooted ? 0 : 1, $0.platform == .ios ? 0 : 1, $0.name) < ($1.isBooted ? 0 : 1, $1.platform == .ios ? 0 : 1, $1.name) }
    }
    static func booted() -> [DeviceInfo] { all().filter(\.isBooted) }
    static func find(key: String) -> DeviceInfo? {
        key.hasPrefix("android:") ? find(.android, id: String(key.dropFirst(8))) : find(.ios, id: key)
    }
    static func find(_ platform: Platform, id: String) -> DeviceInfo? {
        switch platform {
        case .ios: return SimRuntime.simulator(udid: id).map(DeviceInfo.init)
        case .android: return EmulatorRuntime.emulator(avd: id).map(DeviceInfo.init)
        }
    }
}

// MARK: Screen

/// One frame, readable in place for the duration of `ScreenFeed.withFrame`.
struct FrameAccess {
    enum Layout { case bgra(CGColorSpace), rgba }
    let base: UnsafeRawPointer
    let width: Int, height: Int, bytesPerRow: Int
    let layout: Layout
    /// Changes when the pixels change. Read again after converting: a different value means the frame was redrawn meanwhile.
    let stamp: () -> UInt64
}

struct ScreenCounters: Sendable {
    /// Frame notifications received, and how many brought new pixels (at once or on a re-check).
    var notified = 0, changed = 0, rechecks = 0
}

/// The device's screen as it changes. It reconnects by itself when the device goes away and comes back.
protocol ScreenFeed: AnyObject, Sendable {
    /// New pixels. Called on a background queue; do no work here, just wake the reader.
    var onChange: (@Sendable () -> Void)? { get set }
    /// Connected (nil) or not, with the reason. Called on a background queue.
    var onState: (@Sendable (String?) -> Void)? { get set }
    func start()
    func stop()
    var hasFrame: Bool { get }
    /// Calls `body` with the current frame, or returns nil when there is none.
    func withFrame<T>(_ body: (FrameAccess) throws -> T) rethrows -> T?
    func snapshotCounters() -> ScreenCounters
    /// How large the screen is drawn, in pixels. A feed that can scale on the device side sends frames that size.
    func setDisplaySize(width: Int, height: Int)
}

// MARK: Input

/// Touches and keys, sent straight to the device. Safe to call from any thread.
protocol DeviceInput: AnyObject, Sendable {
    /// `x` and `y` are 0...1 across the screen as shown. A move is a "down" at a new position.
    @discardableResult func touch(down: Bool, x: Double, y: Double, edge: UInt32) -> Bool
    /// A USB HID keyboard usage (page 7).
    @discardableResult func key(usage: UInt32, down: Bool) -> Bool
    /// The device was restarted: drop any connection and make a new one on the next event.
    func reconnect()
    /// Puts text on the device's clipboard, for pasting.
    func setPasteboard(_ text: String) throws
    /// The modifier that pastes with V: ⌘ on iOS, Ctrl on Android.
    var pasteModifier: UInt32 { get }
}

// MARK: Device

/// The device's own buttons, beside the screen.
enum DeviceButton: Sendable { case home, lock, back, overview }

/// A recording in progress. `stop` finishes the file and blocks until it is written.
protocol ScreenRecording: AnyObject {
    var started: Date { get }
    var movie: URL { get }
    @discardableResult func stop(timeout: Double) -> Bool
}

/// Everything the viewer can ask of a device besides its screen and input. Blocking calls run off the main thread.
protocol Device: AnyObject {
    var info: DeviceInfo { get }
    var platform: Platform { get }
    func makeScreen() -> ScreenFeed
    /// Nil with a reason when this device cannot take input.
    func makeInput() -> Result<DeviceInput, Failure>
    /// The buttons the side bar offers under DEVICE.
    var buttons: [Viewer.Action] { get }
    /// Presses a device button. Blocks only briefly.
    func press(_ button: DeviceButton, input: DeviceInput)
    /// iOS can ignore the Home button; when nothing moved after it, this brings the home screen forward. Blocks.
    func homeFallback()
    var homeNeedsCheck: Bool { get }
    /// What the developer tools send: React Native's reload and developer menu.
    func reload(_ typist: Typist)
    func developerMenu(_ typist: Typist) throws
    var tools: Set<Viewer.Tool> { get }

    func isDark() throws -> Bool?
    func setDark(_ dark: Bool) throws
    func statusBarIsClean() throws -> Bool?
    func setStatusBar(clean: Bool) throws
    func textSize() throws -> String
    /// Returns the new size's name.
    func changeTextSize(larger: Bool) throws -> String
    func setLocation(latitude: Double, longitude: Double) throws
    func clearLocation() throws
    func shake() throws
    func sendTestNotification(app: String?) throws -> String
    func setPermissions(app: String, grant: Bool) throws -> String
    func screenshot(to url: URL) throws
    func startRecording() throws -> ScreenRecording
    /// The extension recordings get: mov for iOS, mp4 for Android.
    var movieExtension: String { get }
    func logTail(app: String?) throws -> LogTail
    /// Typing ASCII as key presses needs this layout on the device side; nil means the Mac's own.
    var keyboardLayout: KeyboardLayout? { get }
    /// Re-reads the device's description (its state after a reboot, or a rotated screen).
    func refreshedInfo() -> DeviceInfo?
    /// Starts a device that is off. Returns once it is on its way; the screen connects by itself when it is up.
    func boot() throws
}

extension ScreenRecording {
    @discardableResult func stop() -> Bool { stop(timeout: 15) }
}
