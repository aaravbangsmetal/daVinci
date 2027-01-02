// Client side of the RFB 3.8 handshake (RFC 6143 section 7.1), from the
// server's ProtocolVersion to ServerInit. It owns no socket: the transport
// feeds whatever bytes arrived and sends whatever this returns, so the same
// code runs over the SSH forward, in tests and under the fuzzer.

/// One security type's exchange, between the client choosing the type and the
/// server's SecurityResult. Each step names how many bytes the server must
/// send next, so a hostile server can never make the handshake buffer more.
protocol RFBAuthentication {
    var securityType: UInt8 { get }
    /// Bytes the server sends before the next step, or nil once the exchange
    /// is complete and SecurityResult follows.
    var expectedServerBytes: Int? { get }
    /// Consumes exactly `expectedServerBytes` and returns the client's reply.
    mutating func receive(_ bytes: [UInt8]) throws -> [UInt8]
}

/// Security type 1. Choosing it sends nothing further.
struct RFBNoAuthentication: RFBAuthentication {
    let securityType: UInt8 = 1
    var expectedServerBytes: Int? { nil }

    mutating func receive(_ bytes: [UInt8]) throws -> [UInt8] {
        throw RFBDecodeError.unexpectedMessage
    }
}

enum RFBHandshakeOutput: Equatable {
    case send([UInt8])
    /// ServerInit was accepted and the client format, encodings and a first
    /// full update request were queued. Bytes after ServerInit are in
    /// `RFBHandshake.leftover`.
    case ready(width: Int, height: Int)
}

struct RFBHandshake {
    static let maximumReasonBytes = 4096
    static let maximumAuthenticationStepBytes = 8192
    // Every state consumes a whole message as soon as it is buffered, and no
    // message may exceed the step, reason or name limits, so this only guards
    // against a future state that forgets to.
    static let maximumBufferedBytes = 16 * 1024

    private enum State {
        case version
        case securityTypes
        case authenticating(any RFBAuthentication)
        case securityResult
        case serverInit
        case ready
        case failed
    }

    // Emptied once a type is chosen or the handshake fails: these hold
    // credentials, and only the chosen exchange still needs its own.
    private var authentications: [any RFBAuthentication]
    private let shared: Bool
    private var state = State.version
    private var buffer: [UInt8] = []

    /// Session bytes the server sent after ServerInit. Empty until ready.
    private(set) var leftover: [UInt8] = []

    /// `authentications` is the client's preference order. A type the server
    /// offers but the client did not list is never chosen. `shared` asks the
    /// server to keep other viewers connected.
    init(authentications: [any RFBAuthentication], shared: Bool = true) {
        self.authentications = authentications
        self.shared = shared
    }

    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    /// Feed bytes in any chunking. A thrown error is final: every later call
    /// throws too, and the transport must close the connection.
    mutating func receive(_ bytes: [UInt8]) throws -> [RFBHandshakeOutput] {
        switch state {
        case .failed:
            throw RFBDecodeError.unexpectedMessage
        case .ready:
            throw RFBDecodeError.unexpectedMessage
        default:
            break
        }
        do {
            buffer += bytes
            var outputs: [RFBHandshakeOutput] = []
            while try step(&outputs) {}
            if !isReady, buffer.count > Self.maximumBufferedBytes {
                throw RFBDecodeError.limitExceeded
            }
            return outputs
        } catch {
            state = .failed
            authentications = []
            buffer = []
            throw error
        }
    }

    /// Advances one message. Returns false while more bytes are needed.
    private mutating func step(_ outputs: inout [RFBHandshakeOutput]) throws -> Bool {
        switch state {
        case .version:
            guard buffer.count >= 12 else { return false }
            try RFBWire.validateServerVersion(Array(buffer.prefix(12)))
            consume(12)
            outputs.append(.send(RFBWire.version38))
            state = .securityTypes
            return true

        case .securityTypes:
            guard let count = buffer.first else { return false }
            if count == 0 {
                guard try boundedReason(at: 1) != nil else { return false }
                throw RFBDecodeError.serverRejected
            }
            let length = 1 + Int(count)
            guard buffer.count >= length else { return false }
            let offered = try RFBWire.securityTypes(Array(buffer.prefix(length)))
            consume(length)
            guard let chosen = authentications.first(where: { offered.contains($0.securityType) }) else {
                throw RFBDecodeError.noAcceptableSecurityType
            }
            authentications = []
            outputs.append(.send([chosen.securityType]))
            state = .authenticating(chosen)
            return true

        case .authenticating(var authentication):
            guard let expected = authentication.expectedServerBytes else {
                state = .securityResult
                return true
            }
            guard expected > 0, expected <= Self.maximumAuthenticationStepBytes else {
                throw RFBDecodeError.limitExceeded
            }
            guard buffer.count >= expected else { return false }
            // Move the exchange out of `state` so it can wipe its secrets in
            // place rather than in a copy. A throw leaves it failed anyway.
            state = .failed
            let reply = try authentication.receive(Array(buffer.prefix(expected)))
            consume(expected)
            if !reply.isEmpty { outputs.append(.send(reply)) }
            state = .authenticating(authentication)
            return true

        case .securityResult:
            guard buffer.count >= 4 else { return false }
            var reader = RFBReader(Array(buffer.prefix(4)))
            let result = try reader.u32()
            if result != 0 {
                // RFB 3.8 follows a failed result with a reason string.
                guard try boundedReason(at: 4) != nil else { return false }
                throw RFBDecodeError.serverRejected
            }
            consume(4)
            outputs.append(.send([shared ? 1 : 0]))
            state = .serverInit
            return true

        case .serverInit:
            guard buffer.count >= 24 else { return false }
            var lengthReader = RFBReader(Array(buffer[20..<24]))
            let nameLength = try lengthReader.u32()
            guard nameLength <= UInt32(RFBWire.maximumDesktopNameBytes) else {
                throw RFBDecodeError.limitExceeded
            }
            let length = 24 + Int(nameLength)
            guard buffer.count >= length else { return false }
            let size = try RFBWire.serverDimensions(Array(buffer.prefix(length)))
            consume(length)
            outputs.append(.send(RFBWire.setPixelFormat))
            outputs.append(.send(RFBWire.setEncodings))
            outputs.append(.send(RFBWire.framebufferUpdateRequest(
                incremental: false, x: 0, y: 0, width: size.width, height: size.height)))
            outputs.append(.ready(width: size.width, height: size.height))
            leftover = buffer
            buffer = []
            state = .ready
            return false

        case .ready, .failed:
            return false
        }
    }

    /// Validates a length-prefixed reason starting at `offset` without keeping
    /// the server's text. Returns nil while it is incomplete.
    private func boundedReason(at offset: Int) throws -> Int? {
        guard buffer.count >= offset + 4 else { return nil }
        var reader = RFBReader(Array(buffer[offset..<(offset + 4)]))
        let length = try reader.u32()
        guard length <= UInt32(Self.maximumReasonBytes) else {
            throw RFBDecodeError.limitExceeded
        }
        guard buffer.count >= offset + 4 + Int(length) else { return nil }
        return Int(length)
    }

    private mutating func consume(_ count: Int) {
        buffer.removeFirst(count)
    }
}
