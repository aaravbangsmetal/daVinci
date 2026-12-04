import Foundation

/// A loopback service on a remote machine.
///
/// The host is the address SSH connects to on the remote side. IPv4 loopback
/// names all become `127.0.0.1`; IPv6 loopback becomes `::1`. The original
/// scheme and effective port are kept so two URLs share a forward only when
/// they describe the same remote origin.
public struct RemoteLoopbackAddress: Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: UInt16

    public init(scheme: String, host: String, port: UInt16) {
        self.scheme = scheme.lowercased()
        self.host = host
        self.port = port
    }

    /// The `host:port` part SSH expects after the local half of `-L`.
    public var sshForwardTarget: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

/// Turns a loopback URL into a remote forwarding target and back into the
/// local URL the browser pane loads.
///
/// Only HTTP(S) is forwarded. `file:`, `javascript:` and other schemes never
/// reach this layer, which keeps a page from turning a forward into a file
/// transfer. The forwarded URL always uses `127.0.0.1` because the local end
/// of the SSH forward is bound there.
public enum RemoteLoopback {
    public static func address(for url: URL) -> RemoteLoopbackAddress? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let rawHost = url.host, let host = canonicalLoopbackHost(rawHost) else {
            return nil
        }
        let effectivePort = url.port ?? (scheme == "https" ? 443 : 80)
        guard let port = UInt16(exactly: effectivePort), port > 0 else {
            return nil
        }

        let remoteHost = host.contains(":") ? "::1" : "127.0.0.1"
        return RemoteLoopbackAddress(scheme: scheme, host: remoteHost, port: port)
    }

    public static func forwardedURL(for url: URL, localPort: UInt16) -> URL? {
        guard address(for: url) != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        components.host = "127.0.0.1"
        components.port = Int(localPort)
        return components.url
    }

    public static func localURL(
        for address: RemoteLoopbackAddress,
        localPort: UInt16
    ) -> URL? {
        var components = URLComponents()
        components.scheme = address.scheme
        components.host = "127.0.0.1"
        components.port = Int(localPort)
        return components.url
    }

    /// Canonical spelling of a loopback host, or nil for any other host.
    /// Localhost names, the whole 127/8 range and IPv6 loopback are accepted.
    /// Lookalikes such as `localhost.example.com` stay ordinary remote hosts.
    public static func canonicalLoopbackHost(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("["), value.hasSuffix("]") {
            value.removeFirst()
            value.removeLast()
        }
        while value.hasSuffix(".") {
            value.removeLast()
        }
        guard !value.isEmpty else { return nil }

        if value == "0:0:0:0:0:0:0:1" {
            return "::1"
        }
        if let mapped = ipv4MappedAddress(value) {
            return isLoopbackIPv4(mapped) ? "127.0.0.1" : nil
        }
        if let octets = numericIPv4(value) {
            guard octets.first == 127 else { return nil }
            return octets.map(String.init).joined(separator: ".")
        }
        if value == "localhost" || value.hasSuffix(".localhost") || value == "::1" {
            return value
        }
        return nil
    }

    /// Parses the short numeric forms browsers accept (`127.1` is
    /// `127.0.0.1`, `127` is `0.0.0.127`) so every spelling is recognized.
    private static func numericIPv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber),
                  let value = Int(part), (0...255).contains(value)
            else {
                return nil
            }
            values.append(value)
        }
        switch values.count {
        case 4: return values
        case 3: return [values[0], values[1], 0, values[2]]
        case 2: return [values[0], 0, 0, values[1]]
        default: return [0, 0, 0, values[0]]
        }
    }

    private static func isLoopbackIPv4(_ host: String) -> Bool {
        numericIPv4(host)?.first == 127
    }

    private static func ipv4MappedAddress(_ host: String) -> String? {
        let prefix = "::ffff:"
        guard host.hasPrefix(prefix) else { return nil }
        let rest = String(host.dropFirst(prefix.count))
        guard let octets = numericIPv4(rest) else { return nil }
        return octets.map(String.init).joined(separator: ".")
    }
}
