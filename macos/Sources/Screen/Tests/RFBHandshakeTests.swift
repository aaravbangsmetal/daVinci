import Foundation

struct HandshakeOutcome: Equatable {
    var outputs: [RFBHandshakeOutput] = []
    var error: RFBDecodeError?
    var leftover: [UInt8] = []
    var ready = false

    // A failed call returns no outputs and the transport closes, so replies
    // queued earlier in the same call never matter. Failures compare by error.
    func matches(_ other: HandshakeOutcome) -> Bool {
        if error != nil || other.error != nil { return error == other.error }
        return self == other
    }
}

/// A two-step exchange shaped like the macOS Screen Sharing type: a fixed
/// header, then a body whose length the header implies, then a reply.
struct FixtureTwoStepAuthentication: RFBAuthentication {
    let securityType: UInt8 = 30
    var bodyBytes = 8
    var step = 0

    var expectedServerBytes: Int? {
        switch step {
        case 0: return 4
        case 1: return bodyBytes
        default: return nil
        }
    }

    mutating func receive(_ bytes: [UInt8]) throws -> [UInt8] {
        step += 1
        return step == 2 ? [0xAA, 0xBB] : []
    }
}

func runHandshake(_ stream: [UInt8], splits: [Int],
                  authentications: [any RFBAuthentication] = [RFBNoAuthentication()]) -> HandshakeOutcome {
    var handshake = RFBHandshake(authentications: authentications)
    var outcome = HandshakeOutcome()
    var start = 0
    for end in splits + [stream.count] where end >= start {
        do {
            outcome.outputs += try handshake.receive(Array(stream[start..<end]))
        } catch let error as RFBDecodeError {
            outcome.error = error
            return outcome
        } catch {
            outcome.error = .unexpectedMessage
            return outcome
        }
        start = end
        if handshake.isReady { break }
    }
    outcome.ready = handshake.isReady
    if outcome.ready {
        // Bytes after ServerInit belong to the session, whichever chunk held them.
        outcome.leftover = handshake.leftover + Array(stream[start...])
    }
    return outcome
}

func sentBytes(_ outcome: HandshakeOutcome) -> [UInt8] {
    outcome.outputs.flatMap { output -> [UInt8] in
        if case .send(let bytes) = output { return bytes }
        return []
    }
}

func serverVersionFixtures() throws {
    for accepted in ["RFB 003.008\n", "RFB 003.889\n", "RFB 003.010\n"] {
        try RFBWire.validateServerVersion(Array(accepted.utf8))
    }
    for refused in ["RFB 003.007\n", "RFB 003.003\n", "RFB 004.000\n", "RFB 003.008",
                    "RFB 003.008\r", "RFB 0x3.008\n", "rfb 003.008\n", "RFB 003-008\n"] {
        try expectError(.unsupportedVersion) {
            try RFBWire.validateServerVersion(Array(refused.utf8))
        }
    }
}

func noneHandshakeFixtures(corpus: URL) throws {
    let stream = try corpusBytes(corpus, "handshake-none")
    let outcome = runHandshake(stream, splits: [])
    try expect(outcome.error == nil && outcome.ready, "None handshake completes")
    try expect(outcome.outputs == [
        .send(RFBWire.version38),
        .send([1]),
        .send([1]),
        .send(RFBWire.setPixelFormat),
        .send(RFBWire.setEncodings),
        .send([3, 0] + be16(0) + be16(0) + be16(4) + be16(3)),
        .ready(width: 4, height: 3),
    ], "None handshake replies in order")
    try expect(outcome.leftover.isEmpty, "No session bytes after ServerInit")

    let byteAtATime = runHandshake(stream, splits: Array(1..<stream.count))
    try expect(byteAtATime == outcome, "Byte-at-a-time matches contiguous")

    var exclusive = RFBHandshake(authentications: [RFBNoAuthentication()], shared: false)
    let exclusiveOutputs = try exclusive.receive(stream)
    try expect(exclusiveOutputs[2] == .send([0]), "ClientInit carries the shared flag")
}

func authenticationHookFixtures() throws {
    let version = Array("RFB 003.889\n".utf8)
    let serverInit = be16(2) + be16(2) + Array(RFBWire.setPixelFormat.dropFirst(4)) + be32(0)
    // The server prefers 30 but lists 1 too; the client's order decides.
    let stream = version + [2, 30, 1] + [0, 0, 0, 0] + serverInit
    let noneOnly = runHandshake(stream, splits: [])
    try expect(noneOnly.ready && noneOnly.outputs[1] == .send([1]),
               "An unlisted type is never chosen")

    let twoStep = version + [1, 30] + [1, 2, 3, 4] + Array(repeating: 9, count: 8)
        + [0, 0, 0, 0] + serverInit
    let hooked = runHandshake(twoStep, splits: [],
                              authentications: [FixtureTwoStepAuthentication(), RFBNoAuthentication()])
    try expect(hooked.ready, "A multi-step authentication completes")
    try expect(hooked.outputs[1] == .send([30]) && hooked.outputs[2] == .send([0xAA, 0xBB]),
               "Authentication replies follow the chosen type")
    for split in 1..<twoStep.count {
        let parted = runHandshake(twoStep, splits: [split],
                                  authentications: [FixtureTwoStepAuthentication()])
        try expect(parted == hooked, "Authentication steps survive any split")
    }
}

/// Stands in for stored credentials: alive while any copy of the exchange is.
final class CredentialToken {}

struct FixtureCredentialAuthentication: RFBAuthentication {
    let securityType: UInt8 = 30
    var credential: CredentialToken?
    var rejects = false

    var expectedServerBytes: Int? { credential == nil ? nil : 4 }

    mutating func receive(_ bytes: [UInt8]) throws -> [UInt8] {
        // Keep the token in the failing exchange: the handshake must drop it.
        if rejects { throw RFBDecodeError.authenticationFailed }
        credential = nil
        return [0xAA]
    }
}

// An exchange drops its credentials once it has replied. A copy left in the
// handshake would keep them for the rest of the connection.
func credentialLifetimeFixtures() throws {
    func handshake(rejects: Bool = false) -> (RFBHandshake, () -> Bool) {
        let credential = CredentialToken()
        let value = RFBHandshake(authentications: [
            FixtureCredentialAuthentication(credential: credential, rejects: rejects), RFBNoAuthentication(),
        ])
        return (value, { [weak credential] in credential != nil })
    }
    let version = Array("RFB 003.889\n".utf8)

    var (used, usedIsHeld) = handshake()
    _ = try used.receive(version + [1, 30])
    try expect(usedIsHeld(), "the chosen exchange keeps its credentials until it replies")
    _ = try used.receive([1, 2, 3, 4])
    try expect(!usedIsHeld(), "no copy of the credentials outlives the reply")
    _ = try used.receive([0, 0, 0, 0])

    var (unused, unusedIsHeld) = handshake()
    _ = try unused.receive(version + [1, 1])
    try expect(!unusedIsHeld(), "credentials for a type not chosen are dropped")
    _ = try unused.receive([0, 0, 0, 0])

    var (failed, failedIsHeld) = handshake()
    try expectError(.unsupportedVersion) { _ = try failed.receive(Array("RFB 003.003\n".utf8)) }
    try expect(!failedIsHeld(), "a failed handshake drops its credentials")
    try expectError(.unexpectedMessage) { _ = try failed.receive([0]) }

    // Failure after selection has a different lifetime: the exchange holds
    // credentials while the challenge is fragmented, then must release them
    // even if receive throws before it can clear its own token.
    var (rejected, rejectedIsHeld) = handshake(rejects: true)
    _ = try rejected.receive(version + [1, 30])
    try expect(rejectedIsHeld(), "the selected exchange holds credentials before the challenge")
    let partial = try rejected.receive([1, 2, 3])
    try expect(partial.isEmpty && rejectedIsHeld(), "a partial challenge retains the exchange without replying")
    try expectError(.authenticationFailed) { _ = try rejected.receive([4]) }
    try expect(!rejectedIsHeld(), "a throwing exchange releases credentials after the complete challenge")
    try expect(!rejected.isReady && rejected.leftover.isEmpty, "a rejected handshake cannot establish a session")
    try expectError(.unexpectedMessage) { _ = try rejected.receive([0, 0, 0, 0]) }
}

func terminalStateFixtures(corpus: URL) throws {
    var handshake = RFBHandshake(authentications: [RFBNoAuthentication()])
    _ = try handshake.receive(try corpusBytes(corpus, "handshake-none"))
    try expectError(.unexpectedMessage) { _ = try handshake.receive([0]) }

    var failed = RFBHandshake(authentications: [RFBNoAuthentication()])
    try expectError(.unsupportedVersion) { _ = try failed.receive(Array("RFB 003.003\n".utf8)) }
    try expectError(.unexpectedMessage) { _ = try failed.receive(Array("RFB 003.008\n".utf8)) }

    // An authentication step can never ask the handshake to buffer more than
    // the fixed step limit, whatever length a server's header implied.
    var oversized = RFBHandshake(authentications: [
        FixtureTwoStepAuthentication(bodyBytes: RFBHandshake.maximumAuthenticationStepBytes + 1),
    ])
    try expectError(.limitExceeded) {
        _ = try oversized.receive(Array("RFB 003.889\n".utf8) + [1, 30, 1, 2, 3, 4])
    }
}

let corpusExpectations: [String: (ready: Bool, error: RFBDecodeError?, leftover: Int)] = [
    "handshake-none": (true, nil, 0),
    "handshake-38": (true, nil, 0),
    "trailing-update": (true, nil, 4),
    "old-version": (false, .unsupportedVersion, 0),
    "bad-version": (false, .unsupportedVersion, 0),
    "no-security": (false, .serverRejected, 0),
    "unknown-security": (false, .noAcceptableSecurityType, 0),
    "zero-security-type": (false, .invalidSecurityOffer, 0),
    "security-failed": (false, .serverRejected, 0),
    "oversized-reason": (false, .limitExceeded, 0),
    "oversized-name": (false, .limitExceeded, 0),
    "zero-dimensions": (false, .invalidDimensions, 0),
    "truncated-init": (false, nil, 0),
]

func corpusBytes(_ corpus: URL, _ name: String) throws -> [UInt8] {
    let text = try String(contentsOf: corpus.appendingPathComponent(name + ".hex"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.count % 2 == 0 else { throw TestFailure.failed("odd hex length in \(name)") }
    var bytes: [UInt8] = []
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        guard let byte = UInt8(text[index..<next], radix: 16) else {
            throw TestFailure.failed("bad hex in \(name)")
        }
        bytes.append(byte)
        index = next
    }
    return bytes
}

func corpusReplayFixtures(corpus: URL) throws {
    let files = try FileManager.default.contentsOfDirectory(atPath: corpus.path)
        .filter { $0.hasSuffix(".hex") }
        .map { String($0.dropLast(4)) }
    try expect(Set(files) == Set(corpusExpectations.keys), "Every corpus file has an expectation")
    for name in files.sorted() {
        let stream = try corpusBytes(corpus, name)
        let whole = runHandshake(stream, splits: [])
        guard let expected = corpusExpectations[name] else { continue }
        try expect(whole.ready == expected.ready, "\(name): ready")
        try expect(whole.error == expected.error, "\(name): error")
        try expect(whole.leftover.count == expected.leftover, "\(name): leftover")
        try expect(runHandshake(stream, splits: Array(1..<max(stream.count, 1))).matches(whole),
                   "\(name): byte-at-a-time")
        for split in 0...stream.count {
            try expect(runHandshake(stream, splits: [split]).matches(whole), "\(name): split \(split)")
        }
    }
}

func hostileHandshakeFixtures(corpus: URL) throws {
    let seed = try corpusBytes(corpus, "trailing-update")
    var random = FixtureRandom()
    for index in 0..<10_000 {
        var stream = seed
        switch index % 3 {
        case 0:
            stream = Array(seed.prefix(random.next(seed.count + 1)))
        case 1:
            for _ in 0..<(random.next(6) + 1) {
                let position = random.next(stream.count)
                stream[position] ^= UInt8(random.next(255) + 1)
            }
        default:
            stream = Array("RFB 003.889\n".utf8) + (0..<random.next(96)).map { _ in UInt8(random.next(256)) }
        }
        let whole = runHandshake(stream, splits: [])
        var splits: [Int] = []
        var position = 0
        while position < stream.count {
            position += random.next(9) + 1
            if position < stream.count { splits.append(position) }
        }
        try expect(runHandshake(stream, splits: splits).matches(whole), "Hostile split matches whole")
        if whole.ready {
            let sent = sentBytes(whole)
            try expect(sent.starts(with: RFBWire.version38), "Ready only after a version reply")
        }
    }
}

func handshakeTests(corpus: URL) throws {
    try serverVersionFixtures()
    try noneHandshakeFixtures(corpus: corpus)
    try authenticationHookFixtures()
    try credentialLifetimeFixtures()
    try terminalStateFixtures(corpus: corpus)
    try corpusReplayFixtures(corpus: corpus)
    try hostileHandshakeFixtures(corpus: corpus)
}
