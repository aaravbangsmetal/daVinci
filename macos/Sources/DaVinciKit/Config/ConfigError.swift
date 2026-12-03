/// A rejected setting. The line number is the useful part: the app keeps the
/// last good configuration and tells the user exactly where to look.
public struct ConfigError: Error, Equatable, Sendable, CustomStringConvertible {
    public let line: Int
    public let reason: String

    public init(line: Int, reason: String) {
        self.line = line
        self.reason = reason
    }

    public var description: String {
        "line \(line): \(reason)"
    }
}
