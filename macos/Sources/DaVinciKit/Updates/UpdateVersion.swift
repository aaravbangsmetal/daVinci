import Foundation

/// A three-part release version with the Semantic Versioning 2.0.0 ordering
/// rules. The feed is untrusted, so parsing is bounded and rejects anything
/// that is not a plain version instead of guessing.
public struct UpdateVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public static let maxTextBytes = 64
    private static let maxComponent = 1_000_000
    private static let maxPrereleaseIdentifiers = 8

    public init?(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= Self.maxTextBytes else { return nil }

        var core = text
        let metadataStart = core.firstIndex(of: "+")
        if let metadataStart {
            let metadata = core[core.index(after: metadataStart)...]
            guard !metadata.isEmpty, metadata.allSatisfy(Self.isIdentifierScalar) else {
                return nil
            }
            core = String(core[..<metadataStart])
        }

        var prereleaseText: String?
        if let dash = core.firstIndex(of: "-") {
            prereleaseText = String(core[core.index(after: dash)...])
            core = String(core[..<dash])
        }

        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        guard let major = Self.component(parts[0]),
              let minor = Self.component(parts[1]),
              let patch = Self.component(parts[2])
        else {
            return nil
        }

        var prerelease: [String] = []
        if let prereleaseText {
            guard !prereleaseText.isEmpty else { return nil }
            let identifiers = prereleaseText.split(separator: ".", omittingEmptySubsequences: false)
            guard identifiers.count <= Self.maxPrereleaseIdentifiers else { return nil }
            for identifier in identifiers {
                guard !identifier.isEmpty,
                      identifier.utf8.count <= 32,
                      identifier.allSatisfy(Self.isIdentifierScalar)
                else {
                    return nil
                }
                if identifier.allSatisfy(\.isNumber),
                   identifier.count > 1,
                   identifier.first == "0"
                {
                    return nil
                }
                prerelease.append(String(identifier))
            }
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        guard !prerelease.isEmpty else { return core }
        return core + "-" + prerelease.joined(separator: ".")
    }

    public static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty {
            return !lhs.prerelease.isEmpty
        }
        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<count {
            let left = lhs.prerelease[index]
            let right = rhs.prerelease[index]
            if left == right { continue }
            let leftNumeric = left.allSatisfy(\.isNumber)
            let rightNumeric = right.allSatisfy(\.isNumber)
            if leftNumeric && rightNumeric {
                // Numeric identifiers have no leading zeros, so a longer one is
                // larger without needing to convert an untrusted width to Int.
                if left.count != right.count { return left.count < right.count }
                if left != right { return left < right }
            } else if leftNumeric != rightNumeric {
                return leftNumeric
            } else {
                return left < right
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func component(_ text: Substring) -> Int? {
        guard !text.isEmpty,
              text.utf8.count <= 9,
              text.allSatisfy(\.isNumber),
              text.count == 1 || text.first != "0",
              let value = Int(text),
              value <= maxComponent
        else {
            return nil
        }
        return value
    }

    private static func isIdentifierScalar(_ scalar: Character) -> Bool {
        scalar.isASCII && (scalar.isLetter || scalar.isNumber || scalar == "-")
    }
}
