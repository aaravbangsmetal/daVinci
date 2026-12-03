import Foundation

/// Chooses where a new tab or split starts.
///
/// A shell can report a directory that has since been deleted or replaced by
/// a file. Selection never creates anything: it walks from the reported path
/// toward the root and uses the nearest surviving directory, then the home
/// directory. The probe is injectable so the rules are testable without
/// depending on the file system.
public struct DirectoryFallback {
    public typealias Probe = (String) -> Bool

    public let home: String
    private let isDirectory: Probe

    public init(
        home: String = NSHomeDirectory(),
        isDirectory: @escaping Probe = DirectoryFallback.fileSystemDirectory
    ) {
        self.home = home
        self.isDirectory = isDirectory
    }

    /// The nearest existing ancestor of `path`. A missing, empty or relative
    /// path yields the home directory, or `/` when home is unavailable.
    public func nearestExisting(_ path: String?) -> String {
        guard var candidate = Self.absolute(path) else { return fallback() }
        while true {
            if isDirectory(candidate) { return candidate }
            if candidate == "/" { break }
            let parent = (candidate as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == candidate { break }
            candidate = parent
        }
        return fallback()
    }

    /// The directory a new tab or split opens in. `source` is the active
    /// pane's current directory: the shell report when present, otherwise the
    /// process fallback. A deleted source resolves to its nearest parent.
    public func newPaneDirectory(from source: String?) -> String {
        nearestExisting(source)
    }

    private func fallback() -> String {
        let home = Self.absolute(self.home)
        if let home, isDirectory(home) { return home }
        return "/"
    }

    private static func absolute(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// The default probe. Symbolic links are followed, and a path that is not
    /// a directory counts as missing.
    public static func fileSystemDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}
