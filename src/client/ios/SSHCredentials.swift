import CryptoKit
import Foundation
import Security

/// Call from a worker thread. Keychain operations can block while the device locks.
struct SSHCredentials {
    enum Failure: Error, Equatable {
        case invalidEndpoint
        case invalidHostKey
        case unknownHost
        case changedHost
        case keychain(OSStatus)
    }

    private let hostAccount: String
    private let identityAccount: String

    init(host: String, port: UInt16, identity: UUID) throws {
        guard !host.isEmpty, host.utf8.count <= 255, !host.contains("%"), port != 0,
              host.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 })
        else { throw Failure.invalidEndpoint }
        hostAccount = "[\(host.lowercased())]:\(port)"
        identityAccount = identity.uuidString
    }

    private enum Item: String {
        case identity = "daVinci.ssh.ed25519"
        case host = "daVinci.ssh.host.sha256"
    }

    func storeIdentity(_ key: Curve25519.Signing.PrivateKey) throws {
        try add(.identity, data: key.rawRepresentation)
    }

    /// The caller supplies the digest confirmed independently by the person.
    /// SecItemAdd refuses a second enrolment, even from a concurrent connection.
    func enrollHost(confirmedFingerprint: Data) throws {
        guard confirmedFingerprint.count == SHA256.byteCount else { throw Failure.invalidHostKey }
        try add(.host, data: confirmedFingerprint)
    }

    /// Hash the SSH wire blob, excluding the OpenSSH key type prefix and comment.
    func identityForServer(publicKeyBlob: Data) throws -> Curve25519.Signing.PrivateKey {
        guard !publicKeyBlob.isEmpty else { throw Failure.invalidHostKey }
        let expected = try load(.host)
        guard expected == Data(SHA256.hash(data: publicKeyBlob)) else { throw Failure.changedHost }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: load(.identity))
    }

    private func query(_ item: Item) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: item.rawValue,
            kSecAttrAccount: item == .host ? hostAccount : identityAccount,
            kSecAttrSynchronizable: false,
        ]
    }

    private func add(_ item: Item, data: Data) throws {
        var attributes = query(item)
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData] = data
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    private func load(_ item: Item) throws -> Data {
        var request = query(item)
        request[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound && item == .host { throw Failure.unknownHost }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data else { throw Failure.keychain(errSecDecode) }
        return data
    }
}
