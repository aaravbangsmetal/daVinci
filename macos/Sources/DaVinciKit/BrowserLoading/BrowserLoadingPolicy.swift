import Foundation

/// Which transport security a loaded page has, as shown in the pane.
public enum BrowserSecurity: Equatable, Sendable {
    /// No page, or an internal page such as `about:blank`.
    case none
    /// HTTPS page.
    case secure
    /// Plain HTTP page. Its contents are visible and modifiable in transit.
    case notSecure

    public var label: String? {
        self == .notSecure ? "Not secure" : nil
    }

    public var isInsecure: Bool {
        self == .notSecure
    }
}

/// The loading decisions the app makes before a URL reaches WebKit.
///
/// Plain HTTP is only ever allowed as web content: the bundle sets
/// `NSAllowsArbitraryLoadsInWebContent`, so a browser pane can reach a local
/// development server while native app requests stay protected by App
/// Transport Security. HTTP pages are always labeled "Not secure".
///
/// Schemes that can read local files or execute script in the page context
/// are rejected here. Confirming deliberately external schemes with the user
/// belongs to P12.3.
public enum BrowserLoadingPolicy {
    public enum Rejection: Error, Equatable, Sendable {
        case blockedScheme(String)
        case unsupportedScheme(String)
        case missingHost
    }

    public struct Navigation: Equatable, Sendable {
        public let url: URL
        public let security: BrowserSecurity
        public let isWebContent: Bool

        public init(url: URL, security: BrowserSecurity, isWebContent: Bool) {
            self.url = url
            self.security = security
            self.isWebContent = isWebContent
        }
    }

    /// Schemes that would cross the browser boundary P12.3 owns. They are
    /// never loaded as web content here.
    private static let blockedSchemes: Set<String> = ["file", "javascript", "data"]

    public static func evaluate(_ url: URL) -> Result<Navigation, Rejection> {
        let scheme = url.scheme?.lowercased() ?? ""

        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else {
                return .failure(.missingHost)
            }
            return .success(Navigation(
                url: url,
                security: scheme == "https" ? .secure : .notSecure,
                isWebContent: true
            ))
        case "about":
            guard url.absoluteString.lowercased() == "about:blank" else {
                return .failure(.unsupportedScheme(scheme))
            }
            return .success(Navigation(url: url, security: .none, isWebContent: false))
        case let scheme where blockedSchemes.contains(scheme):
            return .failure(.blockedScheme(scheme))
        default:
            return .failure(.unsupportedScheme(scheme.isEmpty ? "none" : scheme))
        }
    }

    public static func security(for url: URL?) -> BrowserSecurity {
        guard let url, case .success(let navigation) = evaluate(url) else {
            return .none
        }
        return navigation.security
    }
}

/// The App Transport Security values the app bundle must carry.
///
/// `NSAllowsArbitraryLoads` stays false so native loads never quietly lose
/// TLS. The web-content key opens HTTP for pages only.
public struct BrowserAppTransportSecurity: Equatable, Sendable {
    public static let dictionaryKey = "NSAppTransportSecurity"
    public static let arbitraryLoadsKey = "NSAllowsArbitraryLoads"
    public static let webContentKey = "NSAllowsArbitraryLoadsInWebContent"

    public static let webContentOnly = BrowserAppTransportSecurity(
        allowsArbitraryLoads: false,
        allowsArbitraryLoadsInWebContent: true
    )

    public var allowsArbitraryLoads: Bool
    public var allowsArbitraryLoadsInWebContent: Bool

    public init(allowsArbitraryLoads: Bool, allowsArbitraryLoadsInWebContent: Bool) {
        self.allowsArbitraryLoads = allowsArbitraryLoads
        self.allowsArbitraryLoadsInWebContent = allowsArbitraryLoadsInWebContent
    }

    public init?(infoPlist: [String: Any]) {
        guard let dictionary = infoPlist[Self.dictionaryKey] as? [String: Any] else {
            return nil
        }
        self.allowsArbitraryLoads = dictionary[Self.arbitraryLoadsKey] as? Bool ?? false
        self.allowsArbitraryLoadsInWebContent = dictionary[Self.webContentKey] as? Bool ?? false
    }

    public var infoPlistValue: [String: Any] {
        [
            Self.dictionaryKey: [
                Self.arbitraryLoadsKey: allowsArbitraryLoads,
                Self.webContentKey: allowsArbitraryLoadsInWebContent,
            ],
        ]
    }

    /// True only for the intended split: HTTP is open to web content and
    /// nowhere else.
    public var permitsHTTPInWebContentOnly: Bool {
        !allowsArbitraryLoads && allowsArbitraryLoadsInWebContent
    }
}

/// Explicit, per-host, session-only certificate trust for loopback pages.
///
/// A loopback development server often uses a self-signed certificate. The
/// user may accept that certificate for one host in this session. Nothing is
/// written to disk, other loopback hosts still ask, and a non-loopback host is
/// never bypassed.
public struct BrowserCertificateTrust: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        /// The certificate passed system evaluation; use WebKit's default.
        case useSystemValidation
        /// A loopback certificate needs an explicit user choice first.
        case askUser(host: String)
        /// The user already accepted this exact loopback host this session.
        case allowLoopback(host: String)
        /// Never bypass a certificate for this host.
        case reject
    }

    private var trustedHosts: Set<String> = []

    public init() {}

    public var trustedHostCount: Int {
        trustedHosts.count
    }

    /// Record an explicit user decision. Returns false for a non-loopback host
    /// so the caller cannot create a bypass by mistake.
    @discardableResult
    public mutating func trust(host: String) -> Bool {
        let host = Self.normalizedHost(host)
        guard Self.isLoopback(host: host) else { return false }
        trustedHosts.insert(host)
        return true
    }

    public mutating func revoke(host: String) {
        trustedHosts.remove(Self.normalizedHost(host))
    }

    /// Drop every exception. A new pane or app session starts empty.
    public mutating func reset() {
        trustedHosts.removeAll()
    }

    public func isTrusted(host: String) -> Bool {
        trustedHosts.contains(Self.normalizedHost(host))
    }

    public func decision(host: String, systemTrusted: Bool) -> Decision {
        if systemTrusted {
            return .useSystemValidation
        }
        let host = Self.normalizedHost(host)
        guard Self.isLoopback(host: host) else { return .reject }
        return isTrusted(host: host) ? .allowLoopback(host: host) : .askUser(host: host)
    }

    public static func normalizedHost(_ host: String) -> String {
        var host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    public static func isLoopback(host: String) -> Bool {
        let host = normalizedHost(host)
        if host == "localhost" || host.hasSuffix(".localhost") {
            return true
        }
        if host == "::1" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets[0] == "127" else { return false }
        return octets.allSatisfy { UInt8($0) != nil }
    }
}
