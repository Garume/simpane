import Foundation

// The handful of protobuf messages simpane exchanges with the emulator, written and read by hand.
// Field numbers follow emulator_controller.proto, which ships with the emulator in emulator/lib.

/// Builds one protobuf message.
struct ProtoWriter {
    private(set) var data = Data()

    mutating func varint(_ value: UInt64) {
        var v = value
        while v >= 0x80 { data.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        data.append(UInt8(v))
    }
    private mutating func tag(_ field: Int, _ wire: Int) { varint(UInt64(field << 3 | wire)) }

    /// int32, uint32, enum and bool fields. Zero is the default and is left out, as proto3 does.
    mutating func int(_ field: Int, _ value: Int) {
        guard value != 0 else { return }
        tag(field, 0)
        // Negative int32 values travel as ten-byte varints.
        varint(UInt64(bitPattern: Int64(value)))
    }
    mutating func bool(_ field: Int, _ value: Bool) { int(field, value ? 1 : 0) }
    mutating func double(_ field: Int, _ value: Double) {
        guard value != 0 else { return }
        tag(field, 1)
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }
    mutating func bytes(_ field: Int, _ value: Data) {
        guard !value.isEmpty else { return }
        tag(field, 2); varint(UInt64(value.count)); data.append(value)
    }
    mutating func string(_ field: Int, _ value: String) { bytes(field, Data(value.utf8)) }
    /// An embedded message, written even when empty so that its presence is known.
    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var inner = ProtoWriter(); build(&inner)
        tag(field, 2); varint(UInt64(inner.data.count)); data.append(inner.data)
    }
}

/// Reads the fields of one protobuf message. Unknown fields are skipped.
struct ProtoReader {
    enum Value { case varint(UInt64), bytes(Data), fixed64(UInt64), fixed32(UInt32) }
    struct Malformed: Error {}

    private let data: Data
    private var offset: Int

    init(_ data: Data) { self.data = data; offset = data.startIndex }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0, shift: UInt64 = 0
        while offset < data.endIndex {
            let byte = data[offset]; offset += 1
            if shift < 64 { result |= UInt64(byte & 0x7f) << shift }
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        throw Malformed()
    }

    /// The next field, or nil at the end.
    mutating func next() throws -> (field: Int, value: Value)? {
        guard offset < data.endIndex else { return nil }
        let key = try readVarint()
        let field = Int(key >> 3)
        switch key & 7 {
        case 0: return (field, .varint(try readVarint()))
        case 1:
            guard data.endIndex - offset >= 8 else { throw Malformed() }
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(data[offset + i]) << (8 * UInt64(i)) }
            offset += 8; return (field, .fixed64(value))
        case 2:
            let length = Int(try readVarint())
            guard length >= 0, data.endIndex - offset >= length else { throw Malformed() }
            let value = data.subdata(in: offset..<(offset + length)); offset += length
            return (field, .bytes(value))
        case 5:
            guard data.endIndex - offset >= 4 else { throw Malformed() }
            var value: UInt32 = 0
            for i in 0..<4 { value |= UInt32(data[offset + i]) << (8 * UInt32(i)) }
            offset += 4; return (field, .fixed32(value))
        default: throw Malformed()
        }
    }

    /// Every field, in order.
    static func fields(_ data: Data) throws -> [(field: Int, value: Value)] {
        var reader = ProtoReader(data), all: [(Int, Value)] = []
        while let next = try reader.next() { all.append(next) }
        return all
    }
}

extension ProtoReader.Value {
    var int: Int { if case .varint(let v) = self { return Int(truncatingIfNeeded: Int64(bitPattern: v)) }; return 0 }
    var uint64: UInt64 { if case .varint(let v) = self { return v }; return 0 }
    var data: Data { if case .bytes(let d) = self { return d }; return Data() }
    var string: String { String(decoding: data, as: UTF8.self) }
}
