import AppKit
import WebKit

/// Answers media requests from the page's own origin and blocks every native
/// window.
///
/// WebKit asks this delegate before it shows a capture prompt or opens a
/// window. An origin with no grant is denied; a window opened by script has no
/// user gesture and gets no native window.
@MainActor
public final class BrowserIsolationUIDelegate: NSObject, WKUIDelegate {
    public var permissions: BrowserPermissionStore
    public var onMediaCaptureRequest: ((BrowserPermission, BrowserOrigin) -> Void)?

    public init(permissions: BrowserPermissionStore = BrowserPermissionStore()) {
        self.permissions = permissions
        super.init()
    }

    public func mediaCaptureDecision(
        type: WKMediaCaptureType,
        origin: BrowserOrigin
    ) -> WKPermissionDecision {
        switch type {
        case .camera:
            return decision(for: .camera, at: origin)
        case .microphone:
            return decision(for: .microphone, at: origin)
        case .cameraAndMicrophone:
            let camera = decision(for: .camera, at: origin)
            let microphone = decision(for: .microphone, at: origin)
            return camera == .grant && microphone == .grant ? .grant : .deny
        @unknown default:
            return .deny
        }
    }

    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        let origin = BrowserOrigin(
            scheme: origin.protocol,
            host: origin.host,
            port: origin.port
        )

        for permission in requestedPermissions(for: type) {
            onMediaCaptureRequest?(permission, origin)
        }
        decisionHandler(mediaCaptureDecision(type: type, origin: origin))
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    private func decision(
        for permission: BrowserPermission,
        at origin: BrowserOrigin
    ) -> WKPermissionDecision {
        permissions.decision(for: permission, at: origin) == .grant ? .grant : .deny
    }

    private func requestedPermissions(for type: WKMediaCaptureType) -> [BrowserPermission] {
        switch type {
        case .camera:
            return [.camera]
        case .microphone:
            return [.microphone]
        case .cameraAndMicrophone:
            return [.camera, .microphone]
        @unknown default:
            return []
        }
    }
}

/// Applies the isolation policy to every navigation and holds an external link
/// until the pane's UI asks the person to confirm it.
@MainActor
public final class BrowserIsolationNavigationDelegate: NSObject, WKNavigationDelegate {
    public var onExternalSchemeConfirmation: ((BrowserExternalLinkRequest) -> Void)?

    private var gate = BrowserExternalSchemeGate()

    public override init() {
        super.init()
    }

    public var pendingExternalRequest: BrowserExternalLinkRequest? {
        gate.pending
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        switch BrowserIsolationPolicy.decide(navigationAction.request.url) {
        case .allowWebContent, .allowInternal:
            decisionHandler(.allow)
        case .confirmExternal:
            let userInitiated = navigationAction.navigationType == .linkActivated
            switch gate.request(navigationAction.request.url, userInitiated: userInitiated) {
            case .needsConfirmation(let request):
                onExternalSchemeConfirmation?(request)
            case .notExternal, .rejected, .opened:
                break
            }
            decisionHandler(.cancel)
        case .blocked, .unsupported:
            decisionHandler(.cancel)
        }
    }

    @discardableResult
    public func confirmExternalScheme(open: (URL) -> Bool) -> Bool {
        gate.confirm(open: open)
    }

    public func cancelExternalScheme() {
        gate.cancel()
    }
}
