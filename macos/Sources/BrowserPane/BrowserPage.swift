import AppKit
import WebKit

/// The page operations a browser pane needs, kept behind a small protocol so
/// the pane's address, find, zoom, crash and restore behavior can be checked
/// without a network or a live web process.
@MainActor
public protocol BrowserPage: AnyObject {
    var view: NSView { get }
    var currentURL: URL? { get }
    var title: String? { get }
    var isLoading: Bool { get }
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    var pageZoom: Double { get set }
    var isInspectable: Bool { get set }
    var onStateChange: (() -> Void)? { get set }
    var onProcessTerminated: (() -> Void)? { get set }

    func load(_ url: URL)
    func goBack()
    func goForward()
    func reload()
    func stopLoading()
    func find(
        _ query: String,
        forward: Bool,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    )
}

/// A `WKWebView` that does not exist until the pane first needs it.
///
/// Creating a web view starts a web content process and costs memory, so a
/// pane that is only being laid out or restored pays nothing until it loads a
/// page. Moving the pane moves the same view and keeps the live page; it never
/// builds a second one.
@MainActor
public final class WebKitBrowserPage: NSObject, BrowserPage, WKNavigationDelegate {
    public let view: NSView

    private var webView: WKWebView?
    private let configuration: WKWebViewConfiguration

    public var onStateChange: (() -> Void)?
    public var onProcessTerminated: (() -> Void)?

    /// True once the lazy web view has been constructed.
    public var hasCreatedWebView: Bool { webView != nil }

    public init(configuration: WKWebViewConfiguration = WKWebViewConfiguration()) {
        self.configuration = configuration
        view = NSView(frame: .zero)
        super.init()
        view.autoresizesSubviews = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public var currentURL: URL? { webView?.url }
    public var title: String? { webView?.title }
    public var isLoading: Bool { webView?.isLoading ?? false }
    public var canGoBack: Bool { webView?.canGoBack ?? false }
    public var canGoForward: Bool { webView?.canGoForward ?? false }

    public var pageZoom: Double {
        get { Double(webView?.pageZoom ?? 1.0) }
        set { makeWebView().pageZoom = CGFloat(BrowserZoom.clamped(newValue)) }
    }

    public var isInspectable: Bool {
        get { webView?.isInspectable ?? true }
        set { makeWebView().isInspectable = newValue }
    }

    public func load(_ url: URL) {
        makeWebView().load(URLRequest(url: url))
        onStateChange?()
    }

    public func goBack() {
        webView?.goBack()
        onStateChange?()
    }

    public func goForward() {
        webView?.goForward()
        onStateChange?()
    }

    public func reload() {
        makeWebView().reload()
        onStateChange?()
    }

    public func stopLoading() {
        webView?.stopLoading()
        onStateChange?()
    }

    public func find(
        _ query: String,
        forward: Bool,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let configuration = WKFindConfiguration()
        configuration.backwards = !forward
        configuration.wraps = true
        makeWebView().find(query, configuration: configuration) { result in
            completion(result.matchFound)
        }
    }

    @discardableResult
    private func makeWebView() -> WKWebView {
        if let webView {
            return webView
        }
        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.isInspectable = true
        view.addSubview(webView)
        self.webView = webView
        return webView
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        onStateChange?()
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        onStateChange?()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        onStateChange?()
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: Error
    ) {
        onStateChange?()
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        onStateChange?()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onProcessTerminated?()
    }
}
