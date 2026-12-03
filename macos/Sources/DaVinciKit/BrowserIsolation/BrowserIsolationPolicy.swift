import Foundation

/// The navigation decisions that keep a browser pane inside its boundary.
///
/// Web content is only HTTP(S). `file:`, `javascript:` and `data:` can read
/// local state or run in another document's context, so they are blocked
/// outright. A small set of known external schemes may be handed to the system
/// only after the person confirms a click. Everything else is rejected.
public enum BrowserIsolationPolicy {
    public enum Decision: Equatable, Sendable {
        case allowWebContent
        case allowInternal
        case blocked(String)
        case confirmExternal(scheme: String)
        case unsupported(String)
    }

    /// Schemes that may leave daVinci for another application after a prompt.
    /// Unknown schemes are rejected instead of guessed at.
    public static let externalSchemes: Set<String> = [
        "facetime",
        "facetime-audio",
        "itms-apps",
        "itms-services",
        "mailto",
        "maps",
        "sms",
        "tel",
        "webcal",
        "x-apple.systempreferences",
    ]

    public static func decide(_ url: URL?) -> Decision {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty
        else {
            return .unsupported("none")
        }

        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else {
                return .unsupported(scheme)
            }
            return .allowWebContent
        case "about":
            return url.absoluteString.lowercased() == "about:blank"
                ? .allowInternal
                : .unsupported(scheme)
        case "file", "javascript", "data":
            return .blocked(scheme)
        default:
            return externalSchemes.contains(scheme)
                ? .confirmExternal(scheme: scheme)
                : .unsupported(scheme)
        }
    }
}

/// One external navigation waiting for an explicit confirmation.
public struct BrowserExternalLinkRequest: Equatable, Sendable {
    public let url: URL
    public let scheme: String
    public let host: String?

    public init(url: URL, scheme: String, host: String?) {
        self.url = url
        self.scheme = scheme
        self.host = host
    }
}

/// Holds an external scheme until the person confirms it.
///
/// A page cannot launch another application on its own: redirects and script
/// navigations are not user initiated, so they are rejected without a prompt.
/// A link click records one pending request. Confirming it opens exactly once;
/// cancelling it leaves nothing behind.
public struct BrowserExternalSchemeGate {
    public enum Outcome: Equatable, Sendable {
        case notExternal
        case rejected
        case needsConfirmation(BrowserExternalLinkRequest)
        case opened
    }

    public private(set) var pending: BrowserExternalLinkRequest?

    public init() {}

    public mutating func request(_ url: URL?, userInitiated: Bool) -> Outcome {
        guard let url,
              case .confirmExternal(let scheme) = BrowserIsolationPolicy.decide(url)
        else {
            return .notExternal
        }
        guard userInitiated else {
            return .rejected
        }

        let request = BrowserExternalLinkRequest(
            url: url,
            scheme: scheme,
            host: url.host
        )
        pending = request
        return .needsConfirmation(request)
    }

    public mutating func cancel() {
        pending = nil
    }

    @discardableResult
    public mutating func confirm(open: (URL) -> Bool) -> Bool {
        guard let pending else { return false }
        self.pending = nil
        guard case .confirmExternal = BrowserIsolationPolicy.decide(pending.url) else {
            return false
        }
        return open(pending.url)
    }
}
