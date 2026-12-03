import Foundation

/// A web origin: scheme, canonical host and effective port.
///
/// Two URLs share an origin only when all three match. The port is resolved
/// through the scheme default so `http://host` and `http://host:80` compare
/// equal, which is how a dev server is usually reached.
public struct BrowserOrigin: Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let rawHost = url.host, let host = Self.canonicalHost(rawHost), !host.isEmpty else {
            return nil
        }
        self.scheme = scheme
        self.host = host
        self.port = url.port ?? Self.defaultPort(for: scheme)
    }

    private static func defaultPort(for scheme: String) -> Int {
        scheme == "https" ? 443 : 80
    }

    /// True for names that stay on this machine without a lookup: `localhost`,
    /// its `.localhost` subdomains, the whole `127.0.0.0/8` range and `::1`.
    /// Lookalike names such as `localhost.example.com` are ordinary hosts.
    public var isLoopback: Bool {
        Self.isLoopbackHost(host)
    }

    public static func isLoopbackHost(_ raw: String) -> Bool {
        guard let host = canonicalHost(raw) else { return false }
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".localhost") {
            return true
        }
        if lower == "::1" || lower == "0:0:0:0:0:0:0:1" {
            return true
        }
        if let mapped = ipv4MappedAddress(lower) {
            return isLoopbackIPv4(mapped)
        }
        return isLoopbackIPv4(lower)
    }

    /// Lowercase, drop a single trailing dot, and rewrite an all-numeric IPv4
    /// host or an IPv6 loopback to one canonical spelling so equal origins
    /// hash and compare equal.
    private static func canonicalHost(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".") {
            value.removeLast()
        }
        guard !value.isEmpty else { return nil }

        if value == "0:0:0:0:0:0:0:1" {
            return "::1"
        }
        if let mapped = ipv4MappedAddress(value) {
            return "::ffff:" + mapped
        }
        if let octets = numericIPv4(value) {
            return canonicalIPv4(octets)
        }
        return value
    }

    /// Parses a dotted host whose parts are all decimal numbers and expands
    /// the short forms browsers accept (`127.1` is `127.0.0.1`, `127` is
    /// `0.0.0.127`) so every spelling of one address hashes alike.
    private static func numericIPv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber),
                  let value = Int(part), (0...255).contains(value)
            else { return nil }
            values.append(value)
        }
        switch values.count {
        case 4: return values
        case 3: return [values[0], values[1], 0, values[2]]
        case 2: return [values[0], 0, 0, values[1]]
        default: return [0, 0, 0, values[0]]
        }
    }

    private static func canonicalIPv4(_ octets: [Int]) -> String {
        octets.map(String.init).joined(separator: ".")
    }

    private static func isLoopbackIPv4(_ host: String) -> Bool {
        guard let octets = numericIPv4(host), let first = octets.first else { return false }
        return first == 127
    }

    private static func ipv4MappedAddress(_ host: String) -> String? {
        let prefix = "::ffff:"
        guard host.hasPrefix(prefix) else { return nil }
        let rest = String(host.dropFirst(prefix.count))
        guard let octets = numericIPv4(rest) else { return nil }
        return canonicalIPv4(octets)
    }
}
