import Foundation

/// A ranked row. `titleRanges` are folded-text offsets for highlighting the
/// title; they are empty when the match came from the detail or a keyword.
public struct FinderResult: Identifiable, Equatable, Sendable {
    public let item: FinderItem
    public let score: Int
    public let titleRanges: [Range<Int>]
    /// True when the row matched on its title rather than its detail or
    /// keywords. The index ranks every title match above every other match.
    public let matchedTitle: Bool

    public var id: FinderItemID { item.id }

    public init(item: FinderItem, score: Int, titleRanges: [Range<Int>], matchedTitle: Bool) {
        self.item = item
        self.score = score
        self.titleRanges = titleRanges
        self.matchedTitle = matchedTitle
    }
}

/// An immutable snapshot of everything the finder can reach.
///
/// The index holds values only. A host can rebuild it from its pane, tab,
/// window, directory and command state on every presentation, then query it
/// without touching the workspace.
public struct FinderIndex: Sendable {
    public let items: [FinderItem]
    private let order: [FinderItemID: Int]

    public init(items: [FinderItem] = []) {
        self.items = items
        var order: [FinderItemID: Int] = [:]
        order.reserveCapacity(items.count)
        for (index, item) in items.enumerated() where order[item.id] == nil {
            order[item.id] = index
        }
        self.order = order
    }

    /// Search the snapshot. An empty or whitespace-only query returns the
    /// first `limit` items in host order. `limit` of zero or less is
    /// unlimited.
    public func search(_ query: String, limit: Int = 50) -> [FinderResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            var unique: [FinderResult] = []
            var seen: Set<FinderItemID> = []
            for item in items where seen.insert(item.id).inserted {
                unique.append(
                    FinderResult(item: item, score: 0, titleRanges: [], matchedTitle: false)
                )
                if limit > 0 && unique.count == limit { break }
            }
            return unique
        }

        var results: [FinderResult] = []
        results.reserveCapacity(min(items.count, 256))
        var seen: Set<FinderItemID> = []
        seen.reserveCapacity(min(items.count, 256))

        for item in items {
            guard seen.insert(item.id).inserted else { continue }
            guard let match = bestMatch(trimmed, in: item) else { continue }
            results.append(
                FinderResult(
                    item: item,
                    score: match.score,
                    titleRanges: match.titleRanges,
                    matchedTitle: match.matchedTitle
                )
            )
        }

        results.sort { lhs, rhs in
            if lhs.matchedTitle != rhs.matchedTitle { return lhs.matchedTitle }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.title.count != rhs.item.title.count {
                return lhs.item.title.count < rhs.item.title.count
            }
            return (order[lhs.item.id] ?? .max) < (order[rhs.item.id] ?? .max)
        }

        if limit > 0 && results.count > limit {
            results.removeLast(results.count - limit)
        }
        return results
    }

    private struct Scored {
        let score: Int
        let titleRanges: [Range<Int>]
        let matchedTitle: Bool
    }

    /// A title match always wins over a detail or keyword match, so a row
    /// named for the query cannot be pushed below one that merely mentions it.
    private func bestMatch(_ query: String, in item: FinderItem) -> Scored? {
        if let match = FuzzyMatcher.match(query, in: item.title) {
            return Scored(score: match.score, titleRanges: match.ranges, matchedTitle: true)
        }
        if let match = FuzzyMatcher.match(query, in: item.detail) {
            return Scored(score: match.score, titleRanges: [], matchedTitle: false)
        }
        for keyword in item.keywords {
            if let match = FuzzyMatcher.match(query, in: keyword) {
                return Scored(score: match.score, titleRanges: [], matchedTitle: false)
            }
        }
        return nil
    }
}
