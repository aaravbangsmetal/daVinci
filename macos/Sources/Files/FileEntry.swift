import Foundation

/// What a directory entry is. A symlink is never followed, so a link to a
/// directory is still `.symlink`.
public enum FileKind: Sendable, Hashable {
    case directory
    case file
    case symlink
    case other
}

/// One name in a directory. Names are untrusted text and are only ever
/// compared and shown, never used to build a path outside the listed folder.
public struct FileEntry: Sendable, Hashable {
    public let name: String
    public let kind: FileKind
    public let size: Int64
    public let modified: Date
    public let isHidden: Bool

    public init(name: String, kind: FileKind, size: Int64, modified: Date, isHidden: Bool) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
        self.isHidden = isHidden
    }
}
