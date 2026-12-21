import Darwin
import Foundation

/// App-side half of the `davinci brain` relay channel on `app.sock`, and a
/// testable `BrainTransport` over it. The app endpoint owns the socket in the
/// real app; this server is the reference peer and the harness the Codex
/// checks drive.
public final class CodexRelayServer: @unchecked Sendable {
    public enum ServerError: Error {
        case socket
        case bind
        case pathTooLong
        case acceptFailed
        case closed
    }

    public let path: String
    private let listenFD: Int32
    private let lock = NSLock()
    private var stopped = false

    public init(socketPath: String) throws {
        let bytes = Array(socketPath.utf8)
        guard !bytes.isEmpty, bytes.count < 104 else { throw ServerError.pathTooLong }
        self.path = socketPath
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ServerError.socket }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let written = socketPath.withCString { source in
            withUnsafeMutablePointer(to: &address.sun_path) { destination in
                let raw = UnsafeMutableRawPointer(destination).assumingMemoryBound(to: CChar.self)
                return strlcpy(raw, source, 104)
            }
        }
        guard written > 0 else {
            close(fd)
            throw ServerError.pathTooLong
        }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + written + 1)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length)
            }
        }
        guard bound == 0, listen(fd, 2) == 0 else {
            close(fd)
            throw ServerError.bind
        }
        chmod(socketPath, 0o600)
        self.listenFD = fd
    }

    deinit {
        stop()
    }

    public func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        lock.unlock()
        close(listenFD)
        unlink(path)
    }

    /// Accepts one relay connection and completes the app endpoint handshake.
    public func accept(timeout: TimeInterval = 10) async throws -> CodexRelayPeer {
        let fd = listenFD
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pollFD, 1, Int32(timeout * 1000))
                guard ready > 0 else {
                    continuation.resume(throwing: ServerError.acceptFailed)
                    return
                }
                let client = Darwin.accept(fd, nil, nil)
                guard client >= 0 else {
                    continuation.resume(throwing: ServerError.acceptFailed)
                    return
                }
                do {
                    let peer = try CodexRelayPeer(connectedFD: client)
                    continuation.resume(returning: peer)
                } catch {
                    close(client)
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// One connected brain relay. `send` writes a JSON-RPC line to Codex's stdin
/// through the app endpoint's `brain.write` request; `receive` yields the
/// relay's `brain.line` events.
public final class CodexRelayPeer: BrainTransport, @unchecked Sendable {
    public enum PeerError: Error {
        case handshake
        case closed
        case frameTooLarge
        case readFailed
        case writeFailed
    }

    private let fd: Int32
    private let lock = NSLock()
    private var closed = false
    private var nextRequestID: UInt64 = 1
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let stream: AsyncThrowingStream<String, Error>
    private var receiveTaken = false

    init(connectedFD fd: Int32) throws {
        self.fd = fd
        var streamContinuation: AsyncThrowingStream<String, Error>.Continuation!
        self.stream = AsyncThrowingStream { streamContinuation = $0 }
        self.continuation = streamContinuation

        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let hello = try Self.readFrame(fd: fd)
        guard hello.type == 1,
              let object = JSONValue.parseLine(hello.payload),
              object["client_kind"]?.stringValue == "brain",
              object["versions"]?.arrayValue?.contains(.number(0)) == true
        else { throw PeerError.handshake }

        let welcome = JSONValue.object([
            "version": .number(0),
            "app_build": .string("davinci-test"),
            "limits": .object([
                "frame_payload_bytes": .number(8 * 1024 * 1024),
                "control_json_depth": .number(16),
                "queued_events": .number(256),
            ]),
        ])
        try Self.writeFrame(fd: fd, type: 2, payload: welcome.jsonLine())

        var noTimeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))

        let thread = Thread { [weak self] in self?.readLoop() }
        thread.start()
    }

    deinit {
        close()
    }

    public func receive() -> AsyncThrowingStream<String, Error> {
        lock.lock()
        defer { lock.unlock() }
        if receiveTaken {
            return AsyncThrowingStream { $0.finish() }
        }
        receiveTaken = true
        return stream
    }

    public func send(_ line: String) async throws {
        try lock.withLock {
            if closed { throw PeerError.closed }
            let id = nextRequestID
            nextRequestID += 1
            let payload = JSONValue.object([
                "request_id": .number(Double(id)),
                "method": .string("brain.write"),
                "params": .object(["line": .string(line)]),
            ]).jsonLine()
            try Self.writeFrame(fd: fd, type: 3, payload: payload)
        }
    }

    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        continuation.finish()
    }

    private func readLoop() {
        while true {
            let frame: (type: UInt8, payload: String)
            do {
                frame = try Self.readFrame(fd: fd)
            } catch {
                break
            }
            switch frame.type {
            case 5:
                if let object = JSONValue.parseLine(frame.payload),
                   object["kind"]?.stringValue == "brain.line",
                   let line = object["line"]?.stringValue {
                    continuation.yield(line)
                } else if let object = JSONValue.parseLine(frame.payload),
                          object["kind"]?.stringValue == "brain.closed" {
                    continuation.finish(throwing: PeerError.closed)
                    return
                }
            case 4:
                continue
            default:
                continue
            }
        }
        continuation.finish()
    }

    private static func readExact(fd: Int32, count: Int) throws -> Data {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let got = data.withUnsafeMutableBytes { buffer -> Int in
                let base = buffer.baseAddress!.advanced(by: offset)
                return Darwin.read(fd, base, count - offset)
            }
            if got > 0 {
                offset += got
            } else if got == 0 {
                throw PeerError.closed
            } else {
                if errno == EINTR { continue }
                throw PeerError.readFailed
            }
        }
        return data
    }

    private static func readFrame(fd: Int32) throws -> (type: UInt8, payload: String) {
        let header = try readExact(fd: fd, count: 24)
        let payloadLength = header.withUnsafeBytes { bytes -> UInt32 in
            bytes.loadUnaligned(as: UInt32.self).littleEndian
        }
        guard payloadLength <= 8 * 1024 * 1024 else { throw PeerError.frameTooLarge }
        let type = header[4]
        let payloadData = payloadLength == 0 ? Data() : try readExact(fd: fd, count: Int(payloadLength))
        guard let payload = String(data: payloadData, encoding: .utf8) else { throw PeerError.readFailed }
        return (type, payload)
    }

    private static func writeFrame(fd: Int32, type: UInt8, payload: String) throws {
        let bytes = Array(payload.utf8)
        var frame = Data(count: 24)
        frame.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: UInt32(bytes.count).littleEndian, toByteOffset: 0, as: UInt32.self)
            raw[4] = type
        }
        frame.append(contentsOf: bytes)
        var offset = 0
        while offset < frame.count {
            let wrote = frame.withUnsafeBytes { buffer -> Int in
                Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), frame.count - offset)
            }
            if wrote > 0 {
                offset += wrote
            } else if wrote == 0 {
                throw PeerError.writeFailed
            } else {
                if errno == EINTR { continue }
                throw PeerError.writeFailed
            }
        }
    }
}
