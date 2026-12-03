import Foundation

/// POSIX shell quoting for paths that arrive as dropped files.
///
/// A dropped name is untrusted input. Every path is emitted as exactly one
/// shell word so spaces, quotes, newlines and other metacharacters are never
/// interpreted by the shell.
public enum ShellQuoting {
    /// Characters that are safe bare in a POSIX shell word. `~`, `#`, `!`,
    /// `$`, backticks and braces are deliberately excluded because they are
    /// expanded or introduce comments in common interactive shells.
    private static func isSafe(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: // 0-9 A-Z a-z
            return true
        case UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "."),
             UInt8(ascii: "/"), UInt8(ascii: ","), UInt8(ascii: ":"),
             UInt8(ascii: "@"), UInt8(ascii: "%"), UInt8(ascii: "+"),
             UInt8(ascii: "="):
            return true
        default:
            return false
        }
    }

    /// Quote one path as a single POSIX shell word. An embedded single quote
    /// closes the quoted run, emits an escaped quote and reopens it.
    public static func quote(_ path: String) -> String {
        if path.isEmpty { return "''" }
        if path.utf8.allSatisfy(isSafe) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Quote several paths and join them with single spaces, so a drop of
    /// multiple files is one argument list.
    public static func joined(_ paths: [String]) -> String {
        paths.map(quote).joined(separator: " ")
    }
}

/// File URLs dropped onto a pane, converted to shell-ready text.
public enum DroppedFiles {
    /// Absolute filesystem paths for the local file URLs in `urls`. Remote
    /// URLs and any other scheme are ignored.
    public static func paths(from urls: [URL]) -> [String] {
        urls.compactMap { url in
            guard url.isFileURL else { return nil }
            return url.path
        }
    }

    /// Shell-quoted, space-separated paths to insert into a terminal, or nil
    /// when the drop carries no local files.
    public static func quotedText(for urls: [URL]) -> String? {
        let paths = paths(from: urls)
        guard !paths.isEmpty else { return nil }
        return ShellQuoting.joined(paths)
    }
}
