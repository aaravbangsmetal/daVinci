import Files
import Foundation

/// Connects the safe Files listing model to the app's SFTP folder lister.
@MainActor
public enum RemoteFileListingSFTPAdapter {
    public static func loader(using lister: RemoteFolderLister) -> RemoteFileListingLoader {
        { machineValue, directory in
            guard let machine = RemoteSSHHost(machineValue) else {
                throw RemoteFileListingError.invalidMachine
            }

            let listing = try await lister.listAsync(machine: machine, directory: directory)
            return RemoteFileListingResult(
                directory: listing.directory,
                entries: listing.entries.map { entry in
                    RemoteFileRecord(
                        name: entry.name,
                        kind: fileKind(for: entry.kind),
                        size: max(0, entry.byteSize ?? 0),
                        modified: .distantPast
                    )
                }
            )
        }
    }

    nonisolated private static func fileKind(for kind: RemoteEntryKind) -> FileKind {
        switch kind {
        case .file: .file
        case .directory: .directory
        case .symlink: .symlink
        case .other: .other
        }
    }
}
