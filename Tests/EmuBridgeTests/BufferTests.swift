import Darwin
import XCTest
@testable import EmuBridge

final class BufferTests: XCTestCase {
    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.phys_footprint)
    }

    /// A receive buffer that has 160 MiB go through it, read as it comes, must not keep what it read.
    /// With removeFirst it grew by the whole 160 MiB.
    func testDroppedBytesAreReleased() {
        let chunk = [UInt8](repeating: 7, count: 65_536)
        var buffer = Data()
        let before = footprint()
        for _ in 0..<2560 {
            buffer.append(contentsOf: chunk)
            buffer.dropFront(buffer.count - 100)
        }
        XCTAssertEqual(buffer.count, 100)
        XCTAssertLessThan(footprint() - before, 16 << 20)
    }

    func testDropFrontKeepsTheRest() {
        var buffer = Data([1, 2, 3, 4, 5])
        buffer.dropFront(2)
        XCTAssertEqual(buffer, Data([3, 4, 5]))
        XCTAssertEqual(buffer.startIndex, 0)
        buffer.dropFront(3)
        XCTAssertTrue(buffer.isEmpty)
    }
}
