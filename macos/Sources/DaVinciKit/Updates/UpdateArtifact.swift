import CryptoKit
import Foundation

/// Verifies the downloaded archive before anything extracts or installs it.
public enum UpdateArtifact {
    public static let readChunk = 64 * 1024

    public enum VerifyError: Error, Equatable, CustomStringConvertible {
        case notARegularFile
        case missing
        case wrongSize
        case unreadable
        case wrongDigest

        public var description: String {
            switch self {
            case .notARegularFile: "the downloaded update is not a regular file"
            case .missing: "the downloaded update is missing"
            case .wrongSize: "the downloaded update has the wrong size"
            case .unreadable: "the downloaded update could not be read"
            case .wrongDigest: "the downloaded update's digest does not match the feed"
            }
        }
    }

    public static func verify(fileAt url: URL, matches manifest: UpdateFeed.Manifest) throws {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
        } catch {
            throw VerifyError.missing
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw VerifyError.notARegularFile
        }
        guard let size = values.fileSize else { throw VerifyError.missing }
        guard size == manifest.artifact.size else { throw VerifyError.wrongSize }
        guard try sha256(fileAt: url) == manifest.artifact.sha256.lowercased() else {
            throw VerifyError.wrongDigest
        }
    }

    public static func sha256(fileAt url: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw VerifyError.unreadable
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: readChunk), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            throw VerifyError.unreadable
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
