import Foundation

public enum RemoteFilePathError: Error, Equatable, Sendable {
    case notAbsolute
    case emptyPath
    case tooLong
    case unsafeComponent
    case controlCharacter
    case emptyName
    case escapesFolder
    case symbolicLink
}

/// Rules shared by the SFTP planner, listing parser and batch builder.
///
/// A remote name is one path component received from a server, so it may not
/// contain a separator, `.` or `..`, or a control character. Rejecting those
/// instead of rewriting them keeps a hostile server from choosing a different
/// remote path or from injecting a batch line.
public enum RemoteFilePath {
    public static let maximumPathLength = 4_096
    public static let maximumNameLength = 255

    /// A clean absolute directory. Empty components and a trailing slash are
    /// removed; `//` becomes `/`.
    public static func normalizedDirectory(_ raw: String) throws -> String {
        guard !raw.isEmpty else { throw RemoteFilePathError.emptyPath }
        guard raw.unicodeScalars.count <= maximumPathLength else {
            throw RemoteFilePathError.tooLong
        }
        guard !raw.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }) else {
            throw RemoteFilePathError.controlCharacter
        }
        guard raw.hasPrefix("/") else { throw RemoteFilePathError.notAbsolute }
        let components = raw.split(separator: "/", omittingEmptySubsequences: true)
        guard components.allSatisfy({ $0 != "." && $0 != ".." }) else {
            throw RemoteFilePathError.unsafeComponent
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    /// One safe path component. Returns nil when the value cannot name a child
    /// of the chosen folder, including a name that is exactly `.` or `..`.
    public static func safeName(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        guard raw.unicodeScalars.count <= maximumNameLength else { return nil }
        guard raw != "." && raw != ".." else { return nil }
        guard !raw.contains("/") && !raw.contains("\\") else { return nil }
        guard raw.unicodeScalars.allSatisfy({
            !CharacterSet.controlCharacters.contains($0)
        }) else {
            return nil
        }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return raw
    }

    /// Split a relative path from a listing into safe components. A leading
    /// slash, empty component, `.` or `..` is rejected.
    public static func relativeComponents(_ raw: String) throws -> [String] {
        guard !raw.isEmpty else { throw RemoteFilePathError.emptyName }
        guard !raw.hasPrefix("/") else { throw RemoteFilePathError.notAbsolute }
        guard raw.unicodeScalars.count <= maximumPathLength else {
            throw RemoteFilePathError.tooLong
        }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty }) else {
            throw RemoteFilePathError.unsafeComponent
        }
        return try parts.map { part in
            guard let safe = safeName(String(part)) else {
                throw RemoteFilePathError.unsafeComponent
            }
            return safe
        }
    }

    /// Quote one path for an sftp batch line. The batch file is line based, so
    /// a control character (a newline in particular) cannot be represented.
    public static func batchQuoted(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        guard !path.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }) else {
            return nil
        }
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// The only local URL a relative remote name may resolve to.
    public static func localURL(folder: URL, relativeComponents: [String]) throws -> URL {
        guard folder.isFileURL else { throw RemoteFilePathError.escapesFolder }
        var result = folder.standardizedFileURL
        for component in relativeComponents {
            guard let safe = safeName(component) else {
                throw RemoteFilePathError.unsafeComponent
            }
            result.appendPathComponent(safe, isDirectory: false)
        }
        let base = folder.standardizedFileURL.path
        let candidate = result.standardizedFileURL.path
        let prefix = base == "/" ? "/" : base + "/"
        guard candidate == base || candidate.hasPrefix(prefix) else {
            throw RemoteFilePathError.escapesFolder
        }
        return result
    }

    /// Refuse to write through an existing symlink below the chosen folder.
    /// A symlink could point outside it even when every name is one component.
    public static func rejectSymbolicLinks(
        folder: URL,
        relativeComponents: [String],
        fileManager: FileManager = .default
    ) throws {
        var current = folder.standardizedFileURL
        for component in relativeComponents {
            guard let safe = safeName(component) else {
                throw RemoteFilePathError.unsafeComponent
            }
            current.appendPathComponent(safe, isDirectory: false)
            let attributes = try? fileManager.attributesOfItem(atPath: current.path)
            if let type = attributes?[.type] as? FileAttributeType,
               type == .typeSymbolicLink {
                throw RemoteFilePathError.symbolicLink
            }
        }
    }
}
