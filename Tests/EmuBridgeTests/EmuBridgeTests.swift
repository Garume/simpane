import XCTest
@testable import EmuBridge

final class HPACKTests: XCTestCase {
    private func bytes(_ hex: String) -> Data {
        let clean = hex.filter(\.isHexDigit)
        return Data(stride(from: 0, to: clean.count, by: 2).map { i in
            UInt8(clean[clean.index(clean.startIndex, offsetBy: i)...clean.index(clean.startIndex, offsetBy: i + 1)], radix: 16)!
        })
    }

    /// RFC 7541 C.4: three requests with Huffman coding, sharing one dynamic table.
    func testRequestsWithHuffmanCoding() throws {
        var decoder = HPACKDecoder()
        let first = try decoder.decode(bytes("8286 8441 8cf1 e3c2 e5f2 3a6b a0ab 90f4 ff"))
        XCTAssertEqual(first.map { "\($0.name): \($0.value)" }, [":method: GET", ":scheme: http", ":path: /", ":authority: www.example.com"])
        let second = try decoder.decode(bytes("8286 84be 5886 a8eb 1064 9cbf"))
        XCTAssertEqual(second.map { "\($0.name): \($0.value)" }, [":method: GET", ":scheme: http", ":path: /", ":authority: www.example.com", "cache-control: no-cache"])
        let third = try decoder.decode(bytes("8287 85bf 4088 25a8 49e9 5ba9 7d7f 8925 a849 e95b b8e8 b4bf"))
        XCTAssertEqual(third.map { "\($0.name): \($0.value)" }, [":method: GET", ":scheme: https", ":path: /index.html", ":authority: www.example.com", "custom-key: custom-value"])
    }

    /// RFC 7541 C.6.1: a response with Huffman coding that evicts from a 256-byte table.
    func testResponseWithEviction() throws {
        var decoder = HPACKDecoder()
        decoder.maxTableSize = 256
        let headers = try decoder.decode(bytes("4882 6402 5885 aec3 771a 4b61 96d0 7abe 9410 54d4 44a8 2005 9504 0b81 66e0 82a6 2d1b ff6e 919d 29ad 1718 63c7 8f0b 97c8 e9ae 82ae 43d3"))
        XCTAssertEqual(headers.map(\.value), ["302", "private", "Mon, 21 Oct 2013 20:13:21 GMT", "https://www.example.com"])
        let next = try decoder.decode(bytes("4883 640e ffc1 c0bf"))
        XCTAssertEqual(next.map(\.value), ["307", "private", "Mon, 21 Oct 2013 20:13:21 GMT", "https://www.example.com"])
    }

    func testEncodedHeadersDecode() throws {
        let headers = [("grpc-status", "0"), (":path", "/android.emulation.control.EmulatorController/getStatus"), ("x", String(repeating: "y", count: 300))]
        var decoder = HPACKDecoder()
        let decoded = try decoder.decode(HPACKEncoder.encode(headers))
        XCTAssertEqual(decoded.map(\.name), headers.map(\.0))
        XCTAssertEqual(decoded.map(\.value), headers.map(\.1))
    }

    func testRejectsBadHuffmanPadding() {
        // "a" is 00011; padding with zeros is not allowed.
        XCTAssertThrowsError(try Huffman.decode([0b0001_1000]))
        XCTAssertEqual(try Huffman.decode([0b0001_1111]), Array("a".utf8))
    }
}

final class ProtoTests: XCTestCase {
    func testRoundTrip() throws {
        var writer = ProtoWriter()
        writer.int(1, 300); writer.int(2, -1); writer.string(3, "日本"); writer.bool(4, false); writer.double(5, 35.5)
        writer.message(6) { $0.int(1, 7) }
        let fields = try ProtoReader.fields(writer.data)
        XCTAssertEqual(fields.map(\.field), [1, 2, 3, 5, 6])
        XCTAssertEqual(fields[0].value.int, 300)
        XCTAssertEqual(fields[1].value.int, -1)
        XCTAssertEqual(fields[2].value.string, "日本")
        if case .fixed64(let bits) = fields[3].value { XCTAssertEqual(Double(bitPattern: bits), 35.5) } else { XCTFail() }
        XCTAssertEqual(try ProtoReader.fields(fields[4].value.data).first?.value.int, 7)
    }

    func testImageReply() throws {
        var image = ProtoWriter()
        image.message(1) { format in format.int(1, 1); format.message(2) { $0.int(1, 1) }; format.int(3, 2400); format.int(4, 1080) }
        image.int(5, 42); image.int(6, 1_700_000_000_000_000)
        let frame = try EmulatorClient.parseImage(image.data)
        XCTAssertEqual(frame.width, 2400); XCTAssertEqual(frame.height, 1080); XCTAssertEqual(frame.rotation, 1); XCTAssertEqual(frame.sequence, 42)
        XCTAssertTrue(frame.pixels.isEmpty)
    }

    func testTouchLiftsWithZeroPressure() throws {
        let event = try ProtoReader.fields(EmulatorClient.touchEvent(x: 10, y: 20, identifier: 1, pressure: 0))
        let touch = try ProtoReader.fields(try ProtoReader.fields(event[0].value.data)[0].value.data)
        XCTAssertEqual(event[0].field, 2)
        XCTAssertEqual(touch.map(\.field), [1, 2, 3, 7])
    }
}

final class DiscoveryTests: XCTestCase {
    func testNames() {
        XCTAssertEqual(EmulatorRuntime.prettyDevice("pixel_8_pro"), "Pixel 8 Pro")
        XCTAssertEqual(EmulatorRuntime.prettyDevice("pixel_xl"), "Pixel XL")
        XCTAssertEqual(EmulatorRuntime.runtimeName(["image.sysdir.1": "system-images/android-35/google_apis/arm64-v8a/"]), "Android 15 (API 35)")
        XCTAssertEqual(EmulatorRuntime.runtimeName(["image.sysdir.1": "system-images/android-Baklava/google_apis/arm64-v8a/"]), "Android API Baklava")
    }
}
