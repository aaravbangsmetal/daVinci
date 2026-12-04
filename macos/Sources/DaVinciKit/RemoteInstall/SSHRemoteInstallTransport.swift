import Foundation

/// Runs install commands through the system `ssh`. This is the command channel
/// for installation, not the protocol-byte transport P17.1 owns: the daemon's
/// socket stream still travels through `davincid bridge`. Host-key prompts and
/// askpass come from the P17.1 SSH setup; a caller passes the same askpass
/// helper and agent socket here so installs authenticate the same way.
public struct SSHRemoteInstallTransport: RemoteInstallTransport {
    public static let maxOutputBytes = 128 * 1024

    public let target: RemoteInstallTarget
    public let ssh: URL
    public let options: [String]
    /// The app supplies the same askpass helper and agent socket P17.1 uses
    /// for its protocol transport. SSH still sees a normal argv, not a shell.
    public let askpass: URL?
    public let agentSocket: String?

    public init(
        target: RemoteInstallTarget,
        ssh: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
        options: [String] = [],
        askpass: URL? = nil,
        agentSocket: String? = nil
    ) {
        self.target = target
        self.ssh = ssh
        self.options = options
        self.askpass = askpass
        self.agentSocket = agentSocket
    }

    public func execute(_ command: RemoteInstallCommand) throws -> RemoteInstallCommandResult {
        let process = Process()
        process.executableURL = ssh
        // One destination argument, then one remote command argument. The
        // script is quoted for the remote POSIX shell, so its newlines and
        // redirections arrive intact instead of being split by sshd.
        process.arguments = options
            + [target.host, "/bin/sh -c \(RemoteShell.quote(command.script))"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if askpass != nil || agentSocket != nil {
            var environment = ProcessInfo.processInfo.environment
            if let agentSocket { environment["SSH_AUTH_SOCK"] = agentSocket }
            if let askpass {
                environment["SSH_ASKPASS"] = askpass.path
                environment["SSH_ASKPASS_REQUIRE"] = "force"
            }
            process.environment = environment
        }

        let input: Pipe?
        if command.stdin != nil {
            let pipe = Pipe()
            input = pipe
            process.standardInput = pipe
        } else {
            input = nil
            process.standardInput = FileHandle.nullDevice
        }

        do {
            try process.run()
        } catch {
            throw RemoteInstallError.transportUnavailable
        }

        if let data = command.stdin, let input {
            do {
                try input.fileHandleForWriting.write(contentsOf: data)
                try input.fileHandleForWriting.close()
            } catch {
                process.terminate()
                process.waitUntilExit()
                throw RemoteInstallError.transportUnavailable
            }
        }

        let data: Data
        do {
            data = try Self.readBounded(output.fileHandleForReading)
        } catch {
            process.terminate()
            process.waitUntilExit()
            throw RemoteInstallError.commandFailed
        }
        process.waitUntilExit()

        guard let text = String(data: data, encoding: .utf8) else {
            throw RemoteInstallError.commandFailed
        }
        return RemoteInstallCommandResult(
            status: process.terminationStatus,
            stdout: text
        )
    }

    private static func readBounded(_ handle: FileHandle) throws -> Data {
        var data = Data()
        while true {
            let chunk = try handle.read(upToCount: 4096) ?? Data()
            if chunk.isEmpty { break }
            guard data.count <= maxOutputBytes - chunk.count else {
                throw RemoteInstallError.commandFailed
            }
            data.append(chunk)
        }
        return data
    }
}
