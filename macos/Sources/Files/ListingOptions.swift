import Foundation

public enum FileSortKey: Sendable, Hashable {
    case name
    case size
    case modified
    case kind
}

/// How a listing is shown. Changing any option re-arranges the entries that
/// are already loaded; it never touches the disk.
public struct ListingOptions: Sendable, Equatable {
    public var sortKey: FileSortKey
    public var ascending: Bool
    /// Directories stay above files in both sort directions.
    public var directoriesFirst: Bool
    public var showHidden: Bool
    /// Typed text. Matches any part of a name, ignoring case and accents.
    public var filter: String

    public init(
        sortKey: FileSortKey = .name,
        ascending: Bool = true,
        directoriesFirst: Bool = true,
        showHidden: Bool = false,
        filter: String = ""
    ) {
        self.sortKey = sortKey
        self.ascending = ascending
        self.directoriesFirst = directoriesFirst
        self.showHidden = showHidden
        self.filter = filter
    }
}

public enum FileListingArranger {
    /// Filter, then sort. Pure, so it can run on any thread and is easy to test.
    public static func arrange(_ entries: [FileEntry], with options: ListingOptions) -> [FileEntry] {
        let needle = options.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = entries.filter { entry in
            if entry.isHidden && !options.showHidden { return false }
            if needle.isEmpty { return true }
            return entry.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        result.sort { isOrdered($0, $1, options) }
        return result
    }

    /// A strict order: ties fall back to the natural name order, then to the
    /// raw name, so equal entries never swap between runs.
    private static func isOrdered(_ a: FileEntry, _ b: FileEntry, _ options: ListingOptions) -> Bool {
        if options.directoriesFirst, (a.kind == .directory) != (b.kind == .directory) {
            return a.kind == .directory
        }
        var order = primary(a, b, options.sortKey)
        if order == 0 { order = natural(a.name, b.name) }
        if order == 0 { order = a.name < b.name ? -1 : (a.name == b.name ? 0 : 1) }
        return options.ascending ? order < 0 : order > 0
    }

    private static func primary(_ a: FileEntry, _ b: FileEntry, _ key: FileSortKey) -> Int {
        switch key {
        case .name:
            return natural(a.name, b.name)
        case .size:
            return a.size < b.size ? -1 : (a.size == b.size ? 0 : 1)
        case .modified:
            return a.modified < b.modified ? -1 : (a.modified == b.modified ? 0 : 1)
        case .kind:
            return rank(a.kind) - rank(b.kind)
        }
    }

    private static func rank(_ kind: FileKind) -> Int {
        switch kind {
        case .directory: 0
        case .file: 1
        case .symlink: 2
        case .other: 3
        }
    }

    /// Finder-style order, so `a2` comes before `a10`.
    private static func natural(_ a: String, _ b: String) -> Int {
        switch a.localizedStandardCompare(b) {
        case .orderedAscending: -1
        case .orderedSame: 0
        case .orderedDescending: 1
        }
    }
}
