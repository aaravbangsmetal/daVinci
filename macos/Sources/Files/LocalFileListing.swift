import Foundation

public enum FileListingError: Error, Sendable, Equatable {
    case notADirectory
    case unreadable
}

/// What a listing looks like right now. `entries` is already filtered and
/// sorted; `total` counts everything read, so a view can say "12 of 4,000".
public struct ListingSnapshot: Sendable, Equatable {
    public let directory: URL
    public let entries: [FileEntry]
    public let total: Int
    public let options: ListingOptions
    /// Grows with every load, so a consumer can drop a stale snapshot.
    public let generation: Int
}

/// The local listing model for one folder (P29.1). It owns no views.
///
/// It is an actor and reads the disk off the main thread, so a folder of
/// 100,000 names never blocks the UI. A reload that is overtaken by a newer
/// one is discarded.
public actor LocalFileListing {
    public let directory: URL
    /// A snapshot after every load, option change or watched change. Only the
    /// newest is buffered: a slow consumer skips ahead instead of queuing.
    public nonisolated let updates: AsyncStream<ListingSnapshot>

    private let continuation: AsyncStream<ListingSnapshot>.Continuation
    private var all: [FileEntry] = []
    private var options: ListingOptions
    private var arranged: [FileEntry] = []
    private var generation = 0
    private var watcher: DirectoryWatcher?

    public init(directory: URL, options: ListingOptions = ListingOptions()) {
        self.directory = directory
        self.options = options
        let (stream, continuation) = AsyncStream.makeStream(
            of: ListingSnapshot.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.updates = stream
        self.continuation = continuation
    }

    deinit {
        continuation.finish()
    }

    public func snapshot() -> ListingSnapshot {
        ListingSnapshot(
            directory: directory,
            entries: arranged,
            total: all.count,
            options: options,
            generation: generation
        )
    }

    /// Read the folder again. Throws if it is gone or cannot be read; the
    /// previous entries stay in place on failure.
    public func reload() async throws {
        generation += 1
        let mine = generation
        let url = directory
        let loaded = try await Task.detached(priority: .userInitiated) {
            try Self.read(directory: url)
        }.value
        guard mine == generation else { return }
        all = loaded
        arranged = FileListingArranger.arrange(all, with: options)
        continuation.yield(snapshot())
    }

    /// Re-sort and re-filter what is already loaded.
    public func setOptions(_ newOptions: ListingOptions) {
        guard newOptions != options else { return }
        options = newOptions
        arranged = FileListingArranger.arrange(all, with: options)
        continuation.yield(snapshot())
    }

    /// Reload whenever something directly inside the folder changes.
    public func startWatching() {
        guard watcher == nil else { return }
        watcher = DirectoryWatcher(directory: directory) { [weak self] in
            Task { try? await self?.reload() }
        }
    }

    public func stopWatching() {
        watcher = nil
    }

    /// Synchronous on purpose: it runs on a detached task, never the caller.
    private static func read(directory: URL) throws -> [FileEntry] {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { throw FileListingError.notADirectory }
        guard manager.isReadableFile(atPath: directory.path) else {
            throw FileListingError.unreadable
        }

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            .fileSizeKey, .contentModificationDateKey, .isHiddenKey,
        ]
        guard let enumerator = manager.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in true }
        ) else { throw FileListingError.unreadable }

        var entries: [FileEntry] = []
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: Set(keys))
            let name = item.lastPathComponent
            let kind: FileKind
            if values?.isSymbolicLink == true {
                kind = .symlink
            } else if values?.isDirectory == true {
                kind = .directory
            } else if values?.isRegularFile == true {
                kind = .file
            } else {
                kind = .other
            }
            entries.append(FileEntry(
                name: name,
                kind: kind,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? .distantPast,
                isHidden: values?.isHidden == true || name.hasPrefix(".")
            ))
        }
        return entries
    }
}
