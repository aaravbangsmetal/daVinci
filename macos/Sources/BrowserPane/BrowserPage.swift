import AppKit
import WebKit

/// A navigation that failed before a page could be shown.
public struct BrowserNavigationFailure: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The host refused the connection. A stopped development server is
        /// the common case and is safe to retry quietly.
        case connectionRefused
        case other
    }

    public let url: URL?
    public let kind: Kind

    public init(url: URL?, kind: Kind) {
        self.url = url
        self.kind = kind
    }

    public init(url: URL?, error: Error) {
        self.init(url: url, kind: Self.kind(for: error))
    }

    public static func kind(for error: Error) -> Kind {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain,
              error.code == NSURLErrorCannotConnectToHost
        else {
            return .other
        }
        return .connectionRefused
    }
}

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
    var onNavigationFailure: ((BrowserNavigationFailure) -> Void)? { get set }
    var onNavigationSuccess: (() -> Void)? { get set }
    var onPopupRequest: ((BrowserPopupRequest) -> Void)? { get set }
    var onAuthenticationRequest:
        ((BrowserHTTPAuthChallenge, @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void) -> Void)? { get set }
    var downloadHandler: BrowserDownloadHandler? { get set }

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
public final class WebKitBrowserPage: NSObject, BrowserPage, WKNavigationDelegate, WKUIDelegate {
    public let view: NSView

    private var webView: WKWebView?
    private let configuration: WKWebViewConfiguration
    private var requestedURL: URL?

    public var onStateChange: (() -> Void)?
    public var onProcessTerminated: (() -> Void)?
    public var onNavigationFailure: ((BrowserNavigationFailure) -> Void)?
    public var onNavigationSuccess: (() -> Void)?
    public var onPopupRequest: ((BrowserPopupRequest) -> Void)?
    public var onAuthenticationRequest:
        ((BrowserHTTPAuthChallenge, @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void) -> Void)?
    public var downloadHandler: BrowserDownloadHandler?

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
        requestedURL = url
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
        let webView = makeWebView()
        if let url = webView.url {
            requestedURL = url
        }
        webView.reload()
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
        webView.uiDelegate = self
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
        onNavigationSuccess?()
        onStateChange?()
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: Error
    ) {
        reportFailure(error, webView: webView)
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        reportFailure(error, webView: webView)
    }

    private func reportFailure(_ error: Error, webView: WKWebView) {
        let url = requestedURL ?? webView.url
        onNavigationFailure?(BrowserNavigationFailure(url: url, error: error))
        onStateChange?()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onProcessTerminated?()
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let userInitiated = navigationAction.navigationType == .linkActivated
        if let request = BrowserPopupPolicy.request(
            url: navigationAction.request.url,
            userInitiated: userInitiated,
            sourceHost: webView.url?.host
        ) {
            onPopupRequest?(request)
        }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let prompt = BrowserHTTPAuthPolicy.challenge(
            from: challenge.protectionSpace,
            previousFailureCount: challenge.previousFailureCount,
            proposedCredential: challenge.proposedCredential
        ), let onAuthenticationRequest else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        onAuthenticationRequest(prompt) { decision in
            let (disposition, credential) = BrowserHTTPAuthPolicy.disposition(decision)
            completionHandler(disposition, credential)
        }
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        if let response = navigationResponse.response as? HTTPURLResponse,
           let disposition = response.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.range(of: "attachment", options: .caseInsensitive) != nil {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    public func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        attach(download)
    }

    public func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        attach(download)
    }

    private func attach(_ download: WKDownload) {
        guard let downloadHandler else { return }
        download.delegate = downloadHandler
    }
}
