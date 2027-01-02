import AppKit
import Foundation

/// App-runner checks for browser memory pressure behavior. Everything except
/// the lazy `WKWebView` release check uses a fake page, so no network or live
/// content process is needed.
@MainActor
public enum BrowserMemoryChecks {
    public static func run(_ check: (String, Bool) -> Void) {
        policyChecks(check)
        suspensionChecks(check)
        pressureBoundaryChecks(check)
        multiPageChecks(check)
        unsavedInputChecks(check)
        pendingCheckChecks(check)
        registrationChecks(check)
        webViewChecks(check)
    }

    private static func policyChecks(_ check: (String, Bool) -> Void) {
        let policy = BrowserMemoryPolicy(
            warningHiddenInterval: 300,
            criticalHiddenInterval: 30
        )
        check("browser memory: warning interval", policy.hiddenInterval(for: .warning) == 300)
        check("browser memory: critical interval is shorter", policy.hiddenInterval(for: .critical) == 30)

        let clamped = BrowserMemoryPolicy(
            warningHiddenInterval: -10,
            criticalHiddenInterval: -1
        )
        check("browser memory: negative intervals clamp to zero", clamped.warningHiddenInterval == 0)
        check("browser memory: negative critical clamps to zero", clamped.criticalHiddenInterval == 0)
    }

    private static func suspensionChecks(_ check: (String, Bool) -> Void) {
        let url = URL(string: "http://localhost:3000/app")!
        let page = FakeMemoryPage()
        page.load(url)
        let coordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 600, criticalHiddenInterval: 60),
            now: { 1_000 }
        )
        var suspendedPages = 0
        coordinator.onSuspend = { _ in suspendedPages += 1 }

        coordinator.register(page, visible: false, at: 0)
        coordinator.handleMemoryPressure(.warning, at: 599)
        check("browser memory: a recently hidden page stays live", !page.isSuspendedForMemory)
        check("browser memory: no suspension is counted yet", coordinator.suspendedPageCount == 0)

        coordinator.handleMemoryPressure(.warning, at: 600)
        check("browser memory: a long-hidden page suspends", page.isSuspendedForMemory)
        check("browser memory: suspension is counted", coordinator.suspendedPageCount == 1)
        check("browser memory: suspension is reported", suspendedPages == 1)
        check("browser memory: the URL survives suspension", page.currentURL == url)

        let suspends = page.suspendCount
        coordinator.handleMemoryPressure(.warning, at: 900)
        check("browser memory: a suspended page is not released twice", page.suspendCount == suspends)

        coordinator.setVisible(page, true, at: 950)
        check("browser memory: a return restores the page", !page.isSuspendedForMemory)
        check("browser memory: restore is requested once", page.restoreCount == 1)
        check("browser memory: restore reopens the saved URL", page.loads.last == url)
    }

    private static func pressureBoundaryChecks(_ check: (String, Bool) -> Void) {
        let page = FakeMemoryPage()
        page.load(URL(string: "https://example.com")!)
        let coordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 600, criticalHiddenInterval: 30)
        )
        coordinator.register(page, visible: true, at: 0)
        coordinator.handleMemoryPressure(.critical, at: 10_000)
        check("browser memory: a visible page never suspends", !page.isSuspendedForMemory)

        let hidden = FakeMemoryPage()
        hidden.load(URL(string: "https://example.com")!)
        coordinator.register(hidden, visible: false, at: 0)
        coordinator.handleMemoryPressure(.critical, at: 29)
        check("browser memory: critical still honors its own interval", !hidden.isSuspendedForMemory)
        coordinator.handleMemoryPressure(.critical, at: 30)
        check("browser memory: critical uses the shorter interval", hidden.isSuspendedForMemory)
    }

    private static func multiPageChecks(_ check: (String, Bool) -> Void) {
        let coordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 60, criticalHiddenInterval: 60)
        )
        var pages: [FakeMemoryPage] = []
        for index in 0..<10 {
            let page = FakeMemoryPage()
            page.load(URL(string: "http://localhost:\(3000 + index)/")!)
            pages.append(page)
            coordinator.register(page, visible: false, at: 0)
        }
        let visible = pages[0]
        coordinator.setVisible(visible, true, at: 10)

        coordinator.handleMemoryPressure(.critical, at: 60)
        check("browser memory: all ten hidden pages suspend", pages.dropFirst().allSatisfy(\.isSuspendedForMemory))
        check("browser memory: the visible page among ten stays live", !visible.isSuspendedForMemory)
        check("browser memory: nine pages are counted", coordinator.suspendedPageCount == 9)

        for page in pages {
            coordinator.setVisible(page, true, at: 70)
        }
        check("browser memory: all ten pages restore for the workspace", pages.allSatisfy { !$0.isSuspendedForMemory })
    }

    private static func unsavedInputChecks(_ check: (String, Bool) -> Void) {
        let page = FakeMemoryPage()
        page.load(URL(string: "https://example.com/form")!)
        page.hasDirtyInput = true
        var keptPages = 0
        let coordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 0, criticalHiddenInterval: 0)
        )
        coordinator.onKeptForUnsavedInput = { _ in keptPages += 1 }
        coordinator.register(page, visible: false, at: 0)

        coordinator.handleMemoryPressure(.warning, at: 1)
        check("browser memory: dirty input blocks warning suspension", !page.isSuspendedForMemory)
        check("browser memory: dirty input is reported", keptPages == 1)
        check("browser memory: dirty input is counted", coordinator.keptDirtyPageCount == 1)

        coordinator.handleMemoryPressure(.critical, at: 2)
        check("browser memory: dirty input blocks critical suspension", !page.isSuspendedForMemory)
        check("browser memory: critical keeps the page too", keptPages == 2)
        check("browser memory: dirty page never releases its URL", page.currentURL != nil)

        let unreadable = FakeMemoryPage()
        unreadable.load(URL(string: "https://example.com/unknown")!)
        unreadable.dirtyCheckFails = true
        coordinator.register(unreadable, visible: false, at: 0)
        coordinator.handleMemoryPressure(.critical, at: 3)
        check("browser memory: an unreadable page fails safe", !unreadable.isSuspendedForMemory)
    }

    private static func pendingCheckChecks(_ check: (String, Bool) -> Void) {
        let page = FakeMemoryPage()
        page.load(URL(string: "https://example.com/late")!)
        page.defersDirtyCheck = true
        let coordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 0, criticalHiddenInterval: 0)
        )
        coordinator.register(page, visible: false, at: 0)

        coordinator.handleMemoryPressure(.warning, at: 1)
        check("browser memory: a slow page check does not suspend immediately", !page.isSuspendedForMemory)

        coordinator.setVisible(page, true, at: 2)
        page.completeDirtyCheck(false)
        check("browser memory: becoming visible cancels a pending suspension", !page.isSuspendedForMemory)
        check("browser memory: the stale check does not count a suspension", coordinator.suspendedPageCount == 0)
        coordinator.unregister(page)

        let removed = FakeMemoryPage()
        removed.load(URL(string: "https://example.com/removed-late")!)
        removed.defersDirtyCheck = true
        coordinator.register(removed, visible: false, at: 0)
        coordinator.handleMemoryPressure(.critical, at: 3)
        coordinator.unregister(removed)
        removed.completeDirtyCheck(false)
        check("browser memory: unregistering cancels a pending suspension", !removed.isSuspendedForMemory)
        check("browser memory: a removed page is not counted", coordinator.suspendedPageCount == 0)
        check("browser memory: a removed page leaves registration", coordinator.registeredPageCount == 0)
    }

    private static func registrationChecks(_ check: (String, Bool) -> Void) {
        let page = FakeMemoryPage()
        page.load(URL(string: "https://example.com/removed")!)
        let coordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 0, criticalHiddenInterval: 0)
        )
        coordinator.register(page, visible: false, at: 0)
        coordinator.unregister(page)
        coordinator.handleMemoryPressure(.critical, at: 10)
        check("browser memory: an unregistered page is ignored", !page.isSuspendedForMemory)
        check("browser memory: registration count drops", coordinator.registeredPageCount == 0)

        coordinator.register(page, visible: true, at: 20)
        check("browser memory: visibility is recorded", coordinator.isVisible(page))
        coordinator.setVisible(page, false, at: 30)
        check("browser memory: hiding is recorded", !coordinator.isVisible(page))

        let returning = FakeMemoryPage()
        returning.load(URL(string: "https://example.com/returning")!)
        returning.suspendForMemory()
        coordinator.register(returning, visible: true, at: 40)
        check("browser memory: registering a visible page restores it", !returning.isSuspendedForMemory)
        check("browser memory: a registered return reloads the URL", returning.loads.last != nil)

        let aged = FakeMemoryPage()
        aged.load(URL(string: "https://example.com/aged")!)
        let agedCoordinator = BrowserMemoryCoordinator(
            policy: BrowserMemoryPolicy(warningHiddenInterval: 300, criticalHiddenInterval: 300)
        )
        agedCoordinator.register(aged, visible: false, at: 0)
        agedCoordinator.setVisible(aged, false, at: 500)
        agedCoordinator.handleMemoryPressure(.warning, at: 600)
        check("browser memory: repeated hidden signals keep the original timestamp", aged.isSuspendedForMemory)
    }

    private static func webViewChecks(_ check: (String, Bool) -> Void) {
        let page = WebKitBrowserPage()
        let url = URL(string: "about:blank")!
        page.load(url)
        check("browser memory: a loaded page owns a web view", page.hasCreatedWebView)
        check("browser memory: the page reports its URL while loading", page.currentURL == url)

        page.pageZoom = 1.25
        page.isInspectable = false
        page.suspendForMemory()
        check("browser memory: suspension releases the web view", !page.hasCreatedWebView)
        check("browser memory: suspension is visible to callers", page.isSuspendedForMemory)
        check("browser memory: the URL survives a real release", page.currentURL == url)
        check("browser memory: zoom is remembered while suspended", page.pageZoom == 1.25)
        check("browser memory: inspector setting survives suspension", !page.isInspectable)

        page.reload()
        check("browser memory: reload restores a suspended page", !page.isSuspendedForMemory)
        check("browser memory: reload rebuilds the web view", page.hasCreatedWebView)

        page.suspendForMemory()
        page.setProfileSelection(.privatePane)
        check("browser memory: switching profiles leaves the page suspended",
              page.isSuspendedForMemory && !page.hasCreatedWebView)
        page.restoreAfterMemorySuspension()
        check("browser memory: restoring builds a web view again", page.hasCreatedWebView)
        check("browser memory: restoring clears the suspended flag", !page.isSuspendedForMemory)
        check("browser memory: restoring keeps the URL", page.currentURL == url)
        check("browser memory: restoring keeps the zoom", page.pageZoom == 1.25)
        check("browser memory: restoring keeps the inspector setting", !page.isInspectable)
    }
}

@MainActor
private final class FakeMemoryPage: BrowserMemoryPage {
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
    var onNavigationFailure: ((BrowserNavigationFailure) -> Void)?
    var onNavigationSuccess: (() -> Void)?
    var onPopupRequest: ((BrowserPopupRequest) -> Void)?
    var onAuthenticationRequest:
        ((BrowserHTTPAuthChallenge, @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void) -> Void)?
    var downloadHandler: BrowserDownloadHandler?

    var loads: [URL] = []
    var hasDirtyInput = false
    var dirtyCheckFails = false
    var defersDirtyCheck = false
    var suspendCount = 0
    var restoreCount = 0
    private(set) var isSuspendedForMemory = false
    private var pendingDirtyCheck: (@MainActor @Sendable (Bool) -> Void)?

    func load(_ url: URL) {
        loads.append(url)
        currentURL = url
        onStateChange?()
    }

    func goBack() {}
    func goForward() {}

    func reload() {
        if isSuspendedForMemory {
            restoreAfterMemorySuspension()
        }
    }

    func stopLoading() {}

    func find(
        _ query: String,
        forward: Bool,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        completion(false)
    }

    func suspendForMemory() {
        guard !isSuspendedForMemory else { return }
        suspendCount += 1
        isSuspendedForMemory = true
        onStateChange?()
    }

    func restoreAfterMemorySuspension() {
        guard isSuspendedForMemory else { return }
        restoreCount += 1
        isSuspendedForMemory = false
        if let url = currentURL {
            load(url)
        }
    }

    func hasUnsavedFormInput(
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        if defersDirtyCheck {
            pendingDirtyCheck = completion
        } else {
            completion(hasDirtyInput || dirtyCheckFails)
        }
    }

    func completeDirtyCheck(_ dirty: Bool) {
        let completion = pendingDirtyCheck
        pendingDirtyCheck = nil
        completion?(dirty)
    }
}
