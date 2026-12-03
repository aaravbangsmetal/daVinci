import AppKit
import Foundation

/// A file path found in terminal output. Line and column are one-based when a
/// `path:line:column` suffix was present.
public struct FileLink: Equatable, Sendable {
    public var path: String
    public var line: Int?
    public var column: Int?

    public init(path: String, line: Int? = nil, column: Int? = nil) {
        self.path = path
        self.line = line
        self.column = column
    }

    public var fileURL: URL {
        URL(fileURLWithPath: path)
    }

    public var displayString: String {
        var value = path
        if let line {
            value += ":\(line)"
            if let column {
                value += ":\(column)"
            }
        }
        return value
    }
}

public enum LinkTarget: Equatable, Sendable {
    case url(URL)
    case file(FileLink)

    /// What the hover preview shows. For an explicit hyperlink this is the
    /// URI from OSC 8, never the text the program painted on screen.
    public var displayString: String {
        switch self {
        case .url(let url): return url.absoluteString
        case .file(let file): return file.displayString
        }
    }
}

public struct TerminalLink: Equatable, Sendable {
    public var target: LinkTarget
    public var text: String
    public var row: Int
    public var column: Int
    public var endRow: Int
    public var endColumn: Int

    public init(
        target: LinkTarget,
        text: String,
        row: Int,
        column: Int,
        endRow: Int,
        endColumn: Int
    ) {
        self.target = target
        self.text = text
        self.row = row
        self.column = column
        self.endRow = endRow
        self.endColumn = endColumn
    }
}

/// Find and validate links in a resolved terminal frame. The resolver is
/// deliberately independent of event handling so spoofing and scheme rules
/// can be tested without a window.
@MainActor
public final class LinkResolver {
    public static let defaultSchemes: Set<String> = ["http", "https", "mailto"]

    public var approvedSchemes: Set<String>
    public var workingDirectory: String
    public var homeDirectory: String
    private let fileExists: (String) -> Bool

    public init(
        approvedSchemes: Set<String> = LinkResolver.defaultSchemes,
        workingDirectory: String = FileManager.default.currentDirectoryPath,
        homeDirectory: String = NSHomeDirectory(),
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.approvedSchemes = approvedSchemes
        self.workingDirectory = workingDirectory
        self.homeDirectory = homeDirectory
        self.fileExists = fileExists
    }

    /// Resolve the link under a view point. `hyperlinkURI` reads the mirror's
    /// explicit OSC 8 URI for a viewport `(column, row)`; it must win over any
    /// URL-looking text painted in the cell.
    public func link(
        at point: CGPoint,
        in bounds: CGRect,
        frame: TerminalFrame,
        metrics: TerminalMetrics,
        hyperlinkURI: ((Int, Int) -> String?)? = nil
    ) -> TerminalLink? {
        guard let position = cellPosition(
            at: point,
            in: bounds,
            frame: frame,
            metrics: metrics
        ) else { return nil }
        return link(
            row: position.row,
            column: position.column,
            in: frame,
            hyperlinkURI: hyperlinkURI
        )
    }

    public func link(
        row: Int,
        column: Int,
        in frame: TerminalFrame,
        hyperlinkURI: ((Int, Int) -> String?)? = nil
    ) -> TerminalLink? {
        let resolved = frame.resolve()
        guard row >= 0, row < resolved.rows.count else { return nil }
        let cells = resolved.rows[row].cells
        guard column >= 0, column < cells.count else { return nil }

        let lead = leadingColumn(in: cells, at: column)

        if cells[lead].isHyperlink {
            // An explicit link owns its whole run. If the URI is missing or
            // unapproved, report nothing rather than falling back to the
            // displayed text, which is exactly the spoof this guards against.
            guard let raw = hyperlinkURI?(lead, row) ?? hyperlinkURI?(column, row) else {
                return nil
            }
            guard let target = explicitTarget(raw) else { return nil }
            let range = hyperlinkRun(in: resolved, row: row, column: lead)
            return TerminalLink(
                target: target,
                text: visibleText(in: resolved, rows: range.rows, columns: range.start...range.end),
                row: row,
                column: lead,
                endRow: row,
                endColumn: range.end
            )
        }

        guard let line = logicalLine(containing: row, in: resolved) else { return nil }
        guard let index = line.positions.firstIndex(where: { $0.row == row && $0.column == lead }) else {
            return nil
        }
        guard let token = token(containing: index, in: line.characters) else { return nil }
        let text = String(line.characters[token])
        guard let target = implicitTarget(text) else { return nil }

        let tokenColumns = line.positions[token]
        let first = tokenColumns.first ?? (row: row, column: lead)
        let last = tokenColumns.last ?? (row: row, column: lead)
        return TerminalLink(
            target: target,
            text: text,
            row: first.row,
            column: first.column,
            endRow: last.row,
            endColumn: last.column
        )
    }

    /// True when a URL may be handed to the operating system.
    public func isApproved(_ url: URL) -> Bool {
        Self.isApproved(url, schemes: approvedSchemes)
    }

    public static func isApproved(_ url: URL, schemes: Set<String> = defaultSchemes) -> Bool {
        guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else {
            return false
        }
        guard !hasUnsafeCharacters(url.absoluteString) else { return false }
        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return false }
        case "mailto":
            guard !url.path.isEmpty else { return false }
        default:
            break
        }
        return true
    }

    private func explicitTarget(_ raw: String) -> LinkTarget? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), isApproved(url) else {
            return nil
        }
        return .url(url)
    }

    private func implicitTarget(_ raw: String) -> LinkTarget? {
        if let urlTarget = urlTarget(raw) { return urlTarget }
        return fileTarget(raw)
    }

    private func urlTarget(_ raw: String) -> LinkTarget? {
        guard let url = URL(string: raw), isApproved(url) else { return nil }
        return .url(url)
    }

    private func fileTarget(_ raw: String) -> LinkTarget? {
        var path = raw
        var line: Int?
        var column: Int?

        // A trailing `:line[:column]` is a navigation hint, not part of the
        // path. Keep any other colon so URLs that fell through stay intact.
        let parts = path.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 2, let last = Int(parts[parts.count - 1]), last > 0 {
            if parts.count >= 3, let prior = Int(parts[parts.count - 2]), prior > 0 {
                line = prior
                column = last
                path = parts.dropLast(2).joined(separator: ":")
            } else {
                line = last
                path = parts.dropLast(1).joined(separator: ":")
            }
        }

        guard looksLikePath(path) else { return nil }
        let expanded = expand(path)
        guard fileExists(expanded) else { return nil }
        return .file(FileLink(path: expanded, line: line, column: column))
    }

    private func looksLikePath(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        // Without a separator we only trust a file that actually exists, so
        // ordinary prose ending in a dot is not treated as a path.
        return value.contains("/") || value.hasPrefix("~") || value.hasPrefix(".")
    }

    private func expand(_ path: String) -> String {
        let expanded: String
        if path == "~" {
            expanded = homeDirectory
        } else if path.hasPrefix("~/") {
            expanded = homeDirectory + String(path.dropFirst())
        } else if path.hasPrefix("/") {
            expanded = path
        } else {
            expanded = workingDirectory + "/" + path
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private func cellPosition(
        at point: CGPoint,
        in bounds: CGRect,
        frame: TerminalFrame,
        metrics: TerminalMetrics
    ) -> (row: Int, column: Int)? {
        let resolved = frame.resolve()
        guard !resolved.rows.isEmpty,
              bounds.width > 0, bounds.height > 0,
              metrics.cellWidth > 0, metrics.cellHeight > 0
        else { return nil }

        let x = point.x - bounds.minX
        let y = bounds.maxY - point.y
        guard x >= 0, y >= 0, x < bounds.width, y < bounds.height else { return nil }

        let row = Int(y / metrics.cellHeight)
        let column = Int(x / metrics.cellWidth)
        guard row < resolved.rows.count, column < frame.columns else { return nil }
        return (row, column)
    }

    private func leadingColumn(in cells: [TerminalCell], at column: Int) -> Int {
        var lead = column
        while lead > 0, cells[lead].isContinuation {
            lead -= 1
        }
        return lead
    }

    private func hyperlinkRun(
        in resolved: ResolvedFrame,
        row: Int,
        column: Int
    ) -> (rows: [Int], start: Int, end: Int) {
        var start = column
        var end = column
        let cells = resolved.rows[row].cells
        while start > 0, cells[start - 1].isHyperlink || cells[start - 1].isContinuation {
            start -= 1
        }
        while end + 1 < cells.count, cells[end + 1].isHyperlink || cells[end + 1].isContinuation {
            end += 1
        }
        return ([row], start, end)
    }

    private func visibleText(
        in resolved: ResolvedFrame,
        rows: [Int],
        columns: ClosedRange<Int>
    ) -> String {
        var text = ""
        for row in rows where row >= 0 && row < resolved.rows.count {
            let cells = resolved.rows[row].cells
            guard !cells.isEmpty else { continue }
            let lower = max(0, columns.lowerBound)
            let upper = min(cells.count - 1, columns.upperBound)
            guard lower <= upper else { continue }
            for cell in cells[lower...upper] where !cell.isContinuation {
                text += cell.text
            }
        }
        return text
    }

    private struct LogicalLine {
        var characters: [Character]
        var positions: [(row: Int, column: Int)]
    }

    private func logicalLine(containing row: Int, in resolved: ResolvedFrame) -> LogicalLine? {
        guard row >= 0, row < resolved.rows.count else { return nil }

        var start = row
        while start > 0, resolved.rows[start - 1].softWrapped {
            start -= 1
        }
        var end = row
        while end < resolved.rows.count - 1, resolved.rows[end].softWrapped {
            end += 1
        }

        var characters: [Character] = []
        var positions: [(row: Int, column: Int)] = []
        for current in start...end {
            let cells = resolved.rows[current].cells
            for (column, cell) in cells.enumerated() where !cell.isContinuation {
                for character in cell.text {
                    characters.append(character)
                    positions.append((current, column))
                }
            }
        }
        return LogicalLine(characters: characters, positions: positions)
    }

    private func token(containing index: Int, in characters: [Character]) -> Range<Int>? {
        guard index >= 0, index < characters.count else { return nil }
        var start = index
        var end = index
        while start > 0, !characters[start - 1].isWhitespace {
            start -= 1
        }
        while end + 1 < characters.count, !characters[end + 1].isWhitespace {
            end += 1
        }

        // Strip surrounding prose punctuation before deciding what the token
        // is. Balanced parentheses stay part of a URL.
        let leading = Set("\"'`(<[{")
        let trailing = Set("\"'`.,;:!?>]}\u{2019}\u{201D}")
        var trimmedStart = start
        var trimmedEnd = end
        while trimmedStart <= trimmedEnd, leading.contains(characters[trimmedStart]) {
            trimmedStart += 1
        }
        while trimmedStart <= trimmedEnd {
            let character = characters[trimmedEnd]
            if trailing.contains(character) {
                trimmedEnd -= 1
                continue
            }
            if character == ")" {
                let slice = characters[trimmedStart...trimmedEnd]
                let opens = slice.filter { $0 == "(" }.count
                let closes = slice.filter { $0 == ")" }.count
                if closes > opens {
                    trimmedEnd -= 1
                    continue
                }
            }
            break
        }
        guard trimmedStart <= trimmedEnd else { return nil }
        return trimmedStart..<(trimmedEnd + 1)
    }

    private static func hasUnsafeCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            let code = scalar.value
            return code < 0x20
                || code == 0x7F
                || (0x202A...0x202E).contains(code)
                || (0x2066...0x2069).contains(code)
                || code == 0x200E
                || code == 0x200F
        }
    }
}

@MainActor
public protocol LinkOpening: AnyObject {
    @discardableResult
    func open(_ target: LinkTarget) -> Bool
}

/// The system opener. URLs go to the default browser or mail client; files go
/// to the user's default application for that file, which for source files is
/// their editor.
@MainActor
public final class WorkspaceLinkOpener: LinkOpening {
    public init() {}

    @discardableResult
    public func open(_ target: LinkTarget) -> Bool {
        switch target {
        case .url(let url):
            guard LinkResolver.isApproved(url) else { return false }
            return NSWorkspace.shared.open(url)
        case .file(let file):
            return NSWorkspace.shared.open(file.fileURL)
        }
    }
}
