import AppKit
import Foundation

/// App-runner checks for the browser pane. Everything except the lazy
/// `WKWebView` check uses a fake page, so the suite never needs a network.
@MainActor
public enum BrowserPaneChecks {
    public static func run(_ check: (String, Bool) -> Void) {
        addressChecks(check)
        zoomChecks(check)
        lazyWebViewChecks(check)
        navigationChecks(check)
        findChecks(check)
        zoomControlChecks(check)
        inspectorChecks(check)
        externalBrowserChecks(check)
        crashChecks(check)
        restoreChecks(check)
    }

    private static func addressChecks(_ check: (String, Bool) -> Void) {
        check(
            "browser address: bare host defaults to https",
            BrowserAddress.url(from: "example.com")?.absoluteString == "https://example.com"
        )
        check(
            "browser address: localhost defaults to http",
            BrowserAddress.url(from: "localhost:3000")?.absoluteString == "http://localhost:3000"
        )
        check(
            "browser address: loopback IPv4 defaults to http",
            BrowserAddress.url(from: "127.0.0.1:8080/x")?.absoluteString == "http://127.0.0.1:8080/x"
        )
        check(
            "browser address: IPv6 loopback defaults to http",
            BrowserAddress.url(from: "[::1]:3000")?.absoluteString == "http://[::1]:3000"
        )
        check(
            "browser address: explicit https is kept",
            BrowserAddress.url(from: "https://example.com/a?b=c")?.absoluteString == "https://example.com/a?b=c"
        )
        check(
            "browser address: localhost lookalike keeps https",
            BrowserAddress.url(from: "localhost.example.com")?.absoluteString == "https://localhost.example.com"
        )
        check(
            "browser address: loopback lookalike keeps https",
            BrowserAddress.url(from: "127.0.0.1.example.com")?.absoluteString == "https://127.0.0.1.example.com"
        )
        check(
            "browser address: about is allowed",
            BrowserAddress.url(from: "about:blank")?.absoluteString == "about:blank"
        )
        check("browser address: empty is rejected", BrowserAddress.url(from: "   ") == nil)
        check("browser address: file is rejected", BrowserAddress.url(from: "file:///etc/passwd") == nil)
        check(
            "browser address: javascript is rejected",
            BrowserAddress.url(from: "javascript:alert(1)") == nil
        )
        check("browser address: malformed host is rejected", BrowserAddress.url(from: "http://") == nil)
    }

    private static func zoomChecks(_ check: (String, Bool) -> Void) {
        check("browser zoom: default is 100 percent", BrowserZoom.percent(1.0) == 100)
        check("browser zoom: clamps low", BrowserZoom.clamped(0.1) == BrowserZoom.minimum)
        check("browser zoom: clamps high", BrowserZoom.clamped(9) == BrowserZoom.maximum)
        check("browser zoom: non-finite falls back to 100", BrowserZoom.clamped(.nan) == 1.0)
        check("browser zoom: increase uses the step", BrowserZoom.increased(1.0) == BrowserZoom.step)
        check("browser zoom: decrease uses the step", BrowserZoom.decreased(BrowserZoom.step) == 1.0)
        check(
            "browser zoom: percent rounds",
            BrowserZoom.percent(BrowserZoom.increased(1.0)) == 125
        )
    }

    private static func lazyWebViewChecks(_ check: (String, Bool) -> Void) {
        let page = WebKitBrowserPage()
        check("browser lazy: no web view at construction", !page.hasCreatedWebView)
        _ = page.view
        check("browser lazy: hosting the container builds nothing", !page.hasCreatedWebView)
        check("browser lazy: reading zoom builds nothing", page.pageZoom == 1.0 && !page.hasCreatedWebView)
    }

    private static func navigationChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        check("browser navigation: starts without an address", !pane.view.state.hasAddress)
        check("browser navigation: rejects a file URL", !pane.navigate(to: "file:///etc/passwd"))
        check("browser navigation: rejected URL does not load", page.loads.isEmpty)
        check("browser navigation: records the rejected text", pane.lastRejectedAddress == "file:///etc/passwd")

        check("browser navigation: accepts a bare host", pane.navigate(to: "example.com/docs"))
        check("browser navigation: loaded once", page.loads.count == 1)
        check(
            "browser navigation: normalized URL",
            page.loads.first?.absoluteString == "https://example.com/docs"
        )
        check("browser navigation: address field follows", pane.view.addressField.stringValue == "https://example.com/docs")
        check("browser navigation: pane has an address", pane.view.state.hasAddress)

        page.canGoBack = true
        page.canGoForward = true
        page.notifyStateChange()
        check("browser navigation: back button enables", pane.view.backButton.isEnabled)
        check("browser navigation: forward button enables", pane.view.forwardButton.isEnabled)

        pane.goBack()
        pane.goForward()
        check("browser navigation: back reaches the page", page.backCount == 1)
        check("browser navigation: forward reaches the page", page.forwardCount == 1)

        check("browser navigation: workspace load accepts https", pane.load(URL(string: "https://localhost:4000")!))
        check("browser navigation: workspace load rejects file", !pane.load(URL(fileURLWithPath: "/tmp/x.html")))
    }

    private static func findChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        check("browser find: starts hidden", pane.view.findBar.isHidden)
        pane.showFind()
        check("browser find: show makes it visible", !pane.view.findBar.isHidden)
        check("browser find: state tracks visibility", pane.isFindVisible)

        page.findResult = true
        pane.find("needle", forward: true)
        check("browser find: query reaches the page", page.findCalls.last?.query == "needle")
        check("browser find: forward direction reaches the page", page.findCalls.last?.forward == true)
        check("browser find: found status", pane.view.findStatusLabel.stringValue == "Found")

        page.findResult = false
        pane.find("missing", forward: false)
        check("browser find: backward direction reaches the page", page.findCalls.last?.forward == false)
        check("browser find: missing status", pane.view.findStatusLabel.stringValue == "Not found")

        let count = page.findCalls.count
        pane.find("   ", forward: true)
        check("browser find: blank query does nothing", page.findCalls.count == count)

        pane.closeFind()
        check("browser find: close hides the bar", pane.view.findBar.isHidden)
        check("browser find: close clears the status", pane.view.findStatusLabel.stringValue.isEmpty)
    }

    private static func zoomControlChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        pane.zoomIn()
        check("browser zoom control: zoom in reaches the page", page.pageZoom == BrowserZoom.step)
        check("browser zoom control: state follows", pane.zoom == BrowserZoom.step)
        check("browser zoom control: percent in UI", pane.view.state.zoomPercent == 125)

        pane.zoomOut()
        check("browser zoom control: zoom out returns to 100", page.pageZoom == 1.0)

        pane.setZoom(50)
        check("browser zoom control: high zoom is clamped", pane.zoom == BrowserZoom.maximum)
        check("browser zoom control: page receives the clamp", page.pageZoom == BrowserZoom.maximum)

        pane.resetZoom()
        check("browser zoom control: reset returns to 100", pane.zoom == 1.0)
    }

    private static func inspectorChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        check("browser inspector: inspectable by default", pane.isInspectable)
        pane.toggleInspector()
        check("browser inspector: toggle disables", !pane.isInspectable)
        check("browser inspector: page receives the change", !page.isInspectable)
        pane.setInspectable(true)
        check("browser inspector: explicit enable", page.isInspectable)
    }

    private static func externalBrowserChecks(_ check: (String, Bool) -> Void) {
        var opened: [URL] = []
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { url in
            opened.append(url)
            return true
        })

        check("browser external: no page does nothing", !pane.openInDefaultBrowser())
        check("browser external: no page opens nothing", opened.isEmpty)

        _ = pane.navigate(to: "localhost:3000")
        check("browser external: opens the current page", pane.openInDefaultBrowser())
        check("browser external: passes the URL", opened.last?.absoluteString == "http://localhost:3000")
    }

    private static func crashChecks(_ check: (String, Bool) -> Void) {
        let firstPage = FakeBrowserPage()
        let secondPage = FakeBrowserPage()
        let first = BrowserPaneController(page: firstPage, openExternal: { _ in true })
        let second = BrowserPaneController(page: secondPage, openExternal: { _ in true })

        _ = first.navigate(to: "localhost:3000")
        _ = second.navigate(to: "localhost:3001")

        firstPage.simulateProcessTermination()

        check("browser crash: only the crashed pane shows failure", first.failure == .crashed && second.failure == .none)
        check("browser crash: crashed overlay is visible", !first.view.failureOverlay.isHidden)
        check("browser crash: other pane overlay stays hidden", second.view.failureOverlay.isHidden)
        check("browser crash: crashed pane offers Reload", first.view.failureOverlay.reloadButton.title == "Reload")
        check("browser crash: Reload binds Return", first.view.failureOverlay.reloadButton.keyEquivalent == "\r")
        check("browser crash: other pane has no action", second.view.failureOverlay.reloadButton.isHidden)
        check("browser crash: title names the stopped process", first.view.failureOverlay.titleLabel.stringValue == "Page process stopped")
        check("browser crash: keeps the URL", first.currentURL?.absoluteString == "http://localhost:3000")
        check(
            "browser crash: exposes an accessibility label",
            first.view.failureOverlay.accessibilityLabel() == "Page process stopped"
        )

        let reloadsBefore = firstPage.reloadCount
        first.view.failureOverlay.reloadButton.performClick(nil)
        check("browser crash: Reload reloads the page", firstPage.reloadCount == reloadsBefore + 1)
        check("browser crash: Reload clears this pane's overlay", first.view.failureOverlay.isHidden)
        check("browser crash: Reload leaves other pane alone", second.view.failureOverlay.isHidden)
        check("browser crash: reload keeps the URL", first.currentURL?.absoluteString == "http://localhost:3000")
    }

    private static func restoreChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })
        _ = pane.navigate(to: "localhost:5173/app")
        pane.setZoom(BrowserZoom.increased(1.0))

        let state = pane.snapshotState()
        check("browser restore: snapshot keeps the URL", state.url?.absoluteString == "http://localhost:5173/app")
        check("browser restore: snapshot keeps the zoom", state.zoom == BrowserZoom.step)

        let restoredPage = FakeBrowserPage()
        let restored = BrowserPaneController(page: restoredPage, openExternal: { _ in true })
        restored.restore(state)
        check("browser restore: reloads the saved URL", restoredPage.loads.last?.absoluteString == "http://localhost:5173/app")
        check("browser restore: reapplies the zoom", restoredPage.pageZoom == BrowserZoom.step)
        check("browser restore: controller state keeps the zoom", restored.zoom == BrowserZoom.step)
    }
}

@MainActor
private final class FakeBrowserPage: BrowserPage {
    let view = NSView()

    var currentURL: URL?
    var title: String? = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var isInspectable = true

    var pageZoom: Double = 1.0

    var onStateChange: (() -> Void)?
    var onProcessTerminated: (() -> Void)?

    var loads: [URL] = []
    var backCount = 0
    var forwardCount = 0
    var reloadCount = 0
    var stopCount = 0
    var findCalls: [(query: String, forward: Bool)] = []
    var findResult = true

    func load(_ url: URL) {
        loads.append(url)
        currentURL = url
        onStateChange?()
    }

    func goBack() {
        backCount += 1
        onStateChange?()
    }

    func goForward() {
        forwardCount += 1
        onStateChange?()
    }

    func reload() {
        reloadCount += 1
        onStateChange?()
    }

    func stopLoading() {
        stopCount += 1
        onStateChange?()
    }

    func find(
        _ query: String,
        forward: Bool,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        findCalls.append((query, forward))
        completion(findResult)
    }

    func notifyStateChange() {
        onStateChange?()
    }

    func simulateProcessTermination() {
        onProcessTerminated?()
    }
}
