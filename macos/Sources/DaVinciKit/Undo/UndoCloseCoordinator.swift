import AppKit
import Foundation

/// The workspace operations undo needs.
///
/// `retain` moves a closed pane, tab or window to the closing list without
/// interrupting its programs. `restore` puts the same content back. `discard`
/// is the only call that may terminate it, and runs only when the grace
/// period ends or a newer close in the same scope replaces the record.
@MainActor
public protocol UndoCloseHost: AnyObject {
    func retain(_ item: ClosedItem)
    func restore(_ item: ClosedItem)
    func discard(_ item: ClosedItem)
}

/// App-side owner of the closing list and its toast.
///
/// A close is recorded, never terminated, so undoing it resumes the exact
/// pane content. The coordinator only asks the host to discard after the
/// 30-second grace or when the same scope closes again.
@MainActor
public final class UndoCloseCoordinator {
    public let host: any UndoCloseHost

    private var store = UndoCloseStore()
    private(set) public var toast: UndoToast?

    /// Called after every change so the workspace can update the toast view.
    public var onChange: ((UndoToast?) -> Void)?

    public init(host: any UndoCloseHost) {
        self.host = host
    }

    public var pendingCount: Int { store.count }

    /// Record a close after the host has removed it from the layout. The
    /// previous record in the same scope is discarded, matching the daemon's
    /// one-slot-per-scope retention.
    @discardableResult
    public func recordClose(
        scope: CloseScope,
        id: UUID,
        title: String = "",
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> ClosedItem {
        let recorded = store.record(scope: scope, id: id, title: title, at: now)
        host.retain(recorded.item)
        if let replaced = recorded.replaced {
            host.discard(replaced)
        }
        refreshToast(at: now)
        return recorded.item
    }

    /// Restore the most recent unexpired close. Returns nil when there is
    /// nothing to undo, including after Command-Z in a text field was left to
    /// the field's own undo stack.
    @discardableResult
    public func undo(
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> ClosedItem? {
        _ = purgeExpired(at: now)
        guard let item = store.removeNextRestorable(at: now) else {
            refreshToast(at: now)
            return nil
        }
        host.restore(item)
        refreshToast(at: now)
        return item
    }

    /// Drop records past their deadline and terminate only those. Returns
    /// whether anything expired.
    @discardableResult
    public func expire(
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        let expired = purgeExpired(at: now)
        refreshToast(at: now)
        return !expired.isEmpty
    }

    /// Route Command-Z. A text field returns false so the responder chain
    /// keeps its normal undo; otherwise the closing list is restored.
    @discardableResult
    public func handleUndoCommand(
        firstResponder: NSResponder?,
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        switch UndoCommandRouter.route(for: firstResponder) {
        case .textField:
            return false
        case .workspace:
            return undo(at: now) != nil
        }
    }

    /// Recompute the toast text after time passed without a close or undo.
    public func refreshToast(
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let next = store.nextRestorable(at: now)
        let newToast = next.map { UndoToast(item: $0, at: now) }
        guard newToast != toast else { return }
        toast = newToast
        onChange?(newToast)
    }

    /// Discard everything, as when the daemon stops. Every retained program
    /// is terminated through the host.
    public func discardAll() {
        for item in store.removeAll() {
            host.discard(item)
        }
        refreshToast()
    }

    private func purgeExpired(at now: TimeInterval) -> [ClosedItem] {
        let expired = store.purgeExpired(at: now)
        for item in expired {
            host.discard(item)
        }
        return expired
    }
}
