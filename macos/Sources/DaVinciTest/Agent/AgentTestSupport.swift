import Darwin
import DaVinciKit
import Foundation

struct AgentTestResponse {
    let requestID: UInt64
    let body: JSONValue
    let result: JSONValue?
    let error: JSONValue?

    var errorCode: String? { error?["code"]?.stringValue }
    var errorReason: String? { error?["reason"]?.stringValue }
    var errorMessage: String? { error?["message"]?.stringValue }
}

/// A blocking test-side client for the app endpoint's frames. Every read and
/// write carries a timeout so a broken server cannot hang the runner.
final class AgentTestClient: @unchecked Sendable {
    private var fd: Int32 = -1
    private(set) var nextRequestID: UInt64 = 0

    init?(path: String, receiveBufferSize: Int32? = nil) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        if let receiveBufferSize {
            var size = receiveBufferSize
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close()
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                connect(fd, sock, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close()
            return nil
        }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit {
        close()
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    func send(_ data: Data) -> Bool {
        guard fd >= 0 else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                let count = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if count > 0 {
                    offset += count
                    continue
                }
                if count < 0 && errno == EINTR { continue }
                return false
            }
            return true
        }
    }

    func sendFrame(type: UInt8, payload: Data) -> Bool {
        guard payload.count <= 256 * 1024 else { return false }
        var header = Data(count: 24)
        let length = UInt32(payload.count)
        header[0] = UInt8(length & 0xFF)
        header[1] = UInt8((length >> 8) & 0xFF)
        header[2] = UInt8((length >> 16) & 0xFF)
        header[3] = UInt8((length >> 24) & 0xFF)
        header[4] = type
        header[5] = 0
        header[6] = 0
        header[7] = 0
        var frame = header
        frame.append(payload)
        return send(frame)
    }

    func readExactly(_ count: Int) -> Data? {
        guard fd >= 0, count >= 0 else { return nil }
        var data = Data(count: count)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            var offset = 0
            while offset < count {
                let got = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if got > 0 {
                    offset += got
                    continue
                }
                if got < 0 && errno == EINTR { continue }
                return false
            }
            return true
        }
        return ok ? data : nil
    }

    func readFrame() -> (type: UInt8, payload: Data)? {
        guard let header = readExactly(24) else { return nil }
        let length =
            UInt32(header[0])
            | (UInt32(header[1]) << 8)
            | (UInt32(header[2]) << 16)
            | (UInt32(header[3]) << 24)
        guard length <= 256 * 1024 else { return nil }
        guard let payload = readExactly(Int(length)) else { return nil }
        return (header[4], payload)
    }

    /// Sends HELLO and reads WELCOME. Returns the WELCOME body on success.
    @discardableResult
    func handshake(
        clientKind: String = "test",
        versions: [Int] = [0],
        agentName: String? = nil,
        pane: String? = nil
    ) -> JSONValue? {
        var hello: [String: JSONValue] = [
            "versions": .array(versions.map { .number(Double($0)) }),
            "client_kind": .string(clientKind),
        ]
        if let agentName { hello["agent_name"] = .string(agentName) }
        if let pane { hello["pane"] = .string(pane) }
        guard sendFrame(type: 1, payload: AgentJSON.encode(.object(hello))) else { return nil }
        guard let frame = readFrame(), frame.type == 2 else { return nil }
        return try? AgentJSON.parseObject(frame.payload)
    }

    func sendRequest(id: UInt64, method: String, params: JSONValue = .object([:])) -> Bool {
        var payload = Data("{\"request_id\":\(id),\"method\":".utf8)
        payload.append(AgentJSON.encodeString(method))
        payload.append(Data(",\"params\":".utf8))
        payload.append(AgentJSON.encode(params))
        payload.append(UInt8(ascii: "}"))
        return sendFrame(type: 3, payload: payload)
    }

    /// Sends one request and waits for its matching RESPONSE, skipping events.
    func request(
        _ method: String,
        _ params: JSONValue = .object([:]),
        id: UInt64? = nil
    ) -> AgentTestResponse? {
        let requestID: UInt64
        if let id {
            requestID = id
        } else {
            requestID = nextRequestID
            nextRequestID += 1
        }
        guard sendRequest(id: requestID, method: method, params: params) else { return nil }
        while let frame = readFrame() {
            switch frame.type {
            case 4:
                guard let body = try? AgentJSON.parseObject(frame.payload),
                      let document = try? AgentJSON.parseObjectWithTokens(frame.payload),
                      let echoed = document.unsignedInteger("request_id")
                else { return nil }
                return AgentTestResponse(
                    requestID: echoed,
                    body: body,
                    result: body["result"],
                    error: body["error"]
                )
            case 5, 23:
                continue
            default:
                return nil
            }
        }
        return nil
    }

    /// Reads frames until the next RESPONSE, skipping events and resyncs.
    func readResponse() -> AgentTestResponse? {
        while let frame = readFrame() {
            switch frame.type {
            case 4:
                guard let body = try? AgentJSON.parseObject(frame.payload),
                      let document = try? AgentJSON.parseObjectWithTokens(frame.payload),
                      let echoed = document.unsignedInteger("request_id")
                else { return nil }
                return AgentTestResponse(
                    requestID: echoed,
                    body: body,
                    result: body["result"],
                    error: body["error"]
                )
            case 5, 23:
                continue
            default:
                return nil
            }
        }
        return nil
    }

    /// Reads frames until the connection closes or the timeout passes.
    func drainUntilClosed() -> Bool {
        while readFrame() != nil {}
        return true
    }
}

@MainActor
final class MainTaskBox<T> {
    var done = false
    var value: T?
}

/// Pumps the main run loop while a main-actor task runs. The test runner is
/// synchronous, and handlers hop to the main actor.
@MainActor
func runMainTask<T>(timeout: TimeInterval = 10, _ body: @escaping @MainActor () async -> T) -> T? {
    let box = MainTaskBox<T>()
    Task { @MainActor in
        box.value = await body()
        box.done = true
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !box.done && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    }
    return box.done ? box.value : nil
}

/// Runs the main run loop until `condition` is true or the timeout passes.
@MainActor
@discardableResult
func pumpUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    return condition()
}

/// A short socket path in its own directory, so the endpoint can own the
/// directory's mode without touching a shared one.
enum AgentTestSocket {
    static func fresh(_ name: String) -> (directory: String, path: String) {
        let directory = "/tmp/dv-\(getpid())-\(name)"
        try? FileManager.default.removeItem(atPath: directory)
        return (directory, directory + "/app.sock")
    }
}


/// Runs `work` on a background thread while the main thread pumps its run
/// loop, so main-actor endpoint handlers can answer the socket.
@MainActor
func completeOnMain<T>(timeout: TimeInterval = 15, _ work: @escaping @Sendable () -> T) -> T? {
    let box = CompletionBox<T>()
    DispatchQueue.global(qos: .userInitiated).async {
        let value = work()
        DispatchQueue.main.async {
            box.value = value
            box.done = true
        }
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !box.done && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    }
    return box.done ? box.value : nil
}

final class CompletionBox<T>: @unchecked Sendable {
    var done = false
    var value: T?
}

/// A request whose handler runs on the main actor: the socket call happens
/// off the main thread while the run loop serves the handler.
@MainActor
func pumpRequest(
    _ client: AgentTestClient?,
    _ method: String,
    _ params: JSONValue = .object([:]),
    id: UInt64? = nil,
    timeout: TimeInterval = 15
) -> AgentTestResponse? {
    guard let client else { return nil }
    return completeOnMain(timeout: timeout) { client.request(method, params, id: id) } ?? nil
}

/// Reads the next RESPONSE while the main actor can finish a pending handler.
@MainActor
func pumpReadResponse(_ client: AgentTestClient, timeout: TimeInterval = 15) -> AgentTestResponse? {
    completeOnMain(timeout: timeout) { client.readResponse() } ?? nil
}
