import Foundation

/// A tab's visible name and where it came from.
///
/// An explicit rename always wins. Otherwise the program's own title is used,
/// and only when that is absent does the working directory supply a name.
/// Program titles and paths are untrusted, so they are cleaned and bounded
/// before they reach the strip.
public struct TabTitle: Equatable, Sendable {
    /// The last-resort session name. A pane header never uses this; it shows
    /// the pane's own directory or neutral starting title instead.
    public static let fallback = "Session"
    public static let maximumLength = 256

    public private(set) var explicitName: String?
    public private(set) var programTitle: String?
    public private(set) var directory: String?

    public init(
        explicitName: String? = nil,
        programTitle: String? = nil,
        directory: String? = nil
    ) {
        self.explicitName = TabTitle.clean(explicitName)
        self.programTitle = TabTitle.clean(programTitle)
        self.directory = TabTitle.clean(directory)
    }

    /// Rename the tab. An empty or whitespace-only name clears the override
    /// so the program or directory title becomes visible again.
    public mutating func rename(_ name: String?) {
        explicitName = TabTitle.clean(name)
    }

    public mutating func setProgramTitle(_ title: String?) {
        programTitle = TabTitle.clean(title)
    }

    public mutating func setDirectory(_ path: String?) {
        directory = TabTitle.clean(path)
    }

    /// The name to draw. Never empty.
    public var display: String {
        if let explicitName {
            return explicitName
        }
        if let programTitle {
            return programTitle
        }
        if let directory {
            return TabTitle.directoryName(directory)
        }
        return TabTitle.fallback
    }

    public var isRenamed: Bool { explicitName != nil }

    /// Collapse whitespace, drop other control characters and cap length.
    /// Returns nil for a value that is empty after cleaning.
    public static func clean(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }

        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        var written = 0

        for scalar in value.unicodeScalars {
            if written >= maximumLength { break }
            let properties = scalar.properties
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || properties.generalCategory == .control
                || properties.generalCategory == .lineSeparator
                || properties.generalCategory == .paragraphSeparator
            {
                pendingSpace = !scalars.isEmpty
                continue
            }
            if pendingSpace {
                scalars.append(" ")
                written += 1
                pendingSpace = false
                if written >= maximumLength { break }
            }
            scalars.append(scalar)
            written += 1
        }

        let cleaned = String(scalars)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The last path component, so a tab says `daVinci` rather than
    /// `/Users/me/code/daVinci`. The root directory keeps its slash.
    static func directoryName(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed == "/" {
            return "/"
        }
        let name = trimmed.split(separator: "/", omittingEmptySubsequences: true).last
        guard let name, !name.isEmpty else {
            return TabTitle.fallback
        }
        return String(name)
    }
}
