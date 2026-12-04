import Foundation

/// One remote operation. The script is fixed text built from constants and
/// validated values; `stdin` carries an uploaded file. A transport carries the
/// bytes over SSH and never interprets the daemon protocol.
public struct RemoteInstallCommand: Equatable, Sendable {
    public let script: String
    public let stdin: Data?

    public init(script: String, stdin: Data? = nil) {
        self.script = script
        self.stdin = stdin
    }
}

public struct RemoteInstallCommandResult: Equatable, Sendable {
    public let status: Int32
    public let stdout: String

    public init(status: Int32, stdout: String) {
        self.status = status
        self.stdout = stdout
    }
}

public protocol RemoteInstallTransport: Sendable {
    func execute(_ command: RemoteInstallCommand) throws -> RemoteInstallCommandResult
}

/// Quotes a value for a POSIX shell. The install scripts only embed validated
/// versions and hex hashes, but quoting them anyway keeps the boundary explicit
/// if a later caller adds a less constrained value.
enum RemoteShell {
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
