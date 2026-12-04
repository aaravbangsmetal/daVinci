import Dispatch
import Foundation

/// A system memory-pressure signal, in the order macOS reports it.
public enum BrowserMemoryPressure: Equatable, Sendable {
    case warning
    case critical
}

/// When a hidden page becomes a candidate for release.
public struct BrowserMemoryPolicy: Equatable, Sendable {
    /// Warning pressure is common and often transient, so only pages hidden
    /// for a long time give up their web view.
    public var warningHiddenInterval: TimeInterval
    /// Critical pressure needs memory sooner, so the hidden interval shortens.
    public var criticalHiddenInterval: TimeInterval

    public init(
        warningHiddenInterval: TimeInterval = 10 * 60,
        criticalHiddenInterval: TimeInterval = 60
    ) {
        self.warningHiddenInterval = max(0, warningHiddenInterval)
        self.criticalHiddenInterval = max(0, criticalHiddenInterval)
    }

    public func hiddenInterval(for pressure: BrowserMemoryPressure) -> TimeInterval {
        switch pressure {
        case .warning:
            return warningHiddenInterval
        case .critical:
            return criticalHiddenInterval
        }
    }
}

/// A page that can give its live WebKit view back while keeping its place.
///
/// Suspension is separate from the pane's normal failure and restore paths:
/// the URL and zoom stay, the content process is released, and a later visit
/// loads the URL again.
@MainActor
public protocol BrowserMemoryPage: BrowserPage {
    var isSuspendedForMemory: Bool { get }
    func suspendForMemory()
    func restoreAfterMemorySuspension()

    /// Reports whether the page holds form changes that would be lost.
    /// Implementations must fail safe: an unreadable page counts as dirty.
    func hasUnsavedFormInput(
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    )
}

/// Releases long-hidden browser pages when macOS reports memory pressure.
///
/// The coordinator never decides on its own that hidden content is
/// disposable: it asks the page first. A dirty page is kept live even at
/// critical pressure, because losing typed input is worse than using memory.
/// A page whose answer is missing or unreadable is treated the same way.
@MainActor
public final class BrowserMemoryCoordinator {
    private struct Entry {
        weak var page: (any BrowserMemoryPage)?
        var isVisible: Bool
        var lastVisibleAt: TimeInterval
    }

    public let policy: BrowserMemoryPolicy
    public var now: () -> TimeInterval

    public private(set) var lastPressure: BrowserMemoryPressure?
    public private(set) var suspendedPageCount = 0
    public private(set) var keptDirtyPageCount = 0

    /// Called after a page releases its web view, for a workspace that wants
    /// to show a small "reloaded to free memory" note.
    public var onSuspend: ((any BrowserMemoryPage) -> Void)?
    /// Called when pressure reached a page but its unsaved input kept it live.
    public var onKeptForUnsavedInput: ((any BrowserMemoryPage) -> Void)?

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var pendingChecks: Set<ObjectIdentifier> = []
    private var pressureSource: DispatchSourceMemoryPressure?

    public init(
        policy: BrowserMemoryPolicy = BrowserMemoryPolicy(),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.policy = policy
        self.now = now
    }

    public var registeredPageCount: Int {
        entries.count
    }

    public func isVisible(_ page: any BrowserMemoryPage) -> Bool {
        entries[ObjectIdentifier(page)]?.isVisible ?? false
    }

    public func register(
        _ page: any BrowserMemoryPage,
        visible: Bool = false,
        at time: TimeInterval? = nil
    ) {
        let moment = time ?? now()
        entries[ObjectIdentifier(page)] = Entry(
            page: page,
            isVisible: visible,
            lastVisibleAt: moment
        )
        if visible, page.isSuspendedForMemory {
            page.restoreAfterMemorySuspension()
        }
    }

    public func unregister(_ page: any BrowserMemoryPage) {
        let id = ObjectIdentifier(page)
        entries.removeValue(forKey: id)
        pendingChecks.remove(id)
    }

    /// Tell the coordinator whether the pane is on screen. A page that was
    /// suspended returns only when it becomes visible again.
    public func setVisible(
        _ page: any BrowserMemoryPage,
        _ visible: Bool,
        at time: TimeInterval? = nil
    ) {
        let moment = time ?? now()
        let id = ObjectIdentifier(page)
        var entry = entries[id] ?? Entry(
            page: page,
            isVisible: false,
            lastVisibleAt: moment
        )
        if visible {
            entry.isVisible = true
            entry.lastVisibleAt = moment
            entries[id] = entry
            if page.isSuspendedForMemory {
                page.restoreAfterMemorySuspension()
            }
        } else {
            if entry.isVisible {
                entry.lastVisibleAt = moment
            }
            entry.isVisible = false
            entries[id] = entry
        }
    }

    /// The deterministic entry point used by tests and by the dispatch source.
    public func handleMemoryPressure(
        _ pressure: BrowserMemoryPressure,
        at time: TimeInterval? = nil
    ) {
        lastPressure = pressure
        let moment = time ?? now()
        let interval = policy.hiddenInterval(for: pressure)

        // A page callback or an observer can unregister or hide a page while
        // this loop is running, so iterate a snapshot rather than the live key
        // view.
        for id in Array(entries.keys) {
            guard let entry = entries[id] else { continue }
            guard let page = entry.page else {
                entries.removeValue(forKey: id)
                pendingChecks.remove(id)
                continue
            }
            guard !entry.isVisible,
                  !page.isSuspendedForMemory,
                  !pendingChecks.contains(id),
                  moment - entry.lastVisibleAt >= interval
            else {
                continue
            }

            pendingChecks.insert(id)
            page.hasUnsavedFormInput { [weak self] isDirty in
                guard let self else { return }
                self.pendingChecks.remove(id)
                guard let current = self.entries[id],
                      let page = current.page,
                      !current.isVisible,
                      !page.isSuspendedForMemory,
                      self.now() - current.lastVisibleAt >= interval
                else {
                    return
                }
                if isDirty {
                    self.keptDirtyPageCount += 1
                    self.onKeptForUnsavedInput?(page)
                    return
                }
                page.suspendForMemory()
                guard page.isSuspendedForMemory else { return }
                self.suspendedPageCount += 1
                self.onSuspend?(page)
            }
        }
    }

    /// Watch the system's memory-pressure notifications. Tests drive
    /// `handleMemoryPressure` directly, so they never wait for the kernel.
    public func startMonitoring() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self, let source = self.pressureSource else { return }
            self.handleMemoryPressure(
                source.data.contains(.critical) ? .critical : .warning
            )
        }
        pressureSource = source
        source.resume()
    }

    public func stopMonitoring() {
        pressureSource?.cancel()
        pressureSource = nil
    }
}
