import Foundation

/// A gRPC failure: a status from the server, or the connection going away.
public struct GRPCError: Error, CustomStringConvertible {
    public let code: Int
    public let message: String
    public var description: String { message.isEmpty ? "gRPC status \(code)" : message }
    static func unavailable(_ message: String) -> GRPCError { GRPCError(code: 14, message: message) }
    static let cancelled = GRPCError(code: 1, message: "cancelled")
}

/// A gRPC client for one plaintext HTTP/2 connection to localhost, as the emulator offers.
///
/// Just enough of HTTP/2 (RFC 9113) for gRPC: streams, flow control both ways, SETTINGS, PING and
/// GOAWAY. No TLS, no compression, no server push. A connection that breaks is replaced on the next call.
public final class GRPCChannel: @unchecked Sendable {
    /// One call. For streams, `send` and `finish` write request messages; `cancel` ends it from our side.
    public final class Call: @unchecked Sendable {
        fileprivate weak var connection: Connection?
        fileprivate let id: UInt32
        fileprivate init(connection: Connection, id: UInt32) { self.connection = connection; self.id = id }
        public func send(_ message: Data) throws {
            guard let connection else { throw GRPCError.unavailable("Not connected to the emulator") }
            try connection.sendMessage(message, stream: id, end: false)
        }
        public func finish() { try? connection?.sendEnd(stream: id) }
        public func cancel() { connection?.cancel(stream: id) }
    }

    private let host: String, port: Int
    private let authorization: @Sendable () -> String?
    private let lock = NSLock()
    private var connection: Connection?

    /// `authorization` gives the value of the authorization header for each call, or nil for none.
    public init(host: String = "127.0.0.1", port: Int, authorization: @escaping @Sendable () -> String?) {
        self.host = host; self.port = port; self.authorization = authorization
    }

    deinit { connection?.close() }

    public func close() { lock.withLock { connection?.close(); connection = nil } }

    private func live() throws -> Connection {
        try lock.withLock {
            if let connection, connection.isOpen { return connection }
            let fresh = try Connection(host: host, port: port)
            connection = fresh
            return fresh
        }
    }

    private func headers(_ method: String) -> [(name: String, value: String)] {
        var list = [(":method", "POST"), (":scheme", "http"), (":path", method), (":authority", "\(host):\(port)"),
                    ("content-type", "application/grpc"), ("te", "trailers"), ("user-agent", "simpane")]
        if let value = authorization() { list.append(("authorization", value)) }
        return list
    }

    /// Sends one request and waits for one reply.
    public func unary(_ method: String, _ request: Data, timeout: Double = 10) throws -> Data {
        let connection = try live()
        let result = Locked<Result<Data, Error>?>(nil), reply = Locked<Data?>(nil)
        let done = DispatchSemaphore(value: 0)
        let id = try connection.open(headers: headers(method), onMessage: { data in reply.set(data) }, onEnd: { error in
            result.set(error.map { .failure($0) } ?? .success(reply.get() ?? Data()))
            done.signal()
        })
        try connection.sendMessage(request, stream: id, end: true)
        guard done.wait(timeout: .now() + timeout) == .success else {
            connection.cancel(stream: id)
            throw GRPCError(code: 4, message: "The emulator did not answer \(method.split(separator: "/").last ?? "") in \(Int(timeout)) s")
        }
        return try result.get()!.get()
    }

    /// Sends one request and calls `onMessage` (on the connection's reader thread) for each reply, then `onEnd`.
    public func serverStream(_ method: String, _ request: Data, onMessage: @escaping @Sendable (Data) -> Void,
                             onEnd: @escaping @Sendable (Error?) -> Void) throws -> Call {
        let connection = try live()
        let id = try connection.open(headers: headers(method), onMessage: onMessage, onEnd: onEnd)
        try connection.sendMessage(request, stream: id, end: true)
        return Call(connection: connection, id: id)
    }

    /// Opens a call that takes a stream of requests. `onEnd` runs when the server closes it.
    public func clientStream(_ method: String, onEnd: @escaping @Sendable (Error?) -> Void) throws -> Call {
        let connection = try live()
        let id = try connection.open(headers: headers(method), onMessage: { _ in }, onEnd: onEnd)
        return Call(connection: connection, id: id)
    }
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ new: Value) { lock.withLock { value = new } }
    func update<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

// MARK: - HTTP/2

private enum FrameType: UInt8 { case data = 0, headers = 1, priority = 2, rstStream = 3, settings = 4, pushPromise = 5, ping = 6, goAway = 7, windowUpdate = 8, continuation = 9 }
private enum Flag { static let endStream: UInt8 = 0x1, ack: UInt8 = 0x1, endHeaders: UInt8 = 0x4, padded: UInt8 = 0x8, priority: UInt8 = 0x20 }

private final class Connection: @unchecked Sendable {
    private final class Stream {
        var sendWindow: Int
        var received = Data()
        /// Bytes of DATA taken in since the last WINDOW_UPDATE for this stream.
        var unacknowledged = 0
        var status: Int?, message = ""
        let onMessage: @Sendable (Data) -> Void
        let onEnd: @Sendable (Error?) -> Void
        init(sendWindow: Int, onMessage: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable (Error?) -> Void) {
            self.sendWindow = sendWindow; self.onMessage = onMessage; self.onEnd = onEnd
        }
    }

    private static let ourWindow = 16 << 20
    private let socket: Int32
    private let writeLock = NSLock()
    private let state = NSCondition()
    // Guarded by `state`.
    private var streams: [UInt32: Stream] = [:]
    private var nextID: UInt32 = 1
    private var open = true
    private var connectionSendWindow = 65_535
    private var peerInitialWindow = 65_535
    private var peerMaxFrame = 16_384
    private var connectionUnacknowledged = 0
    // Reader thread only.
    private var decoder = HPACKDecoder()
    private var pendingHeaders: (stream: UInt32, block: Data, endStream: Bool)?

    var isOpen: Bool { state.withLock { open } }

    init(host: String, port: Int) throws {
        socket = try Self.connect(host: host, port: port)
        var preface = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
        // SETTINGS: no push, a large window for each stream. Then widen the connection's window to match.
        var settings = Data()
        for (id, value) in [(UInt16(2), UInt32(0)), (UInt16(4), UInt32(Self.ourWindow))] {
            settings.append(contentsOf: [UInt8(id >> 8), UInt8(id & 0xff)])
            settings.append(contentsOf: Self.be32(value))
        }
        preface.append(Self.frame(.settings, flags: 0, stream: 0, settings))
        preface.append(Self.frame(.windowUpdate, flags: 0, stream: 0, Data(Self.be32(UInt32(Self.ourWindow - 65_535)))))
        try writeAll(preface)
        let thread = Thread { [self] in readLoop() }
        thread.name = "simpane.grpc"; thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit { Darwin.close(socket) }

    func close() {
        shutdown(socket, SHUT_RDWR)
        fail(GRPCError.unavailable("Connection closed"))
    }

    // MARK: Calls

    func open(headers: [(name: String, value: String)], onMessage: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable (Error?) -> Void) throws -> UInt32 {
        let block = HPACKEncoder.encode(headers)
        // Stream ids must reach the wire in increasing order: allocate and write under the write lock.
        return try writeLock.withLock {
            let id: UInt32 = try state.withLock {
                guard open else { throw GRPCError.unavailable("Not connected to the emulator") }
                let id = nextID; nextID += 2
                streams[id] = Stream(sendWindow: peerInitialWindow, onMessage: onMessage, onEnd: onEnd)
                return id
            }
            try writeFramesLocked(.headers, flags: Flag.endHeaders, stream: id, block, continuation: true)
            return id
        }
    }

    func sendMessage(_ message: Data, stream id: UInt32, end: Bool) throws {
        var payload = Data([0]); payload.append(contentsOf: Self.be32(UInt32(message.count))); payload.append(message)
        var offset = 0
        // Sent in pieces as flow control allows; an empty end-of-stream frame needs no window.
        repeat {
            let size: Int = try state.withLock {
                while true {
                    guard open, let stream = streams[id] else { throw GRPCError.unavailable("The call has ended") }
                    let allowed = min(payload.count - offset, connectionSendWindow, stream.sendWindow, peerMaxFrame)
                    if allowed > 0 || payload.count == offset { connectionSendWindow -= allowed; stream.sendWindow -= allowed; return allowed }
                    state.wait()
                }
            }
            let last = offset + size == payload.count
            try writeLock.withLock {
                try writeAllLocked(Self.frame(.data, flags: last && end ? Flag.endStream : 0, stream: id, payload.subdata(in: offset..<(offset + size))))
            }
            offset += size
        } while offset < payload.count
    }

    func sendEnd(stream id: UInt32) throws {
        guard state.withLock({ streams[id] != nil }) else { return }
        try writeLock.withLock { try writeAllLocked(Self.frame(.data, flags: Flag.endStream, stream: id, Data())) }
    }

    func cancel(stream id: UInt32) {
        guard let stream = state.withLock({ streams.removeValue(forKey: id) }) else { return }
        try? writeLock.withLock { try writeAllLocked(Self.frame(.rstStream, flags: 0, stream: id, Data(Self.be32(8)))) }
        stream.onEnd(GRPCError.cancelled)
    }

    // MARK: Reading

    private func readLoop() {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(socket, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[0..<count])
            var consumed = 0
            do {
                while buffer.count - consumed >= 9 {
                    let base = buffer.startIndex + consumed
                    let length = Int(buffer[base]) << 16 | Int(buffer[base + 1]) << 8 | Int(buffer[base + 2])
                    guard buffer.count - consumed >= 9 + length else { break }
                    let type = buffer[base + 3], flags = buffer[base + 4]
                    let stream = (UInt32(buffer[base + 5]) << 24 | UInt32(buffer[base + 6]) << 16 | UInt32(buffer[base + 7]) << 8 | UInt32(buffer[base + 8])) & 0x7fff_ffff
                    let payload = buffer.subdata(in: (base + 9)..<(base + 9 + length))
                    consumed += 9 + length
                    try handle(type: type, flags: flags, stream: stream, payload: payload)
                }
            } catch {
                fail(GRPCError.unavailable("The emulator sent something unexpected: \(error)"))
                shutdown(socket, SHUT_RDWR)
                return
            }
            if consumed > 0 { buffer.dropFront(consumed) }
        }
        fail(GRPCError.unavailable("The emulator closed the connection"))
    }

    private func handle(type raw: UInt8, flags: UInt8, stream: UInt32, payload: Data) throws {
        if let pending = pendingHeaders {
            guard raw == FrameType.continuation.rawValue, stream == pending.stream else { throw HPACKError("expected CONTINUATION") }
            pendingHeaders!.block.append(payload)
            if flags & Flag.endHeaders != 0 { pendingHeaders = nil; try headersComplete(stream: stream, block: pending.block + payload, endStream: pending.endStream) }
            return
        }
        guard let type = FrameType(rawValue: raw) else { return }
        switch type {
        case .data:
            let body = try Self.unpad(payload, flags: flags)
            dataReceived(stream: stream, body: body, wireLength: payload.count, end: flags & Flag.endStream != 0)
        case .headers:
            var block = try Self.unpad(payload, flags: flags)
            if flags & Flag.priority != 0 { guard block.count >= 5 else { throw HPACKError("short HEADERS") }; block = block.dropFirst(5) }
            if flags & Flag.endHeaders != 0 { try headersComplete(stream: stream, block: Data(block), endStream: flags & Flag.endStream != 0) }
            else { pendingHeaders = (stream, Data(block), flags & Flag.endStream != 0) }
        case .rstStream:
            let code = payload.count >= 4 ? Self.readBE32(payload, 0) : 0
            end(stream: stream, error: code == 0 ? nil : GRPCError.unavailable("The emulator reset the call (HTTP/2 error \(code))"))
        case .settings:
            guard flags & Flag.ack == 0 else { return }
            var index = payload.startIndex
            state.withLock {
                while index + 6 <= payload.endIndex {
                    let id = UInt16(payload[index]) << 8 | UInt16(payload[index + 1]), value = Self.readBE32(payload, index + 2 - payload.startIndex)
                    index += 6
                    switch id {
                    case 4:
                        let delta = Int(value) - peerInitialWindow
                        peerInitialWindow = Int(value)
                        for stream in streams.values { stream.sendWindow += delta }
                    case 5: peerMaxFrame = Int(value)
                    default: break
                    }
                }
                state.broadcast()
            }
            try writeLock.withLock { try writeAllLocked(Self.frame(.settings, flags: Flag.ack, stream: 0, Data())) }
        case .ping:
            guard flags & Flag.ack == 0 else { return }
            try writeLock.withLock { try writeAllLocked(Self.frame(.ping, flags: Flag.ack, stream: 0, payload)) }
        case .goAway:
            let code = payload.count >= 8 ? Self.readBE32(payload, 4) : 0
            fail(GRPCError.unavailable("The emulator closed the connection (HTTP/2 error \(code))"))
        case .windowUpdate:
            guard payload.count >= 4 else { return }
            let increment = Int(Self.readBE32(payload, 0) & 0x7fff_ffff)
            state.withLock {
                if stream == 0 { connectionSendWindow += increment } else { streams[stream]?.sendWindow += increment }
                state.broadcast()
            }
        case .priority, .pushPromise, .continuation: break
        }
    }

    private func headersComplete(stream id: UInt32, block: Data, endStream: Bool) throws {
        let headers = try decoder.decode(block)
        var status: Int?, message = ""
        for (name, value) in headers {
            if name == "grpc-status" { status = Int(value) }
            if name == "grpc-message" { message = value.removingPercentEncoding ?? value }
            if name == ":status", value != "200" { status = status ?? 14; message = "HTTP \(value) from the emulator" }
        }
        state.withLock {
            if let stream = streams[id], let status { stream.status = status; stream.message = message }
        }
        if endStream { finishStream(id) }
    }

    private func dataReceived(stream id: UInt32, body: Data, wireLength: Int, end: Bool) {
        var messages: [Data] = [], updates: [(UInt32, Int)] = []
        var target: Stream?
        state.withLock {
            connectionUnacknowledged += wireLength
            if connectionUnacknowledged >= Self.ourWindow / 4 { updates.append((0, connectionUnacknowledged)); connectionUnacknowledged = 0 }
            guard let stream = streams[id] else { return }
            target = stream
            stream.unacknowledged += wireLength
            if !end, stream.unacknowledged >= Self.ourWindow / 4 { updates.append((id, stream.unacknowledged)); stream.unacknowledged = 0 }
            stream.received.append(body)
            // gRPC framing: a compressed flag, a four-byte length, the message.
            while stream.received.count >= 5 {
                let base = stream.received.startIndex
                let length = Int(Self.readBE32(stream.received, 1))
                guard stream.received.count >= 5 + length else { break }
                messages.append(stream.received.subdata(in: (base + 5)..<(base + 5 + length)))
                stream.received.dropFront(5 + length)
            }
        }
        if !updates.isEmpty {
            try? writeLock.withLock {
                for (stream, increment) in updates { try writeAllLocked(Self.frame(.windowUpdate, flags: 0, stream: stream, Data(Self.be32(UInt32(increment))))) }
            }
        }
        if let target { for message in messages { target.onMessage(message) } }
        if end { finishStream(id) }
    }

    private func finishStream(_ id: UInt32) {
        guard let stream = state.withLock({ streams.removeValue(forKey: id) }) else { return }
        let status = stream.status ?? 14
        stream.onEnd(status == 0 ? nil : GRPCError(code: status, message: stream.message.isEmpty && stream.status == nil ? "The call ended without a status" : stream.message))
    }

    private func end(stream id: UInt32, error: Error?) {
        guard let stream = state.withLock({ streams.removeValue(forKey: id) }) else { return }
        stream.onEnd(error)
    }

    private func fail(_ error: Error) {
        let ended: [Stream] = state.withLock {
            open = false
            let all = Array(streams.values); streams = [:]
            state.broadcast()
            return all
        }
        for stream in ended { stream.onEnd(error) }
    }

    // MARK: Writing

    private func writeAll(_ data: Data) throws { try writeLock.withLock { try writeAllLocked(data) } }

    private func writeAllLocked(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(socket, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 { offset += written; continue }
                if written < 0, errno == EINTR { continue }
                throw GRPCError.unavailable("Cannot write to the emulator: \(String(cString: strerror(errno)))")
            }
        }
    }

    /// Writes a header block as HEADERS and as many CONTINUATION frames as the peer's frame size needs.
    private func writeFramesLocked(_ type: FrameType, flags: UInt8, stream: UInt32, _ block: Data, continuation: Bool) throws {
        let limit = state.withLock { peerMaxFrame }
        if block.count <= limit { try writeAllLocked(Self.frame(type, flags: flags, stream: stream, block)); return }
        var offset = 0, first = true
        while offset < block.count {
            let size = min(limit, block.count - offset), last = offset + size == block.count
            let frameFlags = (first ? flags & ~Flag.endHeaders : 0) | (last ? Flag.endHeaders : 0)
            try writeAllLocked(Self.frame(first ? type : .continuation, flags: frameFlags, stream: stream, block.subdata(in: offset..<(offset + size))))
            offset += size; first = false
        }
    }

    // MARK: Helpers

    private static func frame(_ type: FrameType, flags: UInt8, stream: UInt32, _ payload: Data) -> Data {
        var data = Data([UInt8(payload.count >> 16 & 0xff), UInt8(payload.count >> 8 & 0xff), UInt8(payload.count & 0xff), type.rawValue, flags])
        data.append(contentsOf: be32(stream & 0x7fff_ffff))
        data.append(payload)
        return data
    }
    private static func be32(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)] }
    private static func readBE32(_ data: Data, _ offset: Int) -> UInt32 {
        let b = data.startIndex + offset
        return UInt32(data[b]) << 24 | UInt32(data[b + 1]) << 16 | UInt32(data[b + 2]) << 8 | UInt32(data[b + 3])
    }
    private static func unpad(_ payload: Data, flags: UInt8) throws -> Data {
        guard flags & Flag.padded != 0 else { return payload }
        guard let pad = payload.first, Int(pad) < payload.count else { throw HPACKError("bad padding") }
        return payload.subdata(in: (payload.startIndex + 1)..<(payload.endIndex - Int(pad)))
    }

    private static func connect(host: String, port: Int) throws -> Int32 {
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw GRPCError.unavailable("Cannot open a socket") }
        var one: Int32 = 1
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        inet_pton(AF_INET, host, &address.sin_addr)
        // Connect without blocking for long: a stale port should fail fast.
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if result != 0 {
            guard errno == EINPROGRESS else { Darwin.close(descriptor); throw GRPCError.unavailable("Cannot reach the emulator on port \(port)") }
            var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            var error: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&poller, 1, 2000) == 1, getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
                Darwin.close(descriptor); throw GRPCError.unavailable("Cannot reach the emulator on port \(port)")
            }
        }
        _ = fcntl(descriptor, F_SETFL, flags)
        return descriptor
    }
}

extension Data {
    /// Drops the first `count` bytes and lets their memory go. `removeFirst` only moves the start index: the bytes
    /// stay allocated, and a receive buffer that appends and drops for as long as a stream runs grows by everything
    /// that ever went through it (4 GiB after a long Android session). This keeps a copy of what is left, which is at
    /// most one partial frame.
    mutating func dropFront(_ count: Int) {
        self = count >= self.count ? Data() : Data(self[(startIndex + count)...])
    }
}
