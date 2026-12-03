import AppKit

/// The part of a browser pane the workspace saves and restores.
///
/// A browser pane's live page belongs to WebKit, but its URL and zoom are
/// enough to reopen it after a move, a window restore or an undo-close.
public struct BrowserPaneState: Equatable, Sendable {
    public var url: URL?
    public var zoom: Double

    public init(url: URL?, zoom: Double = 1.0) {
        self.url = url
        self.zoom = BrowserZoom.clamped(zoom)
    }
}

/// Owns one browser pane: its page, address, find bar, zoom and crash state.
///
/// The controller is deliberately independent of the workspace split model.
/// A `BrowserPaneView` can be placed in a split like a terminal view, moved to
/// another container without rebuilding the page, and restored from
/// `BrowserPaneState`. Undo and split commands belong to P10; the pane offers
/// the state and the stable view they need.
@MainActor
public final class BrowserPaneController {
    public let page: BrowserPage
    public let view: BrowserPaneView

    public private(set) var failure: BrowserPaneFailure = .none
    public private(set) var zoom: Double = 1.0
    public private(set) var isFindVisible = false
    public private(set) var lastRejectedAddress: String?

    public var openExternal: (URL) -> Bool
    public var onURLChange: ((URL?) -> Void)?

    private var lastURL: URL?

    public init(
        page: BrowserPage = WebKitBrowserPage(),
        view: BrowserPaneView = BrowserPaneView(),
        openExternal: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.page = page
        self.view = view
        self.openExternal = openExternal

        page.view.frame = view.contentContainer.bounds
        page.view.autoresizingMask = [.width, .height]
        view.contentContainer.addSubview(page.view, positioned: .below, relativeTo: view.failureOverlay)
        view.failureOverlay.onReload = { [weak self] in
            self?.reloadAfterFailure()
        }
        page.onStateChange = { [weak self] in
            self?.refresh()
        }
        page.onProcessTerminated = { [weak self] in
            self?.handleProcessTermination()
        }
        view.onAction = { [weak self] action in
            self?.perform(action)
        }
        refresh()
    }

    public var currentURL: URL? {
        page.currentURL ?? lastURL
    }

    public var isInspectable: Bool {
        page.isInspectable
    }

    /// Navigate to text typed in the address field.
    @discardableResult
    public func navigate(to text: String) -> Bool {
        guard let url = BrowserAddress.url(from: text) else {
            lastRejectedAddress = text
            NSSound.beep()
            refresh()
            return false
        }
        lastRejectedAddress = nil
        lastURL = url
        page.load(url)
        refresh()
        return true
    }

    /// Navigate to a URL supplied by the workspace or a link.
    @discardableResult
    public func load(_ url: URL) -> Bool {
        guard isWebURL(url) else {
            lastRejectedAddress = url.absoluteString
            refresh()
            return false
        }
        lastRejectedAddress = nil
        lastURL = url
        page.load(url)
        refresh()
        return true
    }

    public func goBack() {
        page.goBack()
        refresh()
    }

    public func goForward() {
        page.goForward()
        refresh()
    }

    public func reload() {
        if failure.isVisible {
            reloadAfterFailure()
        } else {
            page.reload()
            refresh()
        }
    }

    public func stopLoading() {
        page.stopLoading()
        refresh()
    }

    public func showFind() {
        isFindVisible = true
        refresh()
        view.focusFindField()
    }

    public func closeFind() {
        isFindVisible = false
        view.setFindStatus("")
        refresh()
    }

    public func find(_ query: String, forward: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            view.setFindStatus("")
            return
        }
        isFindVisible = true
        refresh()
        page.find(trimmed, forward: forward) { [weak self] found in
            self?.view.setFindStatus(found ? "Found" : "Not found")
            self?.refresh()
        }
    }

    public func setZoom(_ value: Double) {
        zoom = BrowserZoom.clamped(value)
        page.pageZoom = zoom
        refresh()
    }

    public func zoomIn() {
        setZoom(BrowserZoom.increased(zoom))
    }

    public func zoomOut() {
        setZoom(BrowserZoom.decreased(zoom))
    }

    public func resetZoom() {
        setZoom(1.0)
    }

    public func toggleInspector() {
        page.isInspectable.toggle()
        refresh()
    }

    public func setInspectable(_ enabled: Bool) {
        page.isInspectable = enabled
        refresh()
    }

    /// Send the current page to the user's default browser. Returns whether
    /// the system accepted the URL; a pane with no page does nothing.
    @discardableResult
    public func openInDefaultBrowser() -> Bool {
        guard let url = currentURL else { return false }
        return openExternal(url)
    }

    public func reloadAfterFailure() {
        failure = .none
        view.showFailure(.none)
        page.reload()
        refresh()
    }

    public func snapshotState() -> BrowserPaneState {
        BrowserPaneState(url: currentURL, zoom: zoom)
    }

    public func restore(_ state: BrowserPaneState) {
        zoom = state.zoom
        page.pageZoom = zoom
        if let url = state.url {
            _ = load(url)
        } else {
            refresh()
        }
    }

    /// Deterministic entry point for the app test runner. It arrives through
    /// the same callback WebKit uses for a terminated web content process.
    public func handleProcessTerminationForTesting() {
        handleProcessTermination()
    }

    private func handleProcessTermination() {
        failure = .crashed
        view.showFailure(.crashed)
        refresh()
    }

    private func perform(_ action: BrowserPaneAction) {
        switch action {
        case .back:
            goBack()
        case .forward:
            goForward()
        case .reload:
            reload()
        case .submitAddress(let text):
            _ = navigate(to: text)
        case .find:
            showFind()
        case .findNext(let query):
            find(query, forward: true)
        case .findPrevious(let query):
            find(query, forward: false)
        case .closeFind:
            closeFind()
        case .zoomIn:
            zoomIn()
        case .zoomOut:
            zoomOut()
        case .zoomReset:
            resetZoom()
        case .inspector:
            toggleInspector()
        case .openExternal:
            _ = openInDefaultBrowser()
        }
    }

    private func refresh() {
        if let url = page.currentURL {
            lastURL = url
            onURLChange?(url)
        }

        let addressURL = page.currentURL ?? lastURL
        view.apply(
            BrowserPaneUIState(
                addressText: BrowserAddress.displayText(for: addressURL),
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward,
                isLoading: page.isLoading,
                zoomPercent: BrowserZoom.percent(zoom),
                findVisible: isFindVisible,
                isInspectable: page.isInspectable,
                hasAddress: addressURL != nil
            )
        )
    }

    private func isWebURL(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", "about":
            return true
        default:
            return false
        }
    }
}
