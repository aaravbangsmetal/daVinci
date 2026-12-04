import Foundation

/// Query and selection state for the finder field.
///
/// A value type so a controller can keep one and a test can exercise it
/// without AppKit. Every query change recomputes the whole visible list from
/// the immutable `FinderIndex`, which keeps results consistent with the text.
public struct FinderModel: Sendable {
    public private(set) var index: FinderIndex
    public private(set) var query: String
    public private(set) var results: [FinderResult]
    public private(set) var selection: Int
    public private(set) var connectionCandidate: FinderItem?
    public let limit: Int

    public init(items: [FinderItem] = [], limit: Int = 50) {
        self.limit = limit
        self.index = FinderIndex(items: items)
        self.query = ""
        self.results = index.search("", limit: limit)
        self.selection = 0
        self.connectionCandidate = nil
    }

    /// Replace the snapshot, keeping the current query. Selection returns to
    /// the best match, because the old row may no longer exist.
    public mutating func setItems(_ items: [FinderItem]) {
        index = FinderIndex(items: items)
        refresh()
    }

    public mutating func setQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        refresh()
    }

    /// A host typed into the field becomes the first row, so `user@host` can
    /// connect without a separate prompt.
    public mutating func setConnectionCandidate(_ item: FinderItem?) {
        guard item != connectionCandidate else { return }
        connectionCandidate = item
        refresh()
    }

    /// Move the selection, clamped to the result list.
    public mutating func moveSelection(by delta: Int) {
        guard !results.isEmpty else {
            selection = 0
            return
        }
        selection = min(max(0, selection + delta), results.count - 1)
    }

    public mutating func select(_ row: Int) {
        guard !results.isEmpty else {
            selection = 0
            return
        }
        selection = min(max(0, row), results.count - 1)
    }

    public var selectedResult: FinderResult? {
        guard results.indices.contains(selection) else { return nil }
        return results[selection]
    }

    private mutating func refresh() {
        var found = index.search(query, limit: limit)
        if let candidate = connectionCandidate,
           !found.contains(where: { $0.item.id == candidate.id }) {
            found.insert(
                FinderResult(item: candidate, score: .max, titleRanges: [], matchedTitle: true),
                at: 0
            )
            if found.count > limit { found.removeLast(found.count - limit) }
        }
        results = found
        selection = 0
    }
}
