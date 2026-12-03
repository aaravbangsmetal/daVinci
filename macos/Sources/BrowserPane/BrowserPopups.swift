import Foundation

/// A window a page asked to open through `window.open` or a `target=_blank`
/// link.
///
/// A pane cannot create another tab by itself; the workspace owns tabs. The
/// pane carries this request to the host only when a real click caused it.
public struct BrowserPopupRequest: Equatable, Sendable {
    public let url: URL
    public let isUserInitiated: Bool
    public let sourceHost: String?

    public init(url: URL, isUserInitiated: Bool, sourceHost: String? = nil) {
        self.url = url
        self.isUserInitiated = isUserInitiated
        self.sourceHost = sourceHost
    }
}

/// The rule for turning a popup into a tab.
///
/// WebKit calls the UI delegate for every new-window request. Only a link
/// click is a user gesture; a script that calls `window.open` while a page
/// loads gets nothing. Web URLs are acceptable in a tab; anything else stays
/// with the isolation rules.
public enum BrowserPopupPolicy {
    public static let blockedExplanation =
        "Pop-ups open in a new tab only after you click a link."

    public static func request(
        url: URL?,
        userInitiated: Bool,
        sourceHost: String? = nil
    ) -> BrowserPopupRequest? {
        guard userInitiated,
              let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return BrowserPopupRequest(url: url, isUserInitiated: true, sourceHost: sourceHost)
    }
}
