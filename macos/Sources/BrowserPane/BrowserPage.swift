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
    func setProfileSelection(_ selection: BrowserProfileSelection)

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

public extension BrowserPage {
    func setProfileSelection(_ selection: BrowserProfileSelection) {}
}

/// A `WKWebView` that does not exist until the pane first needs it.
///
/// Creating a web view starts a web content process and costs memory, so a
/// pane that is only being laid out or restored pays nothing until it loads a
/// page. Moving the pane moves the same view and keeps the live page; it never
/// builds a second one.
@MainActor
public final class WebKitBrowserPage: NSObject, BrowserPage, BrowserMemoryPage, WKNavigationDelegate, WKUIDelegate {
    public let view: NSView

    private var webView: WKWebView?
    private var configuration: WKWebViewConfiguration
    private var profileSelection: BrowserProfileSelection
    private var requestedURL: URL?

    /// Kept while the web view is released so a return restores the same place.
    private var suspendedURL: URL?
    private var suspendedZoom: Double = 1.0
    private var suspendedInspectable = true
    private var isSuspensionActive = false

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

    public var isSuspendedForMemory: Bool { isSuspensionActive }

    public func setProfileSelection(_ selection: BrowserProfileSelection) {
        guard selection != profileSelection else { return }
        let url = currentURL
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        profileSelection = selection
        let nextConfiguration = WKWebViewConfiguration()
        nextConfiguration.websiteDataStore = selection.makeDataStore()
        configuration = nextConfiguration
        suspendedURL = url
        requestedURL = url
        isSuspensionActive = false
        if let url { makeWebView().load(URLRequest(url: url)) }
        onStateChange?()
    }

    public init(configuration: WKWebViewConfiguration = WKWebViewConfiguration(), profileSelection: BrowserProfileSelection = .shared) {
        self.profileSelection = profileSelection
        configuration.websiteDataStore = profileSelection.makeDataStore()
        self.configuration = configuration
        view = NSView(frame: .zero)
        super.init()
        view.autoresizesSubviews = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public var currentURL: URL? { webView?.url ?? suspendedURL }
    public var title: String? { webView?.title }
    public var isLoading: Bool { webView?.isLoading ?? false }
    public var canGoBack: Bool { webView?.canGoBack ?? false }
    public var canGoForward: Bool { webView?.canGoForward ?? false }

    public var pageZoom: Double {
        get { webView.map { Double($0.pageZoom) } ?? suspendedZoom }
        set {
            suspendedZoom = BrowserZoom.clamped(newValue)
            webView?.pageZoom = CGFloat(suspendedZoom)
        }
    }

    public var isInspectable: Bool {
        get { webView?.isInspectable ?? suspendedInspectable }
        set {
            suspendedInspectable = newValue
            webView?.isInspectable = newValue
        }
    }

    public func load(_ url: URL) {
        requestedURL = url
        isSuspensionActive = false
        suspendedURL = url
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
        if isSuspensionActive {
            restoreAfterMemorySuspension()
            return
        }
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

    public func suspendForMemory() {
        guard let webView, !isSuspensionActive else { return }
        suspendedURL = webView.url ?? suspendedURL
        requestedURL = suspendedURL ?? requestedURL
        suspendedZoom = Double(webView.pageZoom)
        suspendedInspectable = webView.isInspectable
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
        isSuspensionActive = true
        onStateChange?()
    }

    public func restoreAfterMemorySuspension() {
        guard isSuspensionActive else { return }
        let url = suspendedURL
        isSuspensionActive = false
        let webView = makeWebView()
        if let url {
            requestedURL = url
            webView.load(URLRequest(url: url))
        }
        onStateChange?()
    }

    public func hasUnsavedFormInput(
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        guard let webView, !isSuspensionActive else {
            completion(false)
            return
        }
        webView.evaluateJavaScript(Self.unsavedFormScript) { result, error in
            guard error == nil else {
                // An unreadable page cannot prove it is clean, so keep it.
                completion(true)
                return
            }
            if let value = result as? NSNumber {
                completion(value.boolValue)
            } else if let value = result as? Bool {
                completion(value)
            } else {
                completion(true)
            }
        }
    }

    /// Runs in the page's web process. This asks the page a question; it adds
    /// no message handler, so content still cannot call into native code.
    private static let unsavedFormScript = """
    (() => {
      const maximumDepth = 8;
      const isDirty = (doc, depth) => {
        if (depth > maximumDepth) return true;
        const fields = doc.querySelectorAll('input, textarea, select');
        if (fields.length > 10000) return true;
        for (const field of fields) {
          const tag = field.tagName;
          if (field.type === 'file') {
            // File inputs keep their chosen files outside defaultValue.
            if (field.files && field.files.length > 0) return true;
            continue;
          }
          if (tag === 'SELECT') {
            for (const option of field.options) {
              if (option.selected !== option.defaultSelected) return true;
            }
          } else if (field.type === 'checkbox' || field.type === 'radio') {
            if (field.checked !== field.defaultChecked) return true;
          } else if (field.value !== field.defaultValue) {
            return true;
          }
        }
        const editors = doc.querySelectorAll('[contenteditable]');
        for (const editor of editors) {
          if ((editor.textContent || '').trim().length > 0) return true;
        }
        // Embedded objects cannot be inspected, so a page holding one is
        // treated as possibly dirty rather than silently reloaded.
        if (doc.querySelector('object, embed')) return true;
        for (const frame of doc.querySelectorAll('iframe, frame')) {
          let child;
          try {
            child = frame.contentDocument;
          } catch (error) {
            return true;
          }
          if (!child) return true;
          if (isDirty(child, depth + 1)) return true;
        }
        return false;
      };
      return isDirty(document, 0);
    })()
    """

    @discardableResult
    private func makeWebView() -> WKWebView {
        if let webView {
            return webView
        }
        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.pageZoom = CGFloat(suspendedZoom)
        webView.isInspectable = suspendedInspectable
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

/// Carries the JavaScript result across the continuation boundary. WebKit
/// calls the completion on the main actor; the box only satisfies Sendable.
private struct BrowserPageScriptValue: @unchecked Sendable {
    let value: Any?
}

extension WebKitBrowserPage: BrowserPageAgentEvaluating {
    /// Evaluates one agent control script in the page's isolated content
    /// world. No message handler or native bridge is added.
    public func evaluateAgentScript(_ script: String, arguments: [String: Any]) async throws -> Any? {
        guard !isSuspensionActive else { throw BrowserPageAgentError.pageUnavailable }
        let webView = makeWebView()
        let box: BrowserPageScriptValue = try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(
                script,
                arguments: arguments,
                in: nil,
                in: .defaultClient
            ) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: BrowserPageScriptValue(value: value))
                case .failure:
                    continuation.resume(throwing: BrowserPageAgentError.scriptFailed)
                }
            }
        }
        return box.value
    }

    public func captureAgentSnapshot(maxEdge: Int) async throws -> BrowserPageCapture {
        guard !isSuspensionActive, let webView else {
            throw BrowserPageAgentError.pageUnavailable
        }
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, _ in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: BrowserPageAgentError.captureFailed)
                }
            }
        }
        guard let capture = BrowserPageAgentControl.BrowserPageImageEncoder.capture(
            image,
            maxEdge: maxEdge,
            maximumBytes: BrowserPageAgentControl.maximumCapturePNGBytes
        ) else {
            throw BrowserPageAgentError.captureFailed
        }
        return capture
    }
}
