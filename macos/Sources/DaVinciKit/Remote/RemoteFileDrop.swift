import Foundation

public enum RemoteFileDropError: Error, Equatable, Sendable {
    case noLocalFiles
    case remoteDirectoryNotAbsolute
    case unsafeRemoteDirectory
    case emptyRemoteName
}

/// A proposed upload of local files into one remote directory.
///
/// This is a value, not a side effect. The app shows the remote paths and asks
/// before running `commands`. The terminal then receives `pasteText`, which
/// contains only remote paths; a local path is never inserted into a remote
/// shell.
public struct RemoteFileUpload: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let localURL: URL
        public let remotePath: String

        public init(localURL: URL, remotePath: String) {
            self.localURL = localURL
            self.remotePath = remotePath
        }
    }

    public let machine: RemoteSSHHost
    public let remoteDirectory: String
    public let items: [Item]

    public init(machine: RemoteSSHHost, remoteDirectory: String, items: [Item]) {
        self.machine = machine
        self.remoteDirectory = remoteDirectory
        self.items = items
    }

    public var remotePaths: [String] {
        items.map(\.remotePath)
    }

    /// Text to paste into the remote terminal after a successful upload.
    public var pasteText: String {
        ShellQuoting.joined(remotePaths)
    }

    /// One upload command per file. Keeping them separate lets the app stop
    /// between files and avoids depending on remote shell renaming. The remote
    /// path is quoted for the remote shell and the local path is one argv word.
    public var commands: [RemoteCommand] {
        items.map { item in
            RemoteCommand(
                executable: "/usr/bin/scp",
                arguments: [
                    "-q",
                    "-p",
                    "--",
                    item.localURL.path,
                    "\(machine.value):\(ShellQuoting.quote(item.remotePath))",
                ]
            )
        }
    }
}

/// Turns a file drop into an upload proposal for a remote terminal.
public struct RemoteFileDropPlanner: Sendable {
    public init() {}

    public func plan(
        files: [URL],
        machine: RemoteSSHHost,
        remoteDirectory: String
    ) throws -> RemoteFileUpload {
        let localFiles = files.filter(\.isFileURL)
        guard !localFiles.isEmpty else {
            throw RemoteFileDropError.noLocalFiles
        }
        let directory = try Self.normalizedDirectory(remoteDirectory)

        var usedNames: Set<String> = []
        var items: [RemoteFileUpload.Item] = []
        items.reserveCapacity(localFiles.count)
        for file in localFiles {
            let name = Self.uniqueName(
                for: file.lastPathComponent,
                used: &usedNames
            )
            items.append(
                RemoteFileUpload.Item(
                    localURL: file,
                    remotePath: Self.join(directory: directory, name: name)
                )
            )
        }
        return RemoteFileUpload(
            machine: machine,
            remoteDirectory: directory,
            items: items
        )
    }

    private static func normalizedDirectory(_ raw: String) throws -> String {
        guard raw.hasPrefix("/") else {
            throw RemoteFileDropError.remoteDirectoryNotAbsolute
        }
        guard raw.unicodeScalars.allSatisfy({
            !CharacterSet.controlCharacters.contains($0)
        }) else {
            throw RemoteFileDropError.unsafeRemoteDirectory
        }
        let components = raw.split(separator: "/", omittingEmptySubsequences: true)
        guard components.allSatisfy({ $0 != "." && $0 != ".." }) else {
            throw RemoteFileDropError.unsafeRemoteDirectory
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    private static func uniqueName(for suggested: String, used: inout Set<String>) -> String {
        var name = (suggested as NSString).lastPathComponent
        name = name.components(
            separatedBy: CharacterSet(charactersIn: "/\\").union(.controlCharacters)
        ).joined(separator: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." {
            name = "file"
        }

        let base = (name as NSString).deletingPathExtension
        let extensionName = (name as NSString).pathExtension
        var candidate = name
        var index = 2
        while used.contains(candidate.lowercased()) {
            candidate = extensionName.isEmpty
                ? "\(base)-\(index)"
                : "\(base)-\(index).\(extensionName)"
            index += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    private static func join(directory: String, name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }
}
