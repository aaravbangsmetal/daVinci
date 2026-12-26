import CommonCrypto
import CryptoKit
import Foundation

/// Supplies the private exponent and credential padding. Tests inject fixed
/// bytes; production uses the system generator.
protocol RFBRandomSource {
    mutating func bytes(_ count: Int) -> [UInt8]
}

/// Best-effort overwrite of secret material before it is released.
func wipe(_ bytes: inout [UInt8]) {
    for index in bytes.indices { bytes[index] = 0 }
}

struct RFBSystemRandom: RFBRandomSource {
    mutating func bytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
}

/// macOS Screen Sharing authentication, security type 30.
///
/// The server sends a generator, a key length, a prime and its public key. The
/// client answers with 128 bytes of credentials (user name in the first half,
/// password in the second, each NUL-terminated and padded with random bytes)
/// encrypted with AES-128 in ECB mode under the MD5 of the Diffie-Hellman
/// shared secret, followed by its own public key.
///
/// The exchange authenticates neither side and its cipher is weak, so it only
/// keeps the password off the wire between the SSH forward's two ends; the
/// forward provides confidentiality and the server's identity.
struct RFBAppleAuthentication: RFBAuthentication {
    static let credentialFieldBytes = 64
    static let minimumKeyBytes = 128
    static let maximumKeyBytes = 512

    let securityType: UInt8 = 30
    private var username: [UInt8]
    private var password: [UInt8]
    private var random: any RFBRandomSource
    private var generator = 0
    private var keyBytes = 0
    private var finished = false

    /// Each credential must fit its 64-byte field with a terminating NUL and
    /// may not contain one; nothing is silently truncated.
    init(username: String, password: String, random: any RFBRandomSource = RFBSystemRandom()) throws {
        let user = Array(username.utf8)
        let secret = Array(password.utf8)
        for field in [user, secret] {
            guard field.count < Self.credentialFieldBytes, !field.contains(0) else {
                throw RFBDecodeError.invalidCredentials
            }
        }
        self.username = user
        self.password = secret
        self.random = random
    }

    var expectedServerBytes: Int? {
        if finished { return nil }
        return keyBytes == 0 ? 4 : 2 * keyBytes
    }

    mutating func receive(_ bytes: [UInt8]) throws -> [UInt8] {
        if keyBytes == 0 {
            var reader = RFBReader(bytes)
            generator = try reader.u16()
            let length = try reader.u16()
            try reader.finish()
            guard length >= Self.minimumKeyBytes, length <= Self.maximumKeyBytes else {
                throw RFBDecodeError.invalidAuthenticationParameters
            }
            keyBytes = length
            return []
        }
        guard !finished, bytes.count == 2 * keyBytes else {
            throw RFBDecodeError.unexpectedMessage
        }
        finished = true
        defer { clearCredentials() }

        guard let modulus = RFBModulus(bigEndian: Array(bytes[0..<keyBytes])),
              let base = modulus.element(bigEndian: [UInt8(generator >> 8), UInt8(generator & 0xFF)]),
              let serverPublic = modulus.element(bigEndian: Array(bytes[keyBytes...])),
              modulus.isNontrivial(base), modulus.isNontrivial(serverPublic) else {
            throw RFBDecodeError.invalidAuthenticationParameters
        }

        var exponent = random.bytes(keyBytes)
        defer { wipe(&exponent) }
        guard exponent.count == keyBytes, exponent.dropLast().contains(where: { $0 != 0 }) else {
            throw RFBDecodeError.authenticationFailed
        }
        let clientPublic = modulus.bigEndianBytes(modulus.power(base, exponent: exponent), count: keyBytes)
        var shared = modulus.bigEndianBytes(modulus.power(serverPublic, exponent: exponent), count: keyBytes)
        defer { wipe(&shared) }
        guard modulus.isNontrivial(modulus.element(bigEndian: shared) ?? []) else {
            throw RFBDecodeError.authenticationFailed
        }

        var key = Array(Insecure.MD5.hash(data: Data(shared)))
        defer { wipe(&key) }
        var credentials = random.bytes(2 * Self.credentialFieldBytes)
        defer { wipe(&credentials) }
        guard credentials.count == 2 * Self.credentialFieldBytes else {
            throw RFBDecodeError.authenticationFailed
        }
        credentials.replaceSubrange(0..<username.count, with: username)
        credentials[username.count] = 0
        let passwordStart = Self.credentialFieldBytes
        credentials.replaceSubrange(passwordStart..<(passwordStart + password.count), with: password)
        credentials[passwordStart + password.count] = 0

        return try Self.encrypt(credentials, key: key) + clientPublic
    }

    static func encrypt(_ block: [UInt8], key: [UInt8]) throws -> [UInt8] {
        guard key.count == kCCKeySizeAES128, block.count % kCCBlockSizeAES128 == 0 else {
            throw RFBDecodeError.authenticationFailed
        }
        var output = [UInt8](repeating: 0, count: block.count)
        var written = 0
        let status = key.withUnsafeBytes { keyBytes in
            block.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { out in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode),
                            keyBytes.baseAddress, key.count, nil,
                            input.baseAddress, input.count,
                            out.baseAddress, out.count, &written)
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), written == block.count else {
            throw RFBDecodeError.authenticationFailed
        }
        return output
    }

    private mutating func clearCredentials() {
        wipe(&username)
        wipe(&password)
        username = []
        password = []
    }
}
