import Foundation

/// One page as an agent reads it.
public struct AgentBrowserPageReading: Equatable, Sendable {
    public let url: String
    public let title: String
    public let text: String
    public let truncated: Bool

    public init(url: String, title: String, text: String, truncated: Bool) {
        self.url = url
        self.title = title
        self.text = text
        self.truncated = truncated
    }
}

/// One link on an agent-controlled page. `index` is one-based.
public struct AgentBrowserPageLink: Equatable, Sendable {
    public let index: Int
    public let text: String
    public let href: String

    public init(index: Int, text: String, href: String) {
        self.index = index
        self.text = text
        self.href = href
    }
}

public struct AgentBrowserPageLinks: Equatable, Sendable {
    public let url: String
    public let title: String
    public let links: [AgentBrowserPageLink]
    public let truncated: Bool

    public init(url: String, title: String, links: [AgentBrowserPageLink], truncated: Bool) {
        self.url = url
        self.title = title
        self.links = links
        self.truncated = truncated
    }
}

/// What a click, type or navigation did.
public struct AgentBrowserPageOutcome: Equatable, Sendable {
    public let url: String
    public let title: String
    public let tag: String?
    public let submitted: Bool

    public init(url: String, title: String, tag: String? = nil, submitted: Bool = false) {
        self.url = url
        self.title = title
        self.tag = tag
        self.submitted = submitted
    }
}

/// A bounded PNG capture of a page.
public struct AgentBrowserPageCapture: Equatable, Sendable {
    public let pngData: Data
    public let width: Int
    public let height: Int

    public init(pngData: Data, width: Int, height: Int) {
        self.pngData = pngData
        self.width = width
        self.height = height
    }
}

/// Failures the page driver reports. The handlers map these to protocol
/// errors without exposing page content or script text.
public enum AgentBrowserPageError: Error, Equatable, Sendable {
    case pageUnavailable
    case invalidArgument(String)
    case invalidSelector
    case elementNotFound
    case notEditable
    case scriptFailed
    case captureFailed
    case captureTooLarge
    case navigationRejected
}

/// The seam between the app endpoint and a live browser pane. The browser
/// module supplies the implementation; this protocol adds no native bridge
/// to page content, and every call is gated for consent before the handler.
@MainActor
public protocol AgentBrowserPage: AnyObject {
    func read(maxCharacters: Int) async throws -> AgentBrowserPageReading
    func links(limit: Int) async throws -> AgentBrowserPageLinks
    func click(selector: String) async throws -> AgentBrowserPageOutcome
    func click(text: String) async throws -> AgentBrowserPageOutcome
    func click(index: Int) async throws -> AgentBrowserPageOutcome
    func type(
        selector: String,
        text: String,
        clear: Bool,
        submit: Bool
    ) async throws -> AgentBrowserPageOutcome
    func navigate(to url: URL) async throws -> AgentBrowserPageOutcome
    func capture(maxEdge: Int) async throws -> AgentBrowserPageCapture
}

/// The pages agents can control, keyed by the daemon's pane ID. The workspace
/// registers a page when it creates a browser pane and removes it when the
/// pane closes; nothing is inferred from page content.
@MainActor
public final class AgentBrowserPages {
    public static let shared = AgentBrowserPages()

    private var pages: [String: any AgentBrowserPage] = [:]

    private init() {}

    public func register(_ page: any AgentBrowserPage, forPane pane: String) {
        pages[pane] = page
    }

    public func unregister(pane: String) {
        pages.removeValue(forKey: pane)
    }

    public func page(for pane: String) -> (any AgentBrowserPage)? {
        pages[pane]
    }

    public var count: Int { pages.count }

    /// Tests call this between cases so pages never leak across checks.
    public func reset() {
        pages.removeAll()
    }
}
