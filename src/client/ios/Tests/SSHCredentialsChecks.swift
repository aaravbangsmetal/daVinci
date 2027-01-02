import CryptoKit
import Foundation
import Security

/// Run in an isolated simulator app with Keychain access.
#if SSH_CREDENTIALS_CHECKS
@main
#endif
enum SSHCredentialsChecks {
    static func main() throws {
        let id = UUID()
        let host = id.uuidString + ".example"
        let endpoint = try SSHCredentials(host: host, port: 22, identity: id)
        let key = Curve25519.Signing.PrivateKey()
        let blob = Data("first host".utf8)
        let changed = Data("second host".utf8)
        let pin = Data(SHA256.hash(data: blob))

        try expect(.unknownHost) { _ = try endpoint.identityForServer(publicKeyBlob: blob) }
        try expect(.invalidHostKey) { try endpoint.enrollHost(confirmedFingerprint: Data()) }
        try endpoint.enrollHost(confirmedFingerprint: pin)
        try expect(.changedHost) { _ = try endpoint.identityForServer(publicKeyBlob: changed) }
        try expect(.keychain(errSecItemNotFound)) { _ = try endpoint.identityForServer(publicKeyBlob: blob) }
        try endpoint.storeIdentity(key)
        try expect(.keychain(errSecDuplicateItem)) {
            try endpoint.enrollHost(confirmedFingerprint: Data(SHA256.hash(data: changed)))
        }

        let resumed = try SSHCredentials(host: host.lowercased(), port: 22, identity: id)
        let restored = try resumed.identityForServer(publicKeyBlob: blob)
        guard restored.publicKey.rawRepresentation == key.publicKey.rawRepresentation else {
            throw CheckError.wrongIdentity
        }
        try expect(.changedHost) { _ = try resumed.identityForServer(publicKeyBlob: changed) }
        let other = try SSHCredentials(host: host.lowercased(), port: 2222, identity: id)
        try expect(.unknownHost) { _ = try other.identityForServer(publicKeyBlob: blob) }
        print("SSH credential checks passed")
    }

    private enum CheckError: Error { case wrongIdentity, unexpectedSuccess }

    private static func expect(_ failure: SSHCredentials.Failure, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw CheckError.unexpectedSuccess
        } catch let error as SSHCredentials.Failure where error == failure {
            return
        }
    }
}
