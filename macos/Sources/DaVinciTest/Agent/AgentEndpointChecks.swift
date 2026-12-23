import Darwin
import DaVinciKit
import Foundation

@MainActor
private struct EndpointEchoHandler: AgentHandler {
    let method = "test.echo"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let requested = Int(params["bytes"]?.numberValue ?? 60_000)
        let size = max(0, min(requested, 200_000))
        return .object(["blob": .string(String(repeating: "x", count: size))])
    }
}

@MainActor
private struct EndpointSubscribeHandler: AgentHandler {
    let method = "test.subscribe"
    let effect: AgentEffect = .read

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        guard let id = AppEndpoint.subscribeCurrent(kinds: ["test"]) else {
            throw AgentError(code: "internal", message: "no connection")
        }
        return .object(["subscription": .number(Double(id))])
    }
}

@MainActor
enum AgentEndpointChecks {
    static func run(_ check: (String, Bool) -> Void) {
        AgentRouter.shared.register(EndpointEchoHandler())
        AgentRouter.shared.register(EndpointSubscribeHandler())
        codecChecks(check)
        jsonChecks(check)
        pathsCheck(check)
        socketChecks(check)
        latencyChecks(check)
        slowReaderChecks(check)
        eventOverrunChecks(check)
        AppEndpoint.stop()
    }

    // MARK: - Frame codec

    private static func codecChecks(_ check: (String, Bool) -> Void) {
        let header = AgentFrameHeader(payloadLength: 12, type: .request)
        let bytes = AgentFrameCodec.encodeHeader(header)
        check(
            "agent endpoint: frame header is 24 little-endian bytes",
            bytes.count == 24 && bytes[0] == 12 && bytes[4] == 3 && bytes[5] == 0
                && bytes[8..<16].allSatisfy { $0 == 0 } && bytes[16..<24].allSatisfy { $0 == 0 }
        )
        check(
            "agent endpoint: frame header round-trips",
            (try? AgentFrameCodec.decodeHeader(bytes)) == header
        )
        check(
            "agent endpoint: truncated header is rejected",
            (try? AgentFrameCodec.decodeHeader(bytes.prefix(23))) == nil
        )
        var hostile = bytes
        hostile[0] = 0x01
        hostile[1] = 0x00
        hostile[2] = 0x04
        hostile[3] = 0x00
        let tooLarge = (try? AgentFrameCodec.decodeHeader(hostile)) == nil
        hostile[0] = 0xFF
        hostile[1] = 0xFF
        hostile[2] = 0xFF
        hostile[3] = 0xFF
        let hostileLength = (try? AgentFrameCodec.decodeHeader(hostile)) == nil
        check("agent endpoint: hostile payload lengths are rejected", tooLarge && hostileLength)
        check(
            "agent endpoint: payloads over 256 KiB are rejected",
            (try? AgentFrameCodec.encode(type: .response, payload: Data(count: 256 * 1024 + 1))) == nil
                && (try? AgentFrameCodec.encode(type: .response, payload: Data(count: 256 * 1024))) != nil
        )
        var unknownType = bytes
        unknownType[4] = 16
        check(
            "agent endpoint: unknown frame types and flags are rejected",
            (try? AgentFrameCodec.decodeHeader(unknownType)) == nil
        )
        var flags = bytes
        flags[5] = 1
        check("agent endpoint: nonzero flags are rejected", (try? AgentFrameCodec.decodeHeader(flags)) == nil)
        var reserved = bytes
        reserved[6] = 1
        check(
            "agent endpoint: nonzero reserved fields are rejected",
            (try? AgentFrameCodec.decodeHeader(reserved)) == nil
        )
        var stream = bytes
        stream[8] = 1
        check(
            "agent endpoint: control frames carry no stream ID or sequence",
            (try? AgentFrameCodec.decodeHeader(stream)) == nil
        )
    }

    // MARK: - Control JSON

    private static func jsonChecks(_ check: (String, Bool) -> Void) {
        let simple = Data("{\"method\":\"app.ping\",\"params\":{}}".utf8)
        check(
            "agent endpoint: control JSON decodes an object",
            (try? AgentJSON.parseObject(simple))?["method"]?.stringValue == "app.ping"
        )
        let roundTrip = JSONValue.object([
            "a": .string("line\n\"quote\"\\"),
            "b": .array([.number(1), .bool(true), .null]),
        ])
        let encoded = AgentJSON.encode(roundTrip)
        check(
            "agent endpoint: control JSON round-trips through encode",
            (try? AgentJSON.parseObject(encoded)) == roundTrip
        )
        let numberToken = Data("{\"request_id\":18446744073709551615}".utf8)
        let document = try? AgentJSON.parseObjectWithTokens(numberToken)
        check(
            "agent endpoint: unsigned request IDs keep the decimal token",
            document?.unsignedInteger("request_id") == UInt64.max
        )
        check(
            "agent endpoint: request IDs reject fractions, exponents and signs",
            (try? AgentJSON.parseObjectWithTokens(Data("{\"request_id\":1.5}".utf8)))?.unsignedInteger("request_id") == nil
                && (try? AgentJSON.parseObjectWithTokens(Data("{\"request_id\":1e3}".utf8)))?.unsignedInteger("request_id") == nil
                && (try? AgentJSON.parseObjectWithTokens(Data("{\"request_id\":-1}".utf8)))?.unsignedInteger("request_id") == nil
                && (try? AgentJSON.parseObjectWithTokens(Data("{\"request_id\":\"1\"}".utf8)))?.unsignedInteger("request_id") == nil
        )
        check(
            "agent endpoint: JSON depth 16 is accepted",
            (try? AgentJSON.parseObject(nestedObject(depth: 16))) != nil
        )
        check(
            "agent endpoint: JSON depth 17 is rejected",
            (try? AgentJSON.parseObject(nestedObject(depth: 17))) == nil
        )
        check(
            "agent endpoint: duplicate keys are rejected, including escaped spellings",
            (try? AgentJSON.parseObject(Data("{\"a\":1,\"a\":2}".utf8))) == nil
                && (try? AgentJSON.parseObject(Data("{\"a\":1,\"\\u0061\":2}".utf8))) == nil
                && (try? AgentJSON.parseObject(Data("{\"x\":[{\"a\":1,\"\\u0061\":2}]}".utf8))) == nil
        )
        let badUTF8 = Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D])
        check(
            "agent endpoint: bad UTF-8 is rejected",
            (try? AgentJSON.parseObject(badUTF8)) == nil
        )
        check(
            "agent endpoint: a lone surrogate is rejected",
            (try? AgentJSON.parseObject(Data("{\"a\":\"\\uD800\"}".utf8))) == nil
        )
        check(
            "agent endpoint: non-objects and trailing bytes are rejected",
            (try? AgentJSON.parseObject(Data("[]".utf8))) == nil
                && (try? AgentJSON.parseObject(Data("{}{}".utf8))) == nil
                && (try? AgentJSON.parseObject(Data("{\"a\":1} {}".utf8))) == nil
                && (try? AgentJSON.parseObject(Data("{\"a\":01}".utf8))) == nil
        )
    }

    private static func nestedObject(depth: Int) -> Data {
        let arrays = max(0, depth - 1)
        let text =
            "{\"a\":" + String(repeating: "[", count: arrays) + "0"
            + String(repeating: "]", count: arrays) + "}"
        return Data(text.utf8)
    }

    // MARK: - Socket path

    private static func pathsCheck(_ check: (String, Bool) -> Void) {
        check(
            "agent endpoint: DAVINCI_APP_SOCKET names the socket first",
            AppEndpoint.defaultSocketPath(environment: ["DAVINCI_APP_SOCKET": "/tmp/x/app.sock"])
                == "/tmp/x/app.sock"
        )
        check(
            "agent endpoint: app.sock sits beside the daemon socket",
            AppEndpoint.defaultSocketPath(environment: ["DAVINCI_SOCKET": "/tmp/run/davincid.sock"])
                == "/tmp/run/app.sock"
        )
    }

    // MARK: - Socket and handshake

    private static func socketChecks(_ check: (String, Bool) -> Void) {
        AppEndpoint.stop()
        let endpointSocket = AgentTestSocket.fresh("endpoint")
        guard AppEndpoint.start(socketPath: endpointSocket.path) else {
            check("agent endpoint: starts on its socket", false)
            return
        }
        defer {
            AppEndpoint.stop()
            try? FileManager.default.removeItem(atPath: endpointSocket.directory)
        }
        check("agent endpoint: starts on its socket", AppEndpoint.isReady)
        check(
            "agent endpoint: the app sets DAVINCI_APP_SOCKET",
            getenv("DAVINCI_APP_SOCKET").map { String(cString: $0) } == endpointSocket.path
        )
        var fileInfo = stat()
        var directoryInfo = stat()
        let fileOK = lstat(endpointSocket.path, &fileInfo) == 0 && (fileInfo.st_mode & 0o777) == 0o600
        let directoryOK =
            lstat(endpointSocket.directory, &directoryInfo) == 0
            && (directoryInfo.st_mode & 0o777) == 0o700
        check("agent endpoint: socket is 0600 in a 0700 directory", fileOK && directoryOK)
        check(
            "agent endpoint: a second endpoint on the same path is refused",
            !AppEndpoint.start(socketPath: endpointSocket.path)
        )

        guard let client = AgentTestClient(path: endpointSocket.path) else {
            check("agent endpoint: test client connects", false)
            return
        }
        guard let welcome = client.handshake(clientKind: "test") else {
            check("agent endpoint: the handshake answers WELCOME", false)
            return
        }
        let limits = welcome["limits"]
        check(
            "agent endpoint: WELCOME carries version 0, build and limits",
            welcome["version"]?.numberValue == 0
                && (welcome["app_build"]?.stringValue?.isEmpty == false)
                && limits?["frame_payload_bytes"]?.numberValue == 262_144
                && limits?["control_json_depth"]?.numberValue == 16
                && limits?["queued_events"]?.numberValue == 256
        )
        let ping = pumpRequest(client, "app.ping", .object([:]), id: 0)
        check(
            "agent endpoint: app.ping answers {} with request_id echoed",
            ping?.requestID == 0 && ping?.result == .object([:])
        )
        let pingFirst = pumpRequest(client, "app.ping")
        let pingNext = pumpRequest(client, "app.ping")
        check(
            "agent endpoint: request IDs advance and echo",
            pingFirst?.requestID == 0 && pingNext?.requestID == 1
                && pingNext?.result == .object([:])
        )
        let unknown = pumpRequest(client, "no.such.method")
        check(
            "agent endpoint: an unknown method answers unknown_method",
            unknown?.errorCode == "unknown_method"
        )
        let empty = pumpRequest(client, "")
        check(
            "agent endpoint: an empty method answers invalid_request",
            empty?.errorCode == "invalid_request"
        )
        let badParams = pumpRequest(client, "app.ping", .array([]))
        check(
            "agent endpoint: non-object params fail decoding and close",
            badParams == nil
        )
        client.close()

        let relayInbox = CodexRelayBridge.shared.makeInbox()
        let relay = AgentTestClient(path: endpointSocket.path)
        guard relay?.handshake(clientKind: "brain") != nil,
              let relay
        else {
            check("agent endpoint: brain relay connects", false)
            return
        }
        AppEndpoint.sendBrainWrite("initialize\n")
        let brainWrite = relay.readFrame()
        let brainWriteObject = brainWrite.flatMap { try? AgentJSON.parseObject($0.payload) }
        let brainWriteID = brainWriteObject?["request_id"]?.numberValue
        let brainWriteOK = brainWrite?.type == 3
            && brainWriteObject?["method"]?.stringValue == "brain.write"
            && brainWriteObject?["params"]?["line"]?.stringValue == "initialize\n"
        if let brainWriteID {
            let response = JSONValue.object([
                "request_id": .number(brainWriteID),
                "result": .object([:]),
            ])
            _ = relay.sendFrame(type: 4, payload: AgentJSON.encode(response))
        }
        let line = JSONValue.object(["kind": .string("brain.line"), "line": .string("do split-right\n")])
        _ = relay.sendFrame(type: 5, payload: AgentJSON.encode(line))
        let relayedLine = runMainTask(timeout: 2) {
            for await value in relayInbox { return value }
            return nil
        }
        check(
            "agent endpoint: brain relay exchanges write requests and line events",
            brainWriteOK && relayedLine == "do split-right\n"
        )
        relay.close()
        CodexRelayBridge.shared.close()

        let reconnectedInbox = CodexRelayBridge.shared.makeInbox()
        let reconnectedRelay = AgentTestClient(path: endpointSocket.path)
        guard reconnectedRelay?.handshake(clientKind: "brain") != nil,
              let reconnectedRelay
        else {
            check("agent endpoint: brain relay reconnects", false)
            return
        }
        AppEndpoint.sendBrainWrite("thread/start\n")
        let reconnectedWrite = reconnectedRelay.readFrame()
        let reconnectedRequest = reconnectedWrite.flatMap { try? AgentJSON.parseObject($0.payload) }
        let reconnectWriteOK = reconnectedWrite?.type == 3
            && reconnectedRequest?["method"]?.stringValue == "brain.write"
        _ = reconnectedRelay.sendFrame(
            type: 5,
            payload: AgentJSON.encode(.object([
                "kind": .string("brain.line"),
                "line": .string("done \"reconnected\"\n"),
            ]))
        )
        let reconnectLine = runMainTask(timeout: 2) {
            for await value in reconnectedInbox { return value }
            return nil
        }
        check(
            "agent endpoint: a reconnected brain relay can exchange lines",
            reconnectWriteOK && reconnectLine == "done \"reconnected\"\n"
        )
        reconnectedRelay.close()
        CodexRelayBridge.shared.close()

        // Invalid handshakes close without a protocol error frame.
        for (name, versions) in [("unsupported version", [1]), ("empty versions", [])] {
            let bad = AgentTestClient(path: endpointSocket.path)
            let hello: JSONValue = .object([
                "versions": .array(versions.map { .number(Double($0)) }),
                "client_kind": .string("test"),
            ])
            _ = bad?.sendFrame(type: 1, payload: AgentJSON.encode(hello))
            check(
                "agent endpoint: \(name) closes the connection",
                bad?.readFrame() == nil
            )
            bad?.close()
        }
        let badKind = AgentTestClient(path: endpointSocket.path)
        let hello: JSONValue = .object([
            "versions": .array([.number(0)]),
            "client_kind": .string("unknown"),
        ])
        _ = badKind?.sendFrame(type: 1, payload: AgentJSON.encode(hello))
        check("agent endpoint: an unknown client kind closes the connection", badKind?.readFrame() == nil)
        badKind?.close()

        // Only HELLO may come first, and HELLO may not repeat.
        let wrongFirst = AgentTestClient(path: endpointSocket.path)
        _ = wrongFirst?.sendRequest(id: 1, method: "app.ping")
        check("agent endpoint: a request before HELLO closes the connection", wrongFirst?.readFrame() == nil)
        wrongFirst?.close()

        let repeated = AgentTestClient(path: endpointSocket.path)
        _ = repeated?.handshake()
        _ = repeated?.sendFrame(
            type: 1,
            payload: AgentJSON.encode(.object([
                "versions": .array([.number(0)]),
                "client_kind": .string("test"),
            ]))
        )
        check("agent endpoint: a repeated HELLO closes the connection", repeated?.readFrame() == nil)
        repeated?.close()

        // Other frame types close the connection.
        let wrongType = AgentTestClient(path: endpointSocket.path)
        _ = wrongType?.handshake()
        _ = wrongType?.sendFrame(type: 19, payload: Data("x".utf8))
        check("agent endpoint: non-control frame types close the connection", wrongType?.readFrame() == nil)
        wrongType?.close()

        // A header that claims more than the limit closes before buffering.
        let hostile = AgentTestClient(path: endpointSocket.path)
        _ = hostile?.handshake()
        var header = Data(count: 24)
        header[0] = 0x01
        header[1] = 0x00
        header[2] = 0x04
        header[3] = 0x00
        header[4] = 3
        _ = hostile?.send(header)
        check("agent endpoint: an oversized frame closes the connection", hostile?.readFrame() == nil)
        hostile?.close()

        // Malformed JSON closes the connection.
        let malformed = AgentTestClient(path: endpointSocket.path)
        _ = malformed?.handshake()
        _ = malformed?.sendFrame(type: 3, payload: Data("{\"request_id\":1,\"request_id\":2}".utf8))
        check("agent endpoint: duplicate JSON keys close the connection", malformed?.readFrame() == nil)
        malformed?.close()
        let unready = AgentTestClient(path: endpointSocket.path)
        _ = unready?.handshake()
        _ = unready?.sendFrame(type: 3, payload: Data("{\"request_id\":1,\"method\":\"app.ping\",\"params\":{}}".utf8))
        check(
            "agent endpoint: a valid request after the hostile ones still works",
            pumpRequest(unready, "app.ping")?.result == .object([:])
        )
        unready?.close()

        // A stale socket file is removed and replaced only after connect fails.
        AppEndpoint.stop()
        let stale = AgentTestSocket.fresh("stale")
        try? FileManager.default.createDirectory(atPath: stale.directory, withIntermediateDirectories: true)
        let staleFD = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let staleBytes = Array(stale.path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: staleBytes)
            raw[staleBytes.count] = 0
        }
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                bind(staleFD, sock, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        Darwin.close(staleFD)
        let replaced = AppEndpoint.start(socketPath: stale.path)
        check("agent endpoint: a stale socket file is replaced", replaced)
        let staleClient = AgentTestClient(path: stale.path)
        check(
            "agent endpoint: the replaced socket accepts a handshake",
            staleClient?.handshake() != nil
        )
        staleClient?.close()
        AppEndpoint.stop()
        try? FileManager.default.removeItem(atPath: stale.directory)

        // app_not_ready while the app is launching.
        let notReady = AgentTestSocket.fresh("notready")
        guard AppEndpoint.start(socketPath: notReady.path, ready: false) else {
            check("agent endpoint: starts while the app launches", false)
            return
        }
        let waiting = AgentTestClient(path: notReady.path)
        _ = waiting?.handshake()
        let pending = pumpRequest(waiting, "app.ping")
        check(
            "agent endpoint: calls answer app_not_ready while the app launches",
            pending?.errorCode == "app_not_ready"
        )
        waiting?.close()
        AppEndpoint.stop()
        try? FileManager.default.removeItem(atPath: notReady.directory)
    }

    // MARK: - Speed

    private static func latencyChecks(_ check: (String, Bool) -> Void) {
        let socket = AgentTestSocket.fresh("latency")
        guard AppEndpoint.start(socketPath: socket.path),
              let client = AgentTestClient(path: socket.path),
              client.handshake() != nil
        else {
            check("agent endpoint: latency run starts", false)
            return
        }
        defer {
            client.close()
            AppEndpoint.stop()
            try? FileManager.default.removeItem(atPath: socket.directory)
        }
        _ = pumpRequest(client, "app.ping")
        let result = completeOnMain(timeout: 60) { () -> (succeeded: Int, samples: [Double]) in
            var samples: [Double] = []
            samples.reserveCapacity(1000)
            var succeeded = 0
            for index in 0..<1000 {
                let start = DispatchTime.now().uptimeNanoseconds
                let response = client.request("app.ping", .object([:]), id: UInt64(index + 1))
                let end = DispatchTime.now().uptimeNanoseconds
                if response?.result == .object([:]) { succeeded += 1 }
                samples.append(Double(end - start) / 1_000_000)
            }
            return (succeeded, samples)
        }
        guard let result else {
            check("agent endpoint: 1000 requests complete", false)
            return
        }
        var samples = result.samples
        let succeeded = result.succeeded
        samples.sort()
        let p50 = samples[samples.count / 2]
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        print(
            String(
                format: "agent endpoint: 1000 app.ping requests, p50 %.3f ms, p95 %.3f ms",
                p50,
                p95
            )
        )
        check("agent endpoint: 1000 app.ping requests all answer", succeeded == 1000)
        check("agent endpoint: 1000 requests take at most 10 ms p95", p95 <= 10.0)
    }

    // MARK: - Slow reader

    private static func slowReaderChecks(_ check: (String, Bool) -> Void) {
        let socket = AgentTestSocket.fresh("slow")
        guard AppEndpoint.start(socketPath: socket.path),
              let slow = AgentTestClient(path: socket.path, receiveBufferSize: 32 * 1024),
              slow.handshake() != nil,
              let healthy = AgentTestClient(path: socket.path),
              healthy.handshake() != nil
        else {
            check("agent endpoint: slow-reader run starts", false)
            return
        }
        defer {
            slow.close()
            healthy.close()
            AppEndpoint.stop()
            try? FileManager.default.removeItem(atPath: socket.directory)
        }
        // 30 large responses with nobody reading overflow the connection's
        // bounded write queue; the server drops it.
        for index in 0..<30 {
            guard slow.sendRequest(id: UInt64(index + 1), method: "test.echo", params: .object(["bytes": .number(60_000)])) else {
                break
            }
        }
        var mainActorTicked = false
        let tickStart = DispatchTime.now().uptimeNanoseconds
        Task { @MainActor in mainActorTicked = true }
        let dropped = pumpUntil(timeout: 5) { slow.readFrame() == nil }
        let tickElapsed = Double(DispatchTime.now().uptimeNanoseconds - tickStart) / 1_000_000
        check("agent endpoint: a slow reader is dropped", dropped)
        let healthyReply = pumpRequest(healthy, "app.ping")
        check(
            "agent endpoint: a slow reader does not block the main actor or other clients",
            healthyReply?.result == .object([:]) && (mainActorTicked || tickElapsed < 1000)
        )
    }

    // MARK: - Events

    private static func eventOverrunChecks(_ check: (String, Bool) -> Void) {
        let socket = AgentTestSocket.fresh("events")
        guard AppEndpoint.start(socketPath: socket.path),
              let client = AgentTestClient(path: socket.path, receiveBufferSize: 32 * 1024),
              client.handshake() != nil,
              let subscribed = pumpRequest(client, "test.subscribe")
        else {
            check("agent endpoint: event overrun run starts", false)
            AppEndpoint.stop()
            return
        }
        defer {
            client.close()
            AppEndpoint.stop()
            try? FileManager.default.removeItem(atPath: socket.directory)
        }
        check(
            "agent endpoint: events.subscribe returns a subscription ID",
            subscribed.result?["subscription"]?.numberValue != nil
        )

        // Ordinary delivery: two events reach the subscriber in order.
        for index in 0..<2 {
            AppEndpoint.publish(kind: "test", data: .object(["n": .number(Double(index))]))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        var delivered: [Int] = []
        let deliveryDeadline = Date().addingTimeInterval(2)
        while delivered.count < 2, Date() < deliveryDeadline, let frame = client.readFrame() {
            guard frame.type == 5,
                  let body = try? AgentJSON.parseObject(frame.payload),
                  body["kind"]?.stringValue == "test",
                  let n = body["data"]?["n"]?.numberValue
            else { continue }
            delivered.append(Int(n))
        }
        check("agent endpoint: events reach a subscriber", delivered == [0, 1])

        // Fill the socket with responses the client has not read, then queue
        // more events than the 256-event cap.
        for index in 0..<10 {
            _ = client.sendRequest(
                id: UInt64(100 + index),
                method: "test.echo",
                params: .object(["bytes": .number(60_000)])
            )
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        for index in 0..<300 {
            AppEndpoint.publish(
                kind: "test",
                data: .object(["n": .number(Double(index)), "pad": .string(String(repeating: "p", count: 512))])
            )
        }
        // Let the connection queue take all 300 events while the client is
        // still not reading; the 257th overruns the 256-event subscription.
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        var sawResync = false
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, let frame = client.readFrame() {
            if frame.type == 23 {
                let body = try? AgentJSON.parseObject(frame.payload)
                sawResync = body?["reason"]?.stringValue == "overrun"
                if sawResync { break }
            }
        }
        check("agent endpoint: an event overrun ends with RESYNC reason overrun", sawResync)
    }
}
