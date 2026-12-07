import Foundation

// HPACK (RFC 7541), as much as a gRPC client needs: a full decoder for what the server sends,
// and an encoder that writes every header as a plain literal.

struct HPACKError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Decodes header blocks. One per connection: it keeps the dynamic table between blocks.
struct HPACKDecoder {
    private var table: [(name: String, value: String)] = []
    private var tableSize = 0
    /// What we advertised in SETTINGS_HEADER_TABLE_SIZE (the default).
    var maxTableSize = 4096

    mutating func decode(_ block: Data) throws -> [(name: String, value: String)] {
        let bytes = [UInt8](block)
        var index = 0, headers: [(String, String)] = []
        while index < bytes.count {
            let first = bytes[index]
            if first & 0x80 != 0 {
                // Indexed header field.
                let position = try Self.integer(bytes, &index, prefix: 7)
                headers.append(try entry(position))
            } else if first & 0x40 != 0 {
                // Literal with incremental indexing.
                let header = try literal(bytes, &index, prefix: 6)
                headers.append(header); insert(header)
            } else if first & 0x20 != 0 {
                // Dynamic table size update.
                let size = try Self.integer(bytes, &index, prefix: 5)
                guard size <= maxTableSize else { throw HPACKError("table size \(size) over the limit") }
                maxTableSize = size; evict()
            } else {
                // Literal without indexing (0000) or never indexed (0001).
                headers.append(try literal(bytes, &index, prefix: 4))
            }
        }
        return headers
    }

    private func entry(_ position: Int) throws -> (name: String, value: String) {
        if position >= 1, position <= Self.staticTable.count { return Self.staticTable[position - 1] }
        let dynamic = position - Self.staticTable.count - 1
        guard dynamic >= 0, dynamic < table.count else { throw HPACKError("no header at index \(position)") }
        return table[dynamic]
    }

    private func literal(_ bytes: [UInt8], _ index: inout Int, prefix: Int) throws -> (name: String, value: String) {
        let nameIndex = try Self.integer(bytes, &index, prefix: prefix)
        let name = nameIndex > 0 ? try entry(nameIndex).name : try Self.string(bytes, &index)
        return (name, try Self.string(bytes, &index))
    }

    private mutating func insert(_ header: (name: String, value: String)) {
        let size = header.name.utf8.count + header.value.utf8.count + 32
        table.insert(header, at: 0); tableSize += size
        evict()
    }
    private mutating func evict() {
        while tableSize > maxTableSize, let last = table.popLast() {
            tableSize -= last.name.utf8.count + last.value.utf8.count + 32
        }
    }

    static func integer(_ bytes: [UInt8], _ index: inout Int, prefix: Int) throws -> Int {
        guard index < bytes.count else { throw HPACKError("truncated integer") }
        let mask = (1 << prefix) - 1
        var value = Int(bytes[index]) & mask
        index += 1
        guard value == mask else { return value }
        var shift = 0
        while true {
            guard index < bytes.count, shift < 28 else { throw HPACKError("bad integer") }
            let byte = bytes[index]; index += 1
            value += Int(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
    }

    static func string(_ bytes: [UInt8], _ index: inout Int) throws -> String {
        guard index < bytes.count else { throw HPACKError("truncated string") }
        let huffman = bytes[index] & 0x80 != 0
        let length = try integer(bytes, &index, prefix: 7)
        guard length >= 0, index + length <= bytes.count else { throw HPACKError("truncated string") }
        let raw = Array(bytes[index..<(index + length)]); index += length
        return String(decoding: huffman ? try Huffman.decode(raw) : raw, as: UTF8.self)
    }

    static let staticTable: [(name: String, value: String)] = [
    (":authority", ""), (":method", "GET"), (":method", "POST"), (":path", "/"),
    (":path", "/index.html"), (":scheme", "http"), (":scheme", "https"), (":status", "200"),
    (":status", "204"), (":status", "206"), (":status", "304"), (":status", "400"),
    (":status", "404"), (":status", "500"), ("accept-charset", ""), ("accept-encoding", "gzip, deflate"),
    ("accept-language", ""), ("accept-ranges", ""), ("accept", ""), ("access-control-allow-origin", ""),
    ("age", ""), ("allow", ""), ("authorization", ""), ("cache-control", ""),
    ("content-disposition", ""), ("content-encoding", ""), ("content-language", ""), ("content-length", ""),
    ("content-location", ""), ("content-range", ""), ("content-type", ""), ("cookie", ""),
    ("date", ""), ("etag", ""), ("expect", ""), ("expires", ""),
    ("from", ""), ("host", ""), ("if-match", ""), ("if-modified-since", ""),
    ("if-none-match", ""), ("if-range", ""), ("if-unmodified-since", ""), ("last-modified", ""),
    ("link", ""), ("location", ""), ("max-forwards", ""), ("proxy-authenticate", ""),
    ("proxy-authorization", ""), ("range", ""), ("referer", ""), ("refresh", ""),
    ("retry-after", ""), ("server", ""), ("set-cookie", ""), ("strict-transport-security", ""),
    ("transfer-encoding", ""), ("user-agent", ""), ("vary", ""), ("via", ""),
    ("www-authenticate", ""),
    ]
}

/// Writes header blocks as literals without indexing, so the encoder needs no state.
enum HPACKEncoder {
    static func encode(_ headers: [(name: String, value: String)]) -> Data {
        var out = Data()
        for (name, value) in headers {
            out.append(0x00)
            string(name, into: &out); string(value, into: &out)
        }
        return out
    }
    private static func string(_ text: String, into out: inout Data) {
        let bytes = Array(text.utf8)
        integer(bytes.count, prefix: 7, flags: 0, into: &out)
        out.append(contentsOf: bytes)
    }
    static func integer(_ value: Int, prefix: Int, flags: UInt8, into out: inout Data) {
        let mask = (1 << prefix) - 1
        if value < mask { out.append(flags | UInt8(value)); return }
        out.append(flags | UInt8(mask))
        var rest = value - mask
        while rest >= 128 { out.append(UInt8(rest & 0x7f) | 0x80); rest >>= 7 }
        out.append(UInt8(rest))
    }
}

/// The static Huffman code of RFC 7541 Appendix B.
enum Huffman {
    /// A binary tree over the codes: each node is two child indices, or a negative symbol (-1 - symbol).
    private static let tree: [(Int32, Int32)] = {
        var nodes: [(Int32, Int32)] = [(0, 0)]
        for (symbol, entry) in codes.enumerated() {
            var node = 0
            for bit in stride(from: entry.length - 1, through: 0, by: -1) {
                let one = (entry.code >> UInt32(bit)) & 1 == 1
                if bit == 0 {
                    if one { nodes[node].1 = Int32(-1 - symbol) } else { nodes[node].0 = Int32(-1 - symbol) }
                    break
                }
                let next = one ? nodes[node].1 : nodes[node].0
                if next > 0 { node = Int(next); continue }
                nodes.append((0, 0))
                let created = Int32(nodes.count - 1)
                if one { nodes[node].1 = created } else { nodes[node].0 = created }
                node = Int(created)
            }
        }
        return nodes
    }()

    static func decode(_ input: [UInt8]) throws -> [UInt8] {
        let tree = Self.tree
        var output: [UInt8] = [], node = 0, depth = 0, ones = true
        for byte in input {
            for bit in stride(from: 7, through: 0, by: -1) {
                let one = (byte >> UInt8(bit)) & 1 == 1
                let next = one ? tree[node].1 : tree[node].0
                depth += 1; ones = ones && one
                if next < 0 {
                    let symbol = Int(-1 - next)
                    guard symbol < 256 else { throw HPACKError("EOS in a Huffman string") }
                    output.append(UInt8(symbol)); node = 0; depth = 0; ones = true
                } else if next == 0 {
                    throw HPACKError("bad Huffman code")
                } else { node = Int(next) }
            }
        }
        // Padding is the high bits of EOS: all ones, shorter than a byte.
        guard depth < 8, ones else { throw HPACKError("bad Huffman padding") }
        return output
    }

    static let codes: [(code: UInt32, length: Int)] = [
    (0x1ff8, 13), (0x7fffd8, 23), (0xfffffe2, 28), (0xfffffe3, 28), (0xfffffe4, 28), (0xfffffe5, 28),
    (0xfffffe6, 28), (0xfffffe7, 28), (0xfffffe8, 28), (0xffffea, 24), (0x3ffffffc, 30), (0xfffffe9, 28),
    (0xfffffea, 28), (0x3ffffffd, 30), (0xfffffeb, 28), (0xfffffec, 28), (0xfffffed, 28), (0xfffffee, 28),
    (0xfffffef, 28), (0xffffff0, 28), (0xffffff1, 28), (0xffffff2, 28), (0x3ffffffe, 30), (0xffffff3, 28),
    (0xffffff4, 28), (0xffffff5, 28), (0xffffff6, 28), (0xffffff7, 28), (0xffffff8, 28), (0xffffff9, 28),
    (0xffffffa, 28), (0xffffffb, 28), (0x14, 6), (0x3f8, 10), (0x3f9, 10), (0xffa, 12),
    (0x1ff9, 13), (0x15, 6), (0xf8, 8), (0x7fa, 11), (0x3fa, 10), (0x3fb, 10),
    (0xf9, 8), (0x7fb, 11), (0xfa, 8), (0x16, 6), (0x17, 6), (0x18, 6),
    (0x0, 5), (0x1, 5), (0x2, 5), (0x19, 6), (0x1a, 6), (0x1b, 6),
    (0x1c, 6), (0x1d, 6), (0x1e, 6), (0x1f, 6), (0x5c, 7), (0xfb, 8),
    (0x7ffc, 15), (0x20, 6), (0xffb, 12), (0x3fc, 10), (0x1ffa, 13), (0x21, 6),
    (0x5d, 7), (0x5e, 7), (0x5f, 7), (0x60, 7), (0x61, 7), (0x62, 7),
    (0x63, 7), (0x64, 7), (0x65, 7), (0x66, 7), (0x67, 7), (0x68, 7),
    (0x69, 7), (0x6a, 7), (0x6b, 7), (0x6c, 7), (0x6d, 7), (0x6e, 7),
    (0x6f, 7), (0x70, 7), (0x71, 7), (0x72, 7), (0xfc, 8), (0x73, 7),
    (0xfd, 8), (0x1ffb, 13), (0x7fff0, 19), (0x1ffc, 13), (0x3ffc, 14), (0x22, 6),
    (0x7ffd, 15), (0x3, 5), (0x23, 6), (0x4, 5), (0x24, 6), (0x5, 5),
    (0x25, 6), (0x26, 6), (0x27, 6), (0x6, 5), (0x74, 7), (0x75, 7),
    (0x28, 6), (0x29, 6), (0x2a, 6), (0x7, 5), (0x2b, 6), (0x76, 7),
    (0x2c, 6), (0x8, 5), (0x9, 5), (0x2d, 6), (0x77, 7), (0x78, 7),
    (0x79, 7), (0x7a, 7), (0x7b, 7), (0x7ffe, 15), (0x7fc, 11), (0x3ffd, 14),
    (0x1ffd, 13), (0xffffffc, 28), (0xfffe6, 20), (0x3fffd2, 22), (0xfffe7, 20), (0xfffe8, 20),
    (0x3fffd3, 22), (0x3fffd4, 22), (0x3fffd5, 22), (0x7fffd9, 23), (0x3fffd6, 22), (0x7fffda, 23),
    (0x7fffdb, 23), (0x7fffdc, 23), (0x7fffdd, 23), (0x7fffde, 23), (0xffffeb, 24), (0x7fffdf, 23),
    (0xffffec, 24), (0xffffed, 24), (0x3fffd7, 22), (0x7fffe0, 23), (0xffffee, 24), (0x7fffe1, 23),
    (0x7fffe2, 23), (0x7fffe3, 23), (0x7fffe4, 23), (0x1fffdc, 21), (0x3fffd8, 22), (0x7fffe5, 23),
    (0x3fffd9, 22), (0x7fffe6, 23), (0x7fffe7, 23), (0xffffef, 24), (0x3fffda, 22), (0x1fffdd, 21),
    (0xfffe9, 20), (0x3fffdb, 22), (0x3fffdc, 22), (0x7fffe8, 23), (0x7fffe9, 23), (0x1fffde, 21),
    (0x7fffea, 23), (0x3fffdd, 22), (0x3fffde, 22), (0xfffff0, 24), (0x1fffdf, 21), (0x3fffdf, 22),
    (0x7fffeb, 23), (0x7fffec, 23), (0x1fffe0, 21), (0x1fffe1, 21), (0x3fffe0, 22), (0x1fffe2, 21),
    (0x7fffed, 23), (0x3fffe1, 22), (0x7fffee, 23), (0x7fffef, 23), (0xfffea, 20), (0x3fffe2, 22),
    (0x3fffe3, 22), (0x3fffe4, 22), (0x7ffff0, 23), (0x3fffe5, 22), (0x3fffe6, 22), (0x7ffff1, 23),
    (0x3ffffe0, 26), (0x3ffffe1, 26), (0xfffeb, 20), (0x7fff1, 19), (0x3fffe7, 22), (0x7ffff2, 23),
    (0x3fffe8, 22), (0x1ffffec, 25), (0x3ffffe2, 26), (0x3ffffe3, 26), (0x3ffffe4, 26), (0x7ffffde, 27),
    (0x7ffffdf, 27), (0x3ffffe5, 26), (0xfffff1, 24), (0x1ffffed, 25), (0x7fff2, 19), (0x1fffe3, 21),
    (0x3ffffe6, 26), (0x7ffffe0, 27), (0x7ffffe1, 27), (0x3ffffe7, 26), (0x7ffffe2, 27), (0xfffff2, 24),
    (0x1fffe4, 21), (0x1fffe5, 21), (0x3ffffe8, 26), (0x3ffffe9, 26), (0xffffffd, 28), (0x7ffffe3, 27),
    (0x7ffffe4, 27), (0x7ffffe5, 27), (0xfffec, 20), (0xfffff3, 24), (0xfffed, 20), (0x1fffe6, 21),
    (0x3fffe9, 22), (0x1fffe7, 21), (0x1fffe8, 21), (0x7ffff3, 23), (0x3fffea, 22), (0x3fffeb, 22),
    (0x1ffffee, 25), (0x1ffffef, 25), (0xfffff4, 24), (0xfffff5, 24), (0x3ffffea, 26), (0x7ffff4, 23),
    (0x3ffffeb, 26), (0x7ffffe6, 27), (0x3ffffec, 26), (0x3ffffed, 26), (0x7ffffe7, 27), (0x7ffffe8, 27),
    (0x7ffffe9, 27), (0x7ffffea, 27), (0x7ffffeb, 27), (0xffffffe, 28), (0x7ffffec, 27), (0x7ffffed, 27),
    (0x7ffffee, 27), (0x7ffffef, 27), (0x7fffff0, 27), (0x3ffffee, 26), (0x3fffffff, 30)
    ]
}
