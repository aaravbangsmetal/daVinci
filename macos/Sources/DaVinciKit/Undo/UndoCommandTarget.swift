import AppKit

/// App-level target for the Edit menu's Undo item.
///
/// The workspace installs this as the `undo:` target once its windows and
/// panes exist. Text fields and editors are left to their own undo stack;
/// everything else reaches the closing list.
@MainActor
public final class UndoCommandTarget: NSObject, NSMenuItemValidation {
    public weak var coordinator: UndoCloseCoordinator?

    public init(coordinator: UndoCloseCoordinator? = nil) {
        self.coordinator = coordinator
        super.init()
    }

    /// Route one undo without going through the application. Returns whether
    /// workspace undo ran; false means the caller should forward text undo.
    @discardableResult
    public func performUndo(
        firstResponder: NSResponder?,
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard let coordinator else { return false }
        if UndoCommandRouter.keepsTextUndo(firstResponder) { return false }
        return coordinator.undo(at: now) != nil
    }

    @objc public func undo(_ sender: Any?) {
        let responder = NSApp.keyWindow?.firstResponder
        if performUndo(firstResponder: responder) { return }
        // A focused text field or editor keeps normal undo. Sending the action
        // to the responder chain reaches it without re-entering this target.
        NSApp.sendAction(#selector(UndoCommandTarget.undo(_:)), to: nil, from: sender)
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(UndoCommandTarget.undo(_:)) else { return true }
        let responder = NSApp.keyWindow?.firstResponder
        if UndoCommandRouter.keepsTextUndo(responder) { return true }
        return (coordinator?.pendingCount ?? 0) > 0
    }
}
