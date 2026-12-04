import Foundation

/// One SSH destination supplied by the user. The value is passed to `ssh` as a
/// single argument, never through a local shell, so the only thing it can be is
/// a destination. Leading `-` is rejected so a host cannot turn into an option.
public struct RemoteInstallTarget: Equatable, Hashable, Sendable {
    public let host: String

    public init(_ host: String) throws {
        guard !host.isEmpty else { throw RemoteInstallTargetError.empty }
        guard host.utf8.count <= 255 else { throw RemoteInstallTargetError.tooLong }
        guard !host.hasPrefix("-") else { throw RemoteInstallTargetError.leadingDash }
        for scalar in host.unicodeScalars {
            guard scalar.isASCII, Self.allowed.contains(scalar) else {
                throw RemoteInstallTargetError.invalidCharacter
            }
        }
        self.host = host
    }

    /// A destination is a user name, a host, an optional bracketed IPv6
    /// address and an optional port. Shell metacharacters and whitespace are
    /// deliberately absent; the system `ssh` does not need them to reach a
    /// host, and rejecting them keeps the value unambiguous.
    private static let allowed = Set(
        ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
            + ".-_@:[]%+").unicodeScalars
    )
}

public enum RemoteInstallTargetError: Error, Equatable, Sendable {
    case empty
    case tooLong
    case leadingDash
    case invalidCharacter

    public var code: String {
        switch self {
        case .empty: "target_empty"
        case .tooLong: "target_too_long"
        case .leadingDash: "target_leading_dash"
        case .invalidCharacter: "target_invalid_character"
        }
    }
}
