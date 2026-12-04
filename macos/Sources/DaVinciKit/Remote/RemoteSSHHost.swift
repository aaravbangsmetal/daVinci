import Foundation

/// A destination handed to the system SSH client.
///
/// The value is always passed as one argument in an argument vector, never
/// through a shell. A destination beginning with `-` is rejected so a hostile
/// machine name cannot turn into an SSH option. Whitespace and control
/// characters are rejected because no valid host or user name needs them.
public struct RemoteSSHHost: Hashable, Sendable, CustomStringConvertible {
    public static let maximumLength = 1_024

    public let value: String

    public init?(_ value: String) {
        guard !value.isEmpty, value.count <= Self.maximumLength else { return nil }
        guard value.first != "-" else { return nil }
        guard value.unicodeScalars.allSatisfy({ scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.controlCharacters.contains(scalar)
        }) else {
            return nil
        }
        self.value = value
    }

    public var description: String { value }
}
