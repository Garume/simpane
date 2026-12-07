import XCTest
@testable import EmuBridge

final class BareRunTests: XCTestCase {
    /// avdslim (and so SimFleet) starts the emulator like this: no -grpc, so no discovery file.
    func testQemuCommandLine() {
        let arguments = ["/opt/homebrew/share/android-commandlinetools/emulator/qemu/darwin-aarch64/qemu-system-aarch64-headless",
                         "-avd", "laskoi_pixel_8_api35", "-memory", "2048", "-gpu", "host", "-no-window", "-port", "5554", "-no-snapshot-load"]
        XCTAssertEqual(EmulatorRuntime.bareRun(pid: 42, arguments: arguments), EmulatorInfo.BareRun(avd: "laskoi_pixel_8_api35", pid: 42, consolePort: 5554))
        XCTAssertEqual(EmulatorRuntime.bareRun(pid: 42, arguments: Array(arguments.prefix(3)))?.consolePort, nil)
    }

    func testOnlyQemuCounts() {
        XCTAssertNil(EmulatorRuntime.bareRun(pid: 1, arguments: ["/sdk/emulator/emulator", "-avd", "Pixel"]))
        XCTAssertNil(EmulatorRuntime.bareRun(pid: 1, arguments: ["/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64", "-avd"]))
    }

    /// KERN_PROCARGS2: argc, the executable path, padding, then the arguments, then the environment.
    func testProcessArguments() {
        var buffer = withUnsafeBytes(of: Int32(3)) { Array($0) }
        buffer += Array("/bin/qemu".utf8) + [0, 0, 0]
        for argument in ["/bin/qemu", "-avd", "Pixel"] { buffer += Array(argument.utf8) + [0] }
        buffer += Array("HOME=/Users/me".utf8) + [0]
        XCTAssertEqual(Processes.parse(buffer), ["/bin/qemu", "-avd", "Pixel"])
        XCTAssertNil(Processes.parse(Array(buffer.prefix(20))))
    }
}
