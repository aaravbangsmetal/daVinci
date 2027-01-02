import Foundation

/// One row offered to find. Plain text is enough for matching; `columns` is
/// present only when a row contains a wide glyph, so the common path keeps one
/// column per character without a per-cell allocation.
public struct FindLine: Equatable, Sendable {
    public let id: LineID
    public let text: String
    /// Cell column for every character boundary, including the end boundary.
    /// Nil means each character occupies one cell.
    public let columns: [Int]?

    public init(id: LineID, text: String, columns: [Int]? = nil) {
        self.id = id
        self.text = text
        self.columns = columns
    }

    /// Build a search row from retained terminal content. A row without wide
    /// glyphs avoids the column table; only cells whose display width differs
    /// from their character count need it.
    public init(line: TerminalLine) {
        let text = line.text
        var needsColumns = false
        for cell in line.cells where !cell.isContinuation {
            if Int(cell.width) != cell.text.count {
                needsColumns = true
                break
            }
        }

        if needsColumns {
            var columns: [Int] = []
            columns.reserveCapacity(text.count + 1)
            var column = 0
            for cell in line.cells {
                if cell.isContinuation { continue }
                for _ in 0..<cell.text.count {
                    columns.append(column)
                }
                column += max(1, Int(cell.width))
            }
            columns.append(column)
            self.init(
                id: line.id,
                text: text,
                columns: columns.count == text.count + 1 ? columns : nil
            )
        } else {
            self.init(id: line.id, text: text)
        }
    }

    public func column(atCharacterOffset offset: Int) -> Int {
        guard let columns else { return max(0, offset) }
        guard !columns.isEmpty else { return 0 }
        let index = min(max(0, offset), columns.count - 1)
        return columns[index]
    }

    public var cellLength: Int {
        if let columns, let last = columns.last { return max(0, last) }
        return text.count
    }
}

public struct FindOptions: Equatable, Sendable {
    public var caseSensitive: Bool

    public init(caseSensitive: Bool = false) {
        self.caseSensitive = caseSensitive
    }
}

public struct FindMatch: Equatable, Sendable {
    /// Index into the content snapshot, oldest row first.
    public let lineIndex: Int
    public let lineID: LineID
    /// Inclusive cell column where the match starts.
    public let startColumn: Int
    /// Exclusive cell column where the match ends.
    public let endColumn: Int

    public init(lineIndex: Int, lineID: LineID, startColumn: Int, endColumn: Int) {
        self.lineIndex = lineIndex
        self.lineID = lineID
        self.startColumn = startColumn
        self.endColumn = endColumn
    }

    public var cellLength: Int {
        max(0, endColumn - startColumn)
    }
}

public struct FindHighlight: Equatable, Sendable {
    public let match: FindMatch
    public let isCurrent: Bool

    public init(match: FindMatch, isCurrent: Bool) {
        self.match = match
        self.isCurrent = isCurrent
    }
}

public enum FindPhase: Equatable, Sendable {
    case idle
    case searching(scannedLines: Int, totalLines: Int)
    case finished
}

/// Incremental, cancellable search over retained terminal content.
///
/// Typing only changes the query and resets the scan cursor; it never walks
/// the content. `searchStep` searches whole rows until its time budget is
/// spent, so a 10 MiB history is covered across many display turns instead of
/// blocking the main thread. Match positions are bounded; `matchCount` remains
/// exact even after the stored list stops growing.
public struct FindSession: Sendable {
    public private(set) var query: String = ""
    public private(set) var options: FindOptions
    public private(set) var phase: FindPhase = .idle
    /// Exact number of matches found so far, including matches beyond the
    /// stored list.
    public private(set) var matchCount: Int = 0
    /// Matches available for navigation and highlighting, in content order.
    public private(set) var matches: [FindMatch] = []
    public private(set) var matchesTruncated = false
    public private(set) var currentIndex: Int?
    public private(set) var scannedLineCount: Int = 0
    public private(set) var totalLineCount: Int = 0

    public let maxStoredMatches: Int
    private var lines: [FindLine] = []
    private var contentVersion: UInt64?
    // A search visits each line once, appending its matches contiguously.
    // Index only stored matches so the same cap bounds the index.
    private var storedRanges: [LineID: Range<Int>] = [:]
    private var hasRepeatedMatchIDs = false

    public init(maxStoredMatches: Int = 200_000, options: FindOptions = FindOptions()) {
        self.maxStoredMatches = max(0, maxStoredMatches)
        self.options = options
    }

    public var isSearching: Bool {
        if case .searching = phase { return true }
        return false
    }

    public var currentMatch: FindMatch? {
        guard let currentIndex, matches.indices.contains(currentIndex) else { return nil }
        return matches[currentIndex]
    }

    public var highlights: [FindHighlight] {
        matches.enumerated().map { index, match in
            FindHighlight(match: match, isCurrent: index == currentIndex)
        }
    }

    /// Visit matches in search order, even if the frame has reordered rows.
    /// A repeated frame ID keeps its first row, just as firstIndex would.
    func forEachMatch(
        in frameLines: [TerminalLine],
        _ visit: (_ row: Int, _ index: Int, _ match: FindMatch) -> Void
    ) {
        guard !frameLines.isEmpty, !matches.isEmpty else { return }
        // A single matching line needs just one lookup and no scratch maps.
        if storedRanges.count == 1, let id = matches.first?.lineID {
            if let row = frameLines.firstIndex(where: { $0.id == id }) {
                for index in matches.indices { visit(row, index, matches[index]) }
            }
            return
        }
        var rows: [LineID: Int] = [:]
        rows.reserveCapacity(frameLines.count)
        for (row, line) in frameLines.enumerated() where rows[line.id] == nil {
            rows[line.id] = row
        }
        if hasRepeatedMatchIDs {
            // One range cannot represent disjoint occurrences of a line ID.
            for (index, match) in matches.enumerated() {
                if let row = rows[match.lineID] { visit(row, index, match) }
            }
            return
        }
        var spans: [(row: Int, range: Range<Int>)] = []
        for (id, row) in rows {
            if let range = storedRanges[id] { spans.append((row, range)) }
        }
        spans.sort { $0.range.lowerBound < $1.range.lowerBound }
        for (row, range) in spans {
            for index in range { visit(row, index, matches[index]) }
        }
    }

    /// Preserve results only for the unchanged, already searched prefix.
    /// A progress line can change text or cell widths without changing ID.
    public mutating func setContent(_ newLines: [FindLine], version: UInt64) {
        if contentVersion == version { return }
        contentVersion = version

        let shared = min(scannedLineCount, newLines.count)
        var commonPrefix = 0
        while commonPrefix < shared, lines[commonPrefix] == newLines[commonPrefix] {
            commonPrefix += 1
        }

        lines = newLines
        totalLineCount = newLines.count

        guard !query.isEmpty else {
            resetSearch()
            phase = .idle
            return
        }

        if commonPrefix < scannedLineCount {
            // A truncated list lacks exact per-row counts. Rebuild it, or
            // any ambiguous index, through the existing time-sliced search.
            if commonPrefix == 0 || matchesTruncated || hasRepeatedMatchIDs {
                resetSearch()
                return
            }
            while let last = matches.last, last.lineIndex >= commonPrefix {
                guard let range = storedRanges.removeValue(forKey: last.lineID) else {
                    resetSearch()
                    return
                }
                matches.removeLast(range.count)
            }
            scannedLineCount = commonPrefix
            matchCount = matches.count
            if let currentIndex, currentIndex >= matchCount {
                self.currentIndex = matches.isEmpty ? nil : 0
            }
        }
        phase = scannedLineCount == totalLineCount
            ? .finished
            : .searching(scannedLines: scannedLineCount, totalLines: totalLineCount)
    }

    /// Change the query. Returns true when the search was reset. This never
    /// scans content, so it is safe to call from a text-change callback.
    @discardableResult
    public mutating func update(query newQuery: String, options newOptions: FindOptions? = nil) -> Bool {
        let resolved = newOptions ?? options
        guard newQuery != query || resolved != options else { return false }
        query = newQuery
        options = resolved
        resetSearch()
        return true
    }

    /// Search rows until `budgetSeconds` has elapsed. Always scans at least
    /// one row so an exhausted or zero budget still makes progress. Returns
    /// true while rows remain.
    @discardableResult
    public mutating func searchStep(
        budgetSeconds: Double = 0.004,
        now: () -> TimeInterval = FindSession.systemTime
    ) -> Bool {
        guard !query.isEmpty else {
            phase = .idle
            return false
        }
        guard scannedLineCount < totalLineCount else {
            phase = .finished
            return false
        }

        let start = now()
        let needle = query
        let compareOptions: String.CompareOptions = options.caseSensitive
            ? []
            : [.caseInsensitive]

        while scannedLineCount < totalLineCount {
            let index = scannedLineCount
            let startIndex = matches.count
            search(line: lines[index], lineIndex: index, needle: needle, options: compareOptions)
            if startIndex < matches.count, !hasRepeatedMatchIDs {
                let id = lines[index].id
                if storedRanges.updateValue(startIndex..<matches.count, forKey: id) != nil {
                    hasRepeatedMatchIDs = true
                    storedRanges.removeAll()
                }
            }
            scannedLineCount += 1
            if now() - start >= budgetSeconds {
                break
            }
        }

        if scannedLineCount >= totalLineCount {
            phase = .finished
            return false
        }
        phase = .searching(scannedLines: scannedLineCount, totalLines: totalLineCount)
        return true
    }

    @discardableResult
    public mutating func next() -> FindMatch? {
        guard !matches.isEmpty else { return nil }
        if let currentIndex {
            self.currentIndex = (currentIndex + 1) % matches.count
        } else {
            currentIndex = 0
        }
        return currentMatch
    }

    @discardableResult
    public mutating func previous() -> FindMatch? {
        guard !matches.isEmpty else { return nil }
        if let currentIndex {
            self.currentIndex = (currentIndex - 1 + matches.count) % matches.count
        } else {
            currentIndex = matches.count - 1
        }
        return currentMatch
    }

    public mutating func clear() {
        query = ""
        resetSearch()
        phase = .idle
    }

    public static func systemTime() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private mutating func resetSearch() {
        scannedLineCount = 0
        matches = []
        storedRanges.removeAll()
        hasRepeatedMatchIDs = false
        matchCount = 0
        matchesTruncated = false
        currentIndex = nil
        totalLineCount = lines.count
        phase = query.isEmpty || totalLineCount == 0
            ? (query.isEmpty ? .idle : .finished)
            : .searching(scannedLines: 0, totalLines: totalLineCount)
    }

    private mutating func search(
        line: FindLine,
        lineIndex: Int,
        needle: String,
        options: String.CompareOptions
    ) {
        let text = line.text
        guard !text.isEmpty else { return }

        var searchStart = text.startIndex
        while searchStart < text.endIndex {
            guard let range = text.range(
                of: needle,
                options: options,
                range: searchStart..<text.endIndex,
                locale: nil
            ) else { break }

            let startOffset = text.distance(from: text.startIndex, to: range.lowerBound)
            let endOffset = text.distance(from: text.startIndex, to: range.upperBound)
            let startColumn = line.column(atCharacterOffset: startOffset)
            let endColumn = line.column(atCharacterOffset: endOffset)
            record(
                FindMatch(
                    lineIndex: lineIndex,
                    lineID: line.id,
                    startColumn: startColumn,
                    endColumn: endColumn
                )
            )

            guard range.upperBound > searchStart else { break }
            searchStart = range.upperBound
        }
    }

    private mutating func record(_ match: FindMatch) {
        if matchCount < Int.max {
            matchCount += 1
        }
        if matches.count < maxStoredMatches {
            matches.append(match)
            if currentIndex == nil {
                currentIndex = 0
            }
        } else {
            matchesTruncated = true
        }
    }
}
