import CoreFoundation
import CryptoKit
import Foundation

/// The signed release feed. The signature covers the exact payload bytes, so
/// the parser verifies it before decoding any field that can influence a
/// download or an install.
public enum UpdateFeed {
    public static let formatVersion = 1
    public static let maxEnvelopeBytes = 256 * 1024
    public static let maxPayloadBytes = 64 * 1024
    public static let maxNotesBytes = 4 * 1024
    public static let maxArtifactBytes = 1 << 30
    public static let maxURLLength = 2_048

    public struct Artifact: Equatable, Sendable {
        public let url: URL
        public let sha256: String
        public let size: Int

        public init(url: URL, sha256: String, size: Int) {
            self.url = url
            self.sha256 = sha256
            self.size = size
        }
    }

    public struct Manifest: Equatable, Sendable {
        public let bundleIdentifier: String
        public let channel: String
        public let version: UpdateVersion
        public let build: Int
        public let artifact: Artifact
        public let notes: String

        public init(
            bundleIdentifier: String,
            channel: String,
            version: UpdateVersion,
            build: Int,
            artifact: Artifact,
            notes: String
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.channel = channel
            self.version = version
            self.build = build
            self.artifact = artifact
            self.notes = notes
        }

        public func isNewer(
            thanVersion currentVersion: UpdateVersion,
            build currentBuild: Int
        ) -> Bool {
            if version != currentVersion { return version > currentVersion }
            return build > currentBuild
        }
    }

    public enum VerifyError: Error, Equatable, CustomStringConvertible {
        case envelopeTooLarge
        case malformedEnvelope
        case unknownFormat(Int)
        case payloadTooLarge
        case malformedPayload
        case malformedSignature
        case invalidPublicKey
        case signatureMismatch
        case unknownField(String)
        case missingField(String)
        case invalidField(String)
        case unsupportedURL
        case channelMismatch(expected: String, actual: String)

        public var description: String {
            switch self {
            case .envelopeTooLarge: "the update feed is too large"
            case .malformedEnvelope: "the update feed envelope is malformed"
            case .unknownFormat(let value): "update feed format \(value) is not supported"
            case .payloadTooLarge: "the update feed payload is too large"
            case .malformedPayload: "the update feed payload is malformed"
            case .malformedSignature: "the update feed signature is malformed"
            case .invalidPublicKey: "the update public key is not a 32-byte Ed25519 key"
            case .signatureMismatch: "the update feed signature does not match its payload"
            case .unknownField(let name): "the update feed has an unknown field \"\(name)\""
            case .missingField(let name): "the update feed is missing \"\(name)\""
            case .invalidField(let name): "the update feed field \"\(name)\" is not valid"
            case .unsupportedURL: "the update artifact must use an https URL"
            case .channelMismatch(let expected, let actual):
                "the update feed is for the \(actual) channel, expected \(expected)"
            }
        }
    }

    public static func verify(_ data: Data, publicKey: Data) throws -> Manifest {
        guard data.count <= maxEnvelopeBytes else { throw VerifyError.envelopeTooLarge }
        guard publicKey.count == 32 else { throw VerifyError.invalidPublicKey }

        guard let envelope = try? JSONSerialization.jsonObject(with: data),
              let dictionary = envelope as? [String: Any]
        else {
            throw VerifyError.malformedEnvelope
        }
        try rejectUnknown(dictionary, allowed: ["format", "payload", "signature"])
        guard let format = try integer(dictionary["format"], name: "format", in: 1...Int.max)
        else {
            throw VerifyError.missingField("format")
        }
        guard format == formatVersion else { throw VerifyError.unknownFormat(format) }

        guard let payloadText = dictionary["payload"] as? String else {
            throw VerifyError.missingField("payload")
        }
        guard let payload = Data(base64Encoded: payloadText) else {
            throw VerifyError.malformedPayload
        }
        guard payload.count <= maxPayloadBytes else { throw VerifyError.payloadTooLarge }

        guard let signatureText = dictionary["signature"] as? String,
              let signature = Data(base64Encoded: signatureText)
        else {
            throw VerifyError.malformedSignature
        }
        guard signature.count == 64 else { throw VerifyError.malformedSignature }

        let key: Curve25519.Signing.PublicKey
        do {
            key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        } catch {
            throw VerifyError.invalidPublicKey
        }
        guard key.isValidSignature(signature, for: payload) else {
            throw VerifyError.signatureMismatch
        }

        return try decodePayload(payload)
    }

    private static func decodePayload(_ data: Data) throws -> Manifest {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any]
        else {
            throw VerifyError.malformedPayload
        }
        try rejectUnknown(
            dictionary,
            allowed: ["bundle", "channel", "version", "build", "artifact", "notes"]
        )

        guard let bundle = string(dictionary["bundle"], name: "bundle", maxBytes: 255),
              isValidBundleIdentifier(bundle)
        else {
            throw dictionary["bundle"] == nil
                ? VerifyError.missingField("bundle")
                : VerifyError.invalidField("bundle")
        }
        guard let channel = string(dictionary["channel"], name: "channel", maxBytes: 64),
              isChannel(channel)
        else {
            throw VerifyError.invalidField("channel")
        }
        guard let versionText = string(dictionary["version"], name: "version", maxBytes: 64),
              let version = UpdateVersion(versionText)
        else {
            throw VerifyError.invalidField("version")
        }
        guard let build = try integer(
            dictionary["build"],
            name: "build",
            in: 1...2_000_000_000
        ) else {
            throw VerifyError.missingField("build")
        }

        guard let artifactObject = dictionary["artifact"] as? [String: Any] else {
            throw VerifyError.missingField("artifact")
        }
        try rejectUnknown(
            artifactObject,
            allowed: ["url", "sha256", "size"],
            prefix: "artifact."
        )
        guard let urlText = string(artifactObject["url"], name: "artifact.url", maxBytes: maxURLLength),
              let url = URL(string: urlText),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            throw VerifyError.unsupportedURL
        }
        guard let sha = string(artifactObject["sha256"], name: "artifact.sha256", maxBytes: 64),
              isSHA256(sha)
        else {
            throw VerifyError.invalidField("artifact.sha256")
        }
        guard let size = try integer(
            artifactObject["size"],
            name: "artifact.size",
            in: 1...maxArtifactBytes
        ) else {
            throw VerifyError.missingField("artifact.size")
        }

        var notes = ""
        if let value = dictionary["notes"] {
            guard let parsed = string(value, name: "notes", maxBytes: maxNotesBytes),
                  parsed.unicodeScalars.allSatisfy({ $0.value >= 0x20 || $0 == "\n" || $0 == "\t" })
            else {
                throw VerifyError.invalidField("notes")
            }
            notes = parsed
        }

        return Manifest(
            bundleIdentifier: bundle,
            channel: channel,
            version: version,
            build: build,
            artifact: Artifact(url: url, sha256: sha.lowercased(), size: size),
            notes: notes
        )
    }

    private static func rejectUnknown(
        _ dictionary: [String: Any],
        allowed: Set<String>,
        prefix: String = ""
    ) throws {
        for key in dictionary.keys where !allowed.contains(key) {
            throw VerifyError.unknownField(prefix + key)
        }
    }

    private static func string(_ value: Any?, name: String, maxBytes: Int) -> String? {
        guard let text = value as? String,
              !text.isEmpty,
              text.utf8.count <= maxBytes
        else {
            return nil
        }
        return text
    }

    private static func integer(
        _ value: Any?,
        name: String,
        in range: ClosedRange<Int>
    ) throws -> Int? {
        guard let value else { return nil }
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID()
        else {
            throw VerifyError.invalidField(name)
        }
        let double = number.doubleValue
        guard double.isFinite,
              double.rounded() == double,
              double >= Double(range.lowerBound),
              double <= Double(range.upperBound)
        else {
            throw VerifyError.invalidField(name)
        }
        return Int(double)
    }

    private static func isValidBundleIdentifier(_ text: String) -> Bool {
        let allowed = text.unicodeScalars.allSatisfy {
            ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A)
                || ($0.value >= 0x30 && $0.value <= 0x39)
                || $0 == "." || $0 == "-"
        }
        return allowed && !text.hasPrefix(".") && !text.hasSuffix(".") && !text.contains("..")
    }

    private static func isChannel(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            ($0.value >= 0x61 && $0.value <= 0x7A)
                || ($0.value >= 0x30 && $0.value <= 0x39)
                || $0 == "." || $0 == "_" || $0 == "-"
        }
    }

    private static func isSHA256(_ text: String) -> Bool {
        text.utf8.count == 64
            && text.unicodeScalars.allSatisfy {
                ($0.value >= 0x30 && $0.value <= 0x39)
                    || ($0.value >= 0x61 && $0.value <= 0x66)
                    || ($0.value >= 0x41 && $0.value <= 0x46)
            }
    }
}
