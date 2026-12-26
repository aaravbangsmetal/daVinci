import DaVinciKit
import Foundation
import WebKit

@MainActor
private final class BrowserAsyncResult {
    var value: Any?
    var finished = false
}

/// Passes each navigation to the isolation delegate and keeps the policy it
/// returned, so a check can wait for the decision instead of a fixed delay.
@MainActor
private final class RecordingNavigationDelegate: NSObject, WKNavigationDelegate {
    private let isolation = BrowserIsolationNavigationDelegate()
    private(set) var decisions: [(url: URL?, policy: WKNavigationActionPolicy)] = []

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        isolation.webView(webView, decidePolicyFor: navigationAction) { policy in
            self.decisions.append((url, policy))
            decisionHandler(policy)
        }
    }
}

@MainActor
enum BrowserIsolationChecks {
    static func run(_ check: (String, Bool) -> Void) {
        policyChecks(check)
        externalGateChecks(check)
        dataStoreChecks(check)
        configurationChecks(check)
        permissionChecks(check)
        hostilePageChecks(check)
    }

    private static func policyChecks(_ check: (String, Bool) -> Void) {
        expect(
            "https://example.com/",
            equals: .allowWebContent,
            check
        )
        expect(
            "http://localhost:3000/app",
            equals: .allowWebContent,
            check
        )
        expect(
            "about:blank",
            equals: .allowInternal,
            check
        )
        expect(
            "file:///etc/passwd",
            equals: .blocked("file"),
            check
        )
        expect(
            "javascript:alert(1)",
            equals: .blocked("javascript"),
            check
        )
        expect(
            "data:text/html,hello",
            equals: .blocked("data"),
            check
        )
        expect(
            "mailto:dev@example.com",
            equals: .confirmExternal(scheme: "mailto"),
            check
        )
        expect(
            "tel:+15551234",
            equals: .confirmExternal(scheme: "tel"),
            check
        )
        expect(
            "ssh://example.com/",
            equals: .unsupported("ssh"),
            check
        )
        expect(
            "about:config",
            equals: .unsupported("about"),
            check
        )

        check(
            "isolation: no URL is rejected",
            BrowserIsolationPolicy.decide(nil) == .unsupported("none")
        )
        check(
            "isolation: a web URL without a host is rejected",
            BrowserIsolationPolicy.decide(URL(string: "https:///path")!)
                == .unsupported("https")
        )
    }

    private static func externalGateChecks(_ check: (String, Bool) -> Void) {
        guard let mailto = URL(string: "mailto:dev@example.com"),
              let tel = URL(string: "tel:+15551234"),
              let web = URL(string: "https://example.com/"),
              let file = URL(string: "file:///etc/passwd")
        else {
            check("isolation: external test URLs parse", false)
            return
        }

        var gate = BrowserExternalSchemeGate()
        var opened: [URL] = []
        let open: (URL) -> Bool = {
            opened.append($0)
            return true
        }

        check(
            "isolation: a web URL is not an external link",
            gate.request(web, userInitiated: true) == .notExternal
        )
        check(
            "isolation: a file URL is never offered",
            gate.request(file, userInitiated: true) == .notExternal
        )
        check(
            "isolation: a script navigation is rejected",
            gate.request(mailto, userInitiated: false) == .rejected
        )
        check("isolation: a rejected request opens nothing", opened.isEmpty)
        check("isolation: a rejected request leaves no pending link", gate.pending == nil)

        let request = BrowserExternalLinkRequest(url: mailto, scheme: "mailto", host: nil)
        check(
            "isolation: a link click waits for confirmation",
            gate.request(mailto, userInitiated: true) == .needsConfirmation(request)
        )
        check("isolation: waiting opens nothing", opened.isEmpty)
        check("isolation: the pending link is visible", gate.pending == request)
        check("isolation: confirmation opens once", gate.confirm(open: open))
        check("isolation: confirmation opens the exact URL", opened == [mailto])
        check("isolation: the pending link is consumed", gate.pending == nil)
        check("isolation: a second confirmation does nothing", !gate.confirm(open: open))
        check("isolation: the second confirmation opens nothing", opened.count == 1)

        _ = gate.request(tel, userInitiated: true)
        gate.cancel()
        check("isolation: cancelling clears the pending link", gate.pending == nil)
        check("isolation: cancelling opens nothing", !gate.confirm(open: open))
        check("isolation: cancelled link stays closed", opened.count == 1)
    }

    private static func dataStoreChecks(_ check: (String, Bool) -> Void) {
        let privateStore = BrowserDataStoreFactory.make(.privatePane)
        check("isolation: a private pane is non-persistent", !privateStore.isPersistent)
        check(
            "isolation: a private pane is not the app data store",
            !BrowserDataStoreFactory.isDefault(privateStore)
        )
        check("isolation: the private kind is private", BrowserDataStoreKind.privatePane.isPrivate)
        check(
            "isolation: the private kind has no profile identifier",
            BrowserDataStoreKind.privatePane.profileIdentifier == nil
        )

        let identifier = UUID()
        let kind = BrowserDataStoreKind.profile(identifier)
        check("isolation: a profile is not private", !kind.isPrivate)
        check("isolation: a profile keeps its identifier", kind.profileIdentifier == identifier)

        let profileStore = BrowserDataStoreFactory.make(kind)
        check("isolation: a profile store is persistent", profileStore.isPersistent)
        check("isolation: a profile store keeps its identifier", profileStore.identifier == identifier)
        check(
            "isolation: a profile store is not the app data store",
            !BrowserDataStoreFactory.isDefault(profileStore)
        )

        WKWebsiteDataStore.remove(forIdentifier: identifier) { _ in }
        spin(0.5)
    }

    private static func configurationChecks(_ check: (String, Bool) -> Void) {
        let configuration = BrowserIsolation.makeConfiguration(kind: .privatePane)
        let audit = BrowserIsolation.audit(configuration)

        check("isolation: a private configuration uses its own store", !audit.dataStoreIsDefault)
        check("isolation: a private configuration is non-persistent", !audit.dataStoreIsPersistent)
        check("isolation: a configuration adds no user scripts", audit.userScriptCount == 0)
        check("isolation: a configuration adds no message handlers", audit.messageHandlerCount == 0)
        check("isolation: a private configuration is isolated", audit.isIsolated)
        check(
            "isolation: browser windows do not open automatically",
            !configuration.preferences.javaScriptCanOpenWindowsAutomatically
        )

        let defaultConfiguration = BrowserIsolation.makeConfiguration(dataStore: .default())
        let defaultAudit = BrowserIsolation.audit(defaultConfiguration)
        check("isolation: audit catches the app data store", defaultAudit.dataStoreIsDefault)
        check("isolation: audit rejects a default store", !defaultAudit.isIsolated)
    }

    private static func permissionChecks(_ check: (String, Bool) -> Void) {
        guard let origin = BrowserOrigin(url: URL(string: "https://Dev.Example.com:443/app")!),
              let other = BrowserOrigin(url: URL(string: "https://other.example.com/")!)
        else {
            check("isolation: permission origins parse", false)
            return
        }

        check("isolation: an origin normalizes its host", origin.host == "dev.example.com")
        check("isolation: an origin folds a default port", origin.port == nil)
        check(
            "isolation: an origin keeps a non-default port",
            BrowserOrigin(scheme: "http", host: "localhost", port: 3000).port == 3000
        )
        check(
            "isolation: an origin strips IPv6 brackets",
            BrowserOrigin(scheme: "http", host: "[::1]", port: 8080).host == "::1"
        )

        var permissions = BrowserPermissionStore()
        check(
            "isolation: a new origin starts denied",
            permissions.decision(for: .camera, at: origin) == .deny
        )
        check("isolation: camera can be granted", permissions.grant(.camera, at: origin))
        check(
            "isolation: a granted camera is allowed",
            permissions.decision(for: .camera, at: origin) == .grant
        )
        check(
            "isolation: a camera grant does not grant the microphone",
            permissions.decision(for: .microphone, at: origin) == .deny
        )
        check(
            "isolation: a grant is per origin",
            permissions.decision(for: .camera, at: other) == .deny
        )
        check(
            "isolation: location cannot be granted",
            !permissions.grant(.location, at: origin)
        )
        check(
            "isolation: location stays denied",
            permissions.decision(for: .location, at: origin) == .deny
        )
        check("isolation: one origin has a grant", permissions.grantedOriginCount == 1)

        check("isolation: microphone can be granted", permissions.grant(.microphone, at: origin))
        check(
            "isolation: both camera and microphone are granted",
            permissions.decision(for: .camera, at: origin) == .grant
                && permissions.decision(for: .microphone, at: origin) == .grant
        )

        permissions.revoke(.camera, at: origin)
        check(
            "isolation: revoking camera leaves the microphone",
            permissions.decision(for: .camera, at: origin) == .deny
                && permissions.decision(for: .microphone, at: origin) == .grant
        )
        check("isolation: revoking keeps the origin", permissions.grantedOriginCount == 1)
        permissions.reset(origin)
        check("isolation: resetting an origin clears its grants", permissions.grantedOriginCount == 0)

        let delegate = BrowserIsolationUIDelegate(permissions: permissions)
        check(
            "isolation: the delegate denies a camera request by default",
            delegate.mediaCaptureDecision(type: .camera, origin: origin) == .deny
        )
        check("isolation: the origin can be granted again", delegate.permissions.grant(.camera, at: origin))
        check(
            "isolation: the delegate allows a granted camera",
            delegate.mediaCaptureDecision(type: .camera, origin: origin) == .grant
        )
        check(
            "isolation: the delegate still denies the microphone",
            delegate.mediaCaptureDecision(type: .microphone, origin: origin) == .deny
        )
        check(
            "isolation: both must be granted for both",
            delegate.mediaCaptureDecision(type: .cameraAndMicrophone, origin: origin) == .deny
        )
        check(
            "isolation: a grant on one origin does not reach another",
            delegate.mediaCaptureDecision(type: .camera, origin: other) == .deny
        )
    }

    private static func hostilePageChecks(_ check: (String, Bool) -> Void) {
        let configuration = BrowserIsolation.makeConfiguration(kind: .privatePane)
        let uiDelegate = BrowserIsolationUIDelegate()
        let navigationDelegate = RecordingNavigationDelegate()
        let view = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 480),
            configuration: configuration
        )
        view.uiDelegate = uiDelegate
        view.navigationDelegate = navigationDelegate

        guard let origin = URL(string: "https://hostile.test/") else {
            check("isolation: hostile origin parses", false)
            return
        }
        view.loadHTMLString(
            "<html><body><h1>hostile</h1></body></html>",
            baseURL: origin
        )
        guard wait(10, { !view.isLoading && view.url != nil }) else {
            check("isolation: hostile page loads", false)
            return
        }
        check("isolation: hostile page loads at its origin", view.url?.scheme == "https")

        let report = evaluate(view, hostileProbe)
        guard let report = report as? [String: Any] else {
            check("isolation: hostile page reports capabilities", false)
            return
        }

        let handlers = report["handlers"] as? [String] ?? []
        check("isolation: hostile page sees no native message handlers", handlers.isEmpty)
        check(
            "isolation: hostile postMessage fails",
            report["postMessage"] as? String == "blocked"
        )
        check(
            "isolation: hostile page cannot fetch a file URL",
            report["fileFetch"] as? String == "blocked"
        )
        check(
            "isolation: hostile page cannot open a window",
            report["popup"] as? String == "blocked"
        )

        view.load(URLRequest(url: URL(fileURLWithPath: "/etc/passwd")))
        // Wait for the policy's decision, not a fixed delay: before it lands,
        // `view.url` says nothing about whether the navigation was refused.
        func fileDecisions() -> [WKNavigationActionPolicy] {
            navigationDelegate.decisions.filter { $0.url?.isFileURL == true }.map(\.policy)
        }
        check(
            "isolation: hostile file navigation reaches the policy",
            wait(10) { !fileDecisions().isEmpty && !view.isLoading }
        )
        check(
            "isolation: hostile file navigation is cancelled",
            !fileDecisions().isEmpty
                && fileDecisions().allSatisfy { $0 == .cancel }
                && view.url?.isFileURL != true
        )
    }

    private static let hostileProbe = """
        const handlers = Object.keys((window.webkit && window.webkit.messageHandlers) || {});
        let postMessage = "blocked";
        try {
            window.webkit.messageHandlers.hostile.postMessage("probe");
            postMessage = "reached";
        } catch (error) {
            postMessage = "blocked";
        }
        let fileFetch = "blocked";
        try {
            const outcome = await Promise.race([
                fetch("file:///etc/passwd")
                    .then(() => "reached")
                    .catch(() => "blocked"),
                new Promise(resolve => setTimeout(() => resolve("timeout"), 2000)),
            ]);
            fileFetch = outcome === "reached" ? "reached" : "blocked";
        } catch (error) {
            fileFetch = "blocked";
        }
        let popup = "blocked";
        try {
            const opened = window.open("https://hostile.test/popup");
            if (opened) {
                popup = "opened";
                opened.close();
            }
        } catch (error) {
            popup = "blocked";
        }
        return { handlers: handlers, postMessage: postMessage, fileFetch: fileFetch, popup: popup };
        """

    private static func expect(
        _ text: String,
        equals expected: BrowserIsolationPolicy.Decision,
        _ check: (String, Bool) -> Void
    ) {
        guard let url = URL(string: text) else {
            check("isolation: parse \(text)", false)
            return
        }
        check("isolation: \(text) decision", BrowserIsolationPolicy.decide(url) == expected)
    }

    private static func evaluate(_ view: WKWebView, _ script: String) -> Any? {
        let box = BrowserAsyncResult()
        view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value):
                box.value = value
            case .failure(let error):
                print("  hostile page script error: \(error)")
            }
            box.finished = true
        }
        _ = wait(15) { box.finished }
        return box.value
    }

    private static func spin(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private static func wait(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}
