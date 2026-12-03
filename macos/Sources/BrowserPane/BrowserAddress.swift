import Foundation

/// Turns what a person typed into the address field into a web URL.
///
/// The field accepts a full HTTP(S) URL or a bare host such as
/// `localhost:3000`. Loopback hosts default to `http` because development
/// servers usually do not have a certificate; everything else defaults to
/// `https`. Schemes that could reach the filesystem or another app are
/// rejected here; P12.3 owns the explicit confirmation flow for external
/// schemes.
public enum BrowserAddress {
    public enum ParseError: Error, Equatable, Sendable {
        case empty
        case unsupportedScheme(String)
        case missingHost
    }

    public static func url(from text: String) -> URL? {
        try? parse(text)
    }

    public static func parse(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError.empty }

        if trimmed.lowercased().hasPrefix("about:") {
            guard let url = URL(string: trimmed) else { throw ParseError.missingHost }
            return url
        }

        if let separator = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<separator.lowerBound]).lowercased()
            guard scheme == "http" || scheme == "https" else {
                throw ParseError.unsupportedScheme(scheme)
            }
            guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
                throw ParseError.missingHost
            }
            return url
        }

        let scheme = isLoopback(trimmed) ? "http" : "https"
        guard let url = URL(string: "\(scheme)://\(trimmed)"),
              let host = url.host,
              !host.isEmpty
        else {
            throw ParseError.missingHost
        }
        return url
    }

    /// The text an address field shows for `url`.
    public static func displayText(for url: URL?) -> String {
        url?.absoluteString ?? ""
    }

    /// Whether `url` names this machine. A loopback page can use plain HTTP
    /// and may be retried while its development server restarts.
    public static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return isLoopbackHost(host)
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        var host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        if host == "localhost" || host == "::1" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets[0] == "127" else { return false }
        return octets.allSatisfy { UInt8($0) != nil }
    }

    private static func isLoopback(_ text: String) -> Bool {
        guard let host = URL(string: "http://\(text)")?.host else { return false }
        return isLoopbackHost(host)
    }
}
