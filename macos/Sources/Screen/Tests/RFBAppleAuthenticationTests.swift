import Foundation

// Values below were computed independently with Python's pow, hashlib and
// the cryptography package's AES, from the same fixture byte sequence.

/// The fixed bytes the Python generator also used: 0x11, then x * 5 + 3.
struct FixtureBytes: RFBRandomSource {
    var next: UInt8 = 0x11

    mutating func bytes(_ count: Int) -> [UInt8] {
        var result: [UInt8] = []
        for _ in 0..<count {
            result.append(next)
            next = next &* 5 &+ 3
        }
        return result
    }
}

func hexBytes(_ text: String) -> [UInt8] {
    let digits = Array((text.count % 2 == 1 ? "0" : "") + text)
    return stride(from: 0, to: digits.count, by: 2).map {
        UInt8(String(digits[$0...$0 + 1]), radix: 16)!
    }
}

func hexJoined(_ lines: [String]) -> [UInt8] { hexBytes(lines.joined()) }

// RFC 2409 second Oakley group: a published 1024-bit safe prime, generator 2.
let oakleyPrime = hexJoined([
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74",
    "020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f1437",
    "4fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed",
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece65381ffffffffffffffff",
])

let fixtureServerPublic = hexJoined([
    "52893c96a07492593d36d00328ba21101c0ab104717cf1928b3890e1ecbd76e8",
    "27e7ba7d589a03ef64f8f5648cea2b077409319013d832c41a04a3793eb4b73c",
    "a2a36306241de180ec36f5cfbef207ba2e04a39f1384dce12b8ebe27b54dbf04",
    "9be0abc80ebd4849976974b2be955c2c87ba11712576887f5b96427a1d8fb2fd",
])

let fixtureReply = hexJoined([
    "46f642c85d74eab4c59d2d115e0823409e949bf818fc5d08c3fd32416d7116f3",
    "b23f254cfcb32b614d99a7ff781a5decb7304991ffb83bb1dbaa080fb7cab4f2",
    "80c3a8bfbc48a6d513a20954c4c3c329eae5b9214d16e038e944b163de295963",
    "69d939203b95854ab6061433ba5179e2718b8dbf29c06912a448f79f81d9a00f",
    "29465dee1cee8592ee514159ab29e10734247bbf3d481d6fcfc96e42c3ad453d",
    "b676eb80f45826e30a925bd4ee0f70acfc69ed09bec77dcbc1715c296a77eabb",
    "396655368f3a02b5992ef7bb0a34b66999439e64b62f046585611668571dff12",
    "967fc07f5c53f006515a7138bc79f979427a8773a27b841055043b10dcdde640",
])

let modularPowerVectors: [(String, String, String, String)] = [
    ("f2a74de452e6b439", "6513270e269e0d39", "c5c7fd0a6a3a450", "ef996ef50fcaa4b8"),
    ("892f902bd23f0824128b2f33", "81e74ef5e8e25d940ed90477", "1600a35a099950d836f675cc", "35891b0fac06c680c6bdd156"),
    ("8f21ddb66cad4a268d116ece1738f7d93d9c172411e20b8f6b0d549b6f03675b", "3898d190f9ebdacc0cb1e29c658cda1495e60af593bd04cf0fd630f1f29d0dab", "8a6a63ec24ede6a46b4cb2424a23d5962217beaddbc496cb8e81973e0becd7b0", "2753f0f6974e31811a23a8f8a0ad3836d02b58fe4a3b38198fd8051d9978a72e"),
]

func modularArithmeticFixtures() throws {
    for (modulusHex, baseHex, exponentHex, resultHex) in modularPowerVectors {
        guard let modulus = RFBModulus(bigEndian: hexBytes(modulusHex)),
              let base = modulus.element(bigEndian: hexBytes(baseHex)) else {
            throw TestFailure.failed("modulus fixture")
        }
        let result = modulus.power(base, exponent: hexBytes(exponentHex))
        let expected = hexBytes(resultHex)
        try expect(modulus.bigEndianBytes(result, count: expected.count) == expected,
                   "modular power matches Python's pow")
    }
    try expect(RFBModulus(bigEndian: [0x10]) == nil, "an even modulus is refused")
    try expect(RFBModulus(bigEndian: [3]) == nil, "a modulus of three is refused")
    guard let small = RFBModulus(bigEndian: [23]) else { throw TestFailure.failed("23") }
    try expect(small.bigEndianBytes(small.power([5], exponent: [6]), count: 1) == [8],
               "5^6 mod 23 is 8")
    try expect(small.bigEndianBytes(small.power([5], exponent: []), count: 1) == [1],
               "an empty exponent gives one")
    try expect(!small.isNontrivial([1]) && !small.isNontrivial([22]) && small.isNontrivial([21]),
               "trivial values are recognized")
    try expect(small.element(bigEndian: [0, 0, 0, 0, 0, 7]) == [7], "leading zeros fit")
    try expect(small.element(bigEndian: [1, 0, 0, 0, 0]) == nil, "a wider value does not fit")
}

func serverParameters(generator: Int = 2, keyBytes: Int = 128) -> [UInt8] {
    be16(generator) + be16(keyBytes)
}

func appleAuthenticationFixtures() throws {
    var authentication = try RFBAppleAuthentication(
        username: "fixture", password: "correct horse", random: FixtureBytes())
    try expect(authentication.expectedServerBytes == 4, "the header comes first")
    try expect(try authentication.receive(serverParameters()).isEmpty, "the header has no reply")
    try expect(authentication.expectedServerBytes == 256, "prime and public key follow")
    let reply = try authentication.receive(oakleyPrime + fixtureServerPublic)
    try expect(reply.count == 128 + 128, "encrypted credentials then the public key")
    try expect(reply == fixtureReply, "reply matches the independent vector")
    try expect(authentication.expectedServerBytes == nil, "the exchange is complete")

    for accepted in ["", String(repeating: "a", count: 63)] {
        _ = try RFBAppleAuthentication(username: accepted, password: accepted, random: FixtureBytes())
    }
    for bad in [String(repeating: "a", count: 64), "nul\u{0}inside"] {
        try expectError(.invalidCredentials) {
            _ = try RFBAppleAuthentication(username: bad, password: "p", random: FixtureBytes())
        }
        try expectError(.invalidCredentials) {
            _ = try RFBAppleAuthentication(username: "u", password: bad, random: FixtureBytes())
        }
    }

    func refuse(_ header: [UInt8], _ body: [UInt8]?, _ label: String) throws {
        var candidate = try RFBAppleAuthentication(username: "u", password: "p", random: FixtureBytes())
        try expectError(.invalidAuthenticationParameters) {
            _ = try candidate.receive(header)
            if let body { _ = try candidate.receive(body) }
        }
        _ = label
    }
    try refuse(serverParameters(keyBytes: 64), nil, "a 512-bit key is too small")
    try refuse(serverParameters(keyBytes: 513), nil, "a key above 4096 bits is too large")
    try refuse(serverParameters(generator: 1), oakleyPrime + fixtureServerPublic, "generator one")
    try refuse(serverParameters(generator: 0), oakleyPrime + fixtureServerPublic, "generator zero")
    var one = [UInt8](repeating: 0, count: 128)
    one[127] = 1
    try refuse(serverParameters(), oakleyPrime + one, "server public key one")
    var primeMinusOne = oakleyPrime
    primeMinusOne[127] -= 1
    try refuse(serverParameters(), oakleyPrime + primeMinusOne, "server public key p - 1")
    try refuse(serverParameters(), oakleyPrime + oakleyPrime, "server public key p")
    var evenPrime = oakleyPrime
    evenPrime[127] = 0xFE
    try refuse(serverParameters(), evenPrime + fixtureServerPublic, "an even modulus")
}

func appleHandshakeFixtures() throws {
    let version = Array("RFB 003.889\n".utf8)
    let serverInit = be16(4) + be16(3) + Array(RFBWire.setPixelFormat.dropFirst(4)) + be32(0)
    let stream = version + [2, 30, 1] + serverParameters() + oakleyPrime + fixtureServerPublic
        + [0, 0, 0, 0] + serverInit
    func make() throws -> [any RFBAuthentication] {
        [try RFBAppleAuthentication(username: "fixture", password: "correct horse", random: FixtureBytes()),
         RFBNoAuthentication()]
    }
    let whole = runHandshake(stream, splits: [], authentications: try make())
    try expect(whole.ready && whole.error == nil, "a type 30 handshake completes")
    try expect(whole.outputs[1] == .send([30]), "type 30 is preferred when listed first")
    try expect(whole.outputs[2] == .send(fixtureReply), "the reply goes out before SecurityResult")
    for split in stride(from: 0, through: stream.count, by: 7) {
        try expect(runHandshake(stream, splits: [split], authentications: try make()) == whole,
                   "type 30 survives a split at \(split)")
    }

    // A hostile server corrupting its parameters must fail cleanly, and the
    // same way however the bytes arrive. Each run does two 1024-bit powers.
    var random = FixtureRandom()
    let parameters = (version.count + 3)..<(version.count + 3 + 4 + 256)
    for _ in 0..<200 {
        var hostile = stream
        for _ in 0..<(random.next(4) + 1) {
            let position = parameters.lowerBound + random.next(parameters.count)
            hostile[position] ^= UInt8(random.next(255) + 1)
        }
        let result = runHandshake(hostile, splits: [], authentications: try make())
        let split = random.next(hostile.count + 1)
        try expect(runHandshake(hostile, splits: [split], authentications: try make()).matches(result),
                   "hostile type 30 parameters fail the same way split or whole")
    }
}

func appleAuthenticationTests() throws {
    try modularArithmeticFixtures()
    try appleAuthenticationFixtures()
    try appleHandshakeFixtures()
}
