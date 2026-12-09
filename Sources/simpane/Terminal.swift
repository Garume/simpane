import CShim
import Foundation
import SimpaneCore

/// Serialises everything written to the terminal: the render thread and the UI thread both write.
final class TerminalWriter: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private let descriptor: Int32
    init(descriptor: Int32 = 1) { self.descriptor = descriptor }

    /// Keeps other threads' writes out until `body` returns, so a synchronized update is not split by one.
    func exclusively<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    func write(_ string: String) {
        guard !string.isEmpty else { return }
        var bytes = Array(string.utf8)
        lock.lock(); defer { lock.unlock() }
        bytes.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 { offset += written }
                else if errno != EINTR && errno != EAGAIN { return }
            }
        }
    }
}

/// Metrics shared between threads.
final class MetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var metrics = Metrics()
    func update(_ body: (inout Metrics) -> Void) { lock.lock(); body(&metrics); lock.unlock() }
    func snapshot() -> Metrics { lock.withLock { metrics } }
}

/// Kitty graphics protocol commands, for images passed through shared memory.
enum KittyGraphics {
    /// Deletes image `id` and its placements, quietly.
    static func delete(id: Int) -> String { "\u{1b}_Ga=d,d=I,i=\(id),q=2\u{1b}\\" }
    /// Shows `width` × `height` RGBA pixels from the shared memory object `name` as image `id` at a cell,
    /// offset by pixels inside it. The cursor does not move (C=1). Quiet ones get no reply.
    static func transmit(name: String, width: Int, height: Int, id: Int, z: Int, quiet: Bool, at place: (column: Int, row: Int, offsetX: Int, offsetY: Int)) -> String {
        let offset = (place.offsetX > 0 ? ",X=\(place.offsetX)" : "") + (place.offsetY > 0 ? ",Y=\(place.offsetY)" : "")
        return "\u{1b}[\(place.row);\(place.column)H\u{1b}_Ga=T,f=32,t=s,s=\(width),v=\(height),S=\(width * height * 4),i=\(id),p=1\(offset),C=1,z=\(z)\(quiet ? ",q=2" : "");" +
            Data(name.utf8).base64EncodedString() + "\u{1b}\\"
    }
}

/// POSIX shared memory for images. The terminal unlinks an object once it has read it.
enum SharedMemory {
    /// A new object of `size` bytes, mapped for writing, or nil.
    static func create(name: String, size: Int) -> UnsafeMutableRawPointer? {
        let descriptor = sp_shm_create(name, size)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard let memory = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0), memory != MAP_FAILED else { sp_shm_unlink(name); return nil }
        return memory
    }
}
