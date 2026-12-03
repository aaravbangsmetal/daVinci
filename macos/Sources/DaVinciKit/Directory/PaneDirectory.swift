import Foundation

/// Tracks the current directory of one pane.
///
/// A shell report (OSC 7) is preferred because it follows `cd` immediately.
/// The process cwd from P1.6 is the fallback when the shell reports nothing or
/// a report is rejected. A report for another machine never changes the path.
public struct PaneDirectory: Equatable, Sendable {
    public private(set) var report: String?
    public private(set) var processDirectory: String?

    public init(report: String? = nil, processDirectory: String? = nil) {
        self.report = report
        self.processDirectory = processDirectory
    }

    /// The shell's path when it has supplied one, otherwise the on-demand
    /// process cwd. Nil means neither fact is known yet.
    public var current: String? {
        report ?? processDirectory
    }

    /// Applies an OSC 7 payload. Returns true only when it parsed, named this
    /// host, and replaced the report. A rejected payload leaves state intact.
    @discardableResult
    public mutating func acceptOSC7(_ payload: String, from host: HostIdentity) -> Bool {
        guard let parsed = DirectoryReport.parse(payload), parsed.isFor(host) else {
            return false
        }
        report = parsed.path
        return true
    }

    /// Forgets the shell report, for example after the shell exits, so the
    /// process cwd or the fallback is used again.
    public mutating func clearReport() {
        report = nil
    }

    public mutating func setProcessDirectory(_ path: String?) {
        processDirectory = path
    }

    /// Where a new tab or split opened from this pane starts. Both inherit the
    /// same pane directory, and a deleted directory yields its nearest parent.
    public func newPaneDirectory(fallback: DirectoryFallback) -> String {
        fallback.newPaneDirectory(from: current)
    }
}
