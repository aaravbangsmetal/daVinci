import Foundation

/// Bounded, most-recent-first directory history for the finder.
///
/// Directories arrive from shell integration (OSC 7) and from pane working
/// directories. The list is small and deduplicated; recording a path that is
/// already present moves it to the front instead of adding a second row.
public struct RecentDirectories: Sendable {
    public let capacity: Int
    public private(set) var paths: [String]

    public init(capacity: Int = 20, paths: [String] = []) {
        self.capacity = max(0, capacity)
        self.paths = []
        for path in paths.reversed() {
            record(path)
        }
    }

    /// Record a visited directory. Empty paths and duplicates are ignored;
    /// a duplicate already in the list moves to the front.
    public mutating func record(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, capacity > 0 else { return }
        let normalized = Self.normalize(trimmed)
        paths.removeAll { $0 == normalized }
        paths.insert(normalized, at: 0)
        if paths.count > capacity {
            paths.removeLast(paths.count - capacity)
        }
    }

    public mutating func remove(_ path: String) {
        let normalized = Self.normalize(path)
        paths.removeAll { $0 == normalized }
    }

    /// Rows in the order the finder should show them: newest first.
    public func finderItems() -> [FinderItem] {
        paths.map { path in
            FinderItem(
                id: .directory(path),
                kind: .recentDirectory,
                title: Self.title(for: path),
                detail: path,
                keywords: [path],
                action: .openDirectory(path)
            )
        }
    }

    private static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func title(for path: String) -> String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty ? path : last
    }
}
