import Foundation

public struct RemoteFileRecord: Sendable, Equatable {
    public let name: String
    public let kind: FileKind
    public let size: Int64
    public let modified: Date

    public init(name: String, kind: FileKind, size: Int64, modified: Date) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

public struct RemoteFileListingResult: Sendable, Equatable {
    public let directory: String
    public let entries: [RemoteFileRecord]

    public init(directory: String, entries: [RemoteFileRecord]) {
        self.directory = directory
        self.entries = entries
    }
}

public struct RemoteFileListingSnapshot: Sendable, Equatable {
    public let machine: String
    public let directory: String
    public let entries: [FileEntry]
    public let total: Int
    public let options: ListingOptions
    public let generation: Int
}

public enum RemoteFileListingError: Error, Sendable, Equatable {
    case invalidMachine
    case unsafeDirectory
    case directoryMismatch
    case alreadyLoading
    case tooManyEntries
    case entryNotListed
}

public typealias RemoteFileListingLoader =
    @Sendable (_ machine: String, _ directory: String) async throws -> RemoteFileListingResult

/// Lists one remote folder using the same entries, filtering and ordering as
/// the local listing. The loader supplies SFTP results; only safe single
/// components are retained, and paths are produced only for listed entries.
/// The model validates its own inputs instead of depending on a particular
/// transport module or trusting its loader.
public actor RemoteFileListing {
    public static let maximumEntries = 10_000

    public let machine: String
    public let directory: String
    public nonisolated let updates: AsyncStream<RemoteFileListingSnapshot>

    private let loader: RemoteFileListingLoader
    private let continuation: AsyncStream<RemoteFileListingSnapshot>.Continuation
    private var all: [FileEntry] = []
    private var arranged: [FileEntry] = []
    private var options: ListingOptions
    private var generation = 0
    private var isLoading = false

    public init(
        machine: String,
        directory: String,
        options: ListingOptions = ListingOptions(),
        loader: @escaping RemoteFileListingLoader
    ) throws {
        guard Self.isValidMachine(machine) else {
            throw RemoteFileListingError.invalidMachine
        }
        guard let normalized = Self.normalizedDirectory(directory) else {
            throw RemoteFileListingError.unsafeDirectory
        }
        self.machine = machine
        self.directory = normalized
        self.options = options
        self.loader = loader
        let (stream, continuation) = AsyncStream.makeStream(
            of: RemoteFileListingSnapshot.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.updates = stream
        self.continuation = continuation
    }

    deinit {
        continuation.finish()
    }

    public func snapshot() -> RemoteFileListingSnapshot {
        RemoteFileListingSnapshot(
            machine: machine,
            directory: directory,
            entries: arranged,
            total: all.count,
            options: options,
            generation: generation
        )
    }

    public func reload() async throws {
        guard !isLoading else { throw RemoteFileListingError.alreadyLoading }
        isLoading = true
        defer { isLoading = false }

        let result = try await loader(machine, directory)
        guard result.directory == directory else {
            throw RemoteFileListingError.directoryMismatch
        }

        var names: Set<String> = []
        var loaded: [FileEntry] = []
        for record in result.entries {
            guard Self.isSafeName(record.name), names.insert(record.name).inserted else {
                continue
            }
            guard loaded.count < Self.maximumEntries else {
                throw RemoteFileListingError.tooManyEntries
            }
            loaded.append(FileEntry(
                name: record.name,
                kind: record.kind,
                size: max(0, record.size),
                modified: record.modified,
                isHidden: record.name.hasPrefix(".")
            ))
        }

        all = loaded
        arranged = FileListingArranger.arrange(all, with: options)
        generation += 1
        continuation.yield(snapshot())
    }

    public func setOptions(_ newOptions: ListingOptions) {
        guard newOptions != options else { return }
        options = newOptions
        arranged = FileListingArranger.arrange(all, with: options)
        generation += 1
        continuation.yield(snapshot())
    }

    /// Resolve a path only for an entry in the current listing.
    public func path(for entry: FileEntry) throws -> String {
        guard all.contains(entry), Self.isSafeName(entry.name) else {
            throw RemoteFileListingError.entryNotListed
        }
        return directory == "/" ? "/" + entry.name : directory + "/" + entry.name
    }

    private static func isValidMachine(_ value: String) -> Bool {
        guard !value.isEmpty, value.unicodeScalars.count <= 1_024,
              value.first != "-"
        else {
            return false
        }
        return value.unicodeScalars.allSatisfy {
            !CharacterSet.whitespacesAndNewlines.contains($0)
                && !CharacterSet.controlCharacters.contains($0)
        }
    }

    private static func normalizedDirectory(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.hasPrefix("/"),
              raw.unicodeScalars.count <= 4_096,
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0)
              })
        else {
            return nil
        }
        let components = raw.split(separator: "/", omittingEmptySubsequences: true)
        guard components.allSatisfy({ $0 != "." && $0 != ".." }) else {
            return nil
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    private static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty, name.unicodeScalars.count <= 255,
              name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return false
        }
        return name.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0)
        }
    }
}
