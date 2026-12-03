import Foundation

/// One parsed OSC 7 working-directory report.
///
/// The payload is `file://<host>/<percent-encoded-path>`. The host is kept so
/// the caller can reject a report produced on another machine; the path is
/// decoded but never trusted as an existing directory until it is resolved.
public struct DirectoryReport: Equatable, Sendable {
    public let host: String
    public let path: String

    public init(host: String, path: String) {
        self.host = host
        self.path = path
    }

    /// Parses the payload the terminal exposes for an OSC 7 effect. The
    /// terminal may keep the leading `7;`, so it is accepted either way.
    /// Malformed, non-local-scheme and non-absolute reports return nil.
    public static func parse(_ payload: String) -> DirectoryReport? {
        var text = payload
        if text.hasPrefix("7;") {
            text.removeFirst(2)
        }
        guard text.hasPrefix("file://") else { return nil }

        let rest = text.dropFirst("file://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let authority = String(rest[..<slash])
        let encodedPath = String(rest[slash...])

        // A file URL authority is a host alone. User info and ports belong to
        // other schemes and cannot name this machine.
        guard !authority.contains("@") else { return nil }
        if authority.contains(":"), !(authority.hasPrefix("[") && authority.hasSuffix("]")) {
            return nil
        }
        guard let path = encodedPath.removingPercentEncoding else { return nil }
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return DirectoryReport(host: authority, path: path)
    }

    /// Whether this report names `identity`, the local machine.
    public func isFor(_ identity: HostIdentity) -> Bool {
        identity.accepts(host)
    }
}
