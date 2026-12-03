import Foundation

/// A successful fuzzy match: a ranking score and the matched runs.
///
/// `ranges` are offsets into the case- and diacritic-folded text, merged so
/// adjacent characters form one range. A view can use them to emphasise the
/// matching characters; a mismatch only means the text folded to a different
/// length, so callers clamp before drawing.
public struct FuzzyMatch: Equatable, Sendable {
    public let score: Int
    public let ranges: [Range<Int>]

    public init(score: Int, ranges: [Range<Int>]) {
        self.score = score
        self.ranges = ranges
    }
}

/// Subsequence matcher for the ⌘K field.
///
/// The query must appear in order, not necessarily contiguously. Ranking
/// prefers an exact prefix, then consecutive runs and word starts, and
/// penalises the gaps it had to skip. Folding makes matching independent of
/// case, diacritics and full/half width.
public enum FuzzyMatcher {
    private static let consecutiveBonus = 8
    private static let boundaryBonus = 12
    private static let startBonus = 18
    private static let prefixBonus = 40
    private static let exactBonus = 40
    private static let maximumGapPenalty = 10

    /// Match `query` against `text`, or nil when `query` is not a subsequence.
    public static func match(_ query: String, in text: String) -> FuzzyMatch? {
        let needle = normalize(query)
        if needle.isEmpty {
            return FuzzyMatch(score: 0, ranges: [])
        }
        let haystack = normalize(text)
        guard needle.count <= haystack.count else { return nil }

        var positions: [Int] = []
        positions.reserveCapacity(needle.count)
        var cursor = 0
        for character in needle {
            var found = false
            while cursor < haystack.count {
                if haystack[cursor] == character {
                    positions.append(cursor)
                    cursor += 1
                    found = true
                    break
                }
                cursor += 1
            }
            guard found else { return nil }
        }

        var score = 0
        var previous = -2
        for (order, position) in positions.enumerated() {
            score += 2
            if position == previous + 1 {
                score += consecutiveBonus
            } else if order > 0 {
                score -= min(position - previous - 1, maximumGapPenalty)
            }
            if position == 0 {
                score += startBonus
            } else if isBoundary(haystack[position - 1]) {
                score += boundaryBonus
            }
            previous = position
        }

        let isContiguousPrefix = positions.count == needle.count
            && positions.first == 0
            && positions.last == needle.count - 1
        if isContiguousPrefix {
            score += max(0, prefixBonus - (haystack.count - needle.count))
        }
        if positions.count == haystack.count && haystack.count == needle.count {
            score += exactBonus
        }

        return FuzzyMatch(score: score, ranges: mergedRanges(positions))
    }

    private static func normalize(_ text: String) -> [Character] {
        Array(
            text.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
        )
    }

    private static func isBoundary(_ character: Character) -> Bool {
        switch character {
        case " ", "-", "_", "/", "\\", ".", ":", "(", "[", "@":
            true
        default:
            false
        }
    }

    private static func mergedRanges(_ positions: [Int]) -> [Range<Int>] {
        guard let first = positions.first else { return [] }
        var ranges: [Range<Int>] = []
        var start = first
        var end = first + 1
        for position in positions.dropFirst() {
            if position == end {
                end += 1
            } else {
                ranges.append(start..<end)
                start = position
                end = position + 1
            }
        }
        ranges.append(start..<end)
        return ranges
    }
}
