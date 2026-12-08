import AppKit
@testable import DaVinciKit
import Foundation

@MainActor
enum UndoChecks {
    static func run(_ check: (String, Bool) -> Void) {
        sanitizeChecks(check)
        storeChecks(check)
        toastChecks(check)
        routerChecks(check)
        targetChecks(check)
        coordinatorChecks(check)
        runningBuildChecks(check)
        toastViewChecks(check)
    }

    private static let pane = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let otherPane = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let tab = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    private static let window = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!

    private static func sanitizeChecks(_ check: (String, Bool) -> Void) {
        check(
            "undo: control characters become one space",
            ClosedItem.sanitizedTitle("build\u{7}\tnow\n") == "build now"
        )
        check("undo: whitespace is collapsed", ClosedItem.sanitizedTitle("  a   b  ") == "a b")
        check("undo: empty title stays empty", ClosedItem.sanitizedTitle("") == "")
        let long = String(repeating: "x", count: 200)
        check("undo: title is bounded", ClosedItem.sanitizedTitle(long).count == 80)
    }

    private static func storeChecks(_ check: (String, Bool) -> Void) {
        var store = UndoCloseStore()
        let first = store.record(scope: .pane, id: pane, at: 0)
        check("undo: first record keeps the item", first.item.id == pane)
        check("undo: first record replaces nothing", first.replaced == nil)
        check("undo: one pending record", store.count == 1)

        let second = store.record(scope: .pane, id: otherPane, at: 1)
        check("undo: same scope replaces the older record", second.replaced?.id == pane)
        check("undo: replacement keeps one slot", store.count == 1)
        check("undo: next restorable is the replacement", store.nextRestorable(at: 2)?.id == otherPane)

        var other = UndoCloseStore()
        _ = other.record(scope: .pane, id: pane, at: 0)
        _ = other.record(scope: .tab, id: tab, at: 0)
        _ = other.record(scope: .window, id: window, at: 0)
        check("undo: each scope has a slot", other.count == 3)
        check("undo: newest close is restored first", other.nextRestorable(at: 1)?.id == window)
        check("undo: removal returns the newest", other.removeNextRestorable(at: 1)?.id == window)
        check("undo: tab follows", other.nextRestorable(at: 1)?.id == tab)
        check("undo: pane follows tab", other.removeNextRestorable(at: 1)?.id == tab)
        check("undo: last record remains", other.removeNextRestorable(at: 1)?.id == pane)
        check("undo: an empty store restores nothing", other.removeNextRestorable(at: 1) == nil)
    }

    private static func toastChecks(_ check: (String, Bool) -> Void) {
        var store = UndoCloseStore()
        _ = store.record(scope: .pane, id: pane, title: "build", at: 0)
        let item = store.nextRestorable(at: 0)!
        let fresh = UndoToast(item: item, at: 0)
        check("undo: toast names the close", fresh.message == "Pane closed: build")
        check("undo: toast starts at the full grace", fresh.remainingSeconds == 30)
        check("undo: toast shows time left", fresh.detail == "30s to undo")
        check("undo: toast reads for VoiceOver", fresh.accessibilityLabel.contains("Command-Z"))

        let half = UndoToast(item: item, at: 20.2)
        check("undo: partial seconds round up", half.remainingSeconds == 10)
        check("undo: every second is shown", half.detail == "10s to undo")

        let untitled = ClosedItem(id: pane, scope: .tab, sequence: 1, closedAt: 0)
        check(
            "undo: untitled close still reads",
            UndoToast(item: untitled, at: 0).message == "Tab closed"
        )

        var expiring = UndoCloseStore()
        _ = expiring.record(scope: .pane, id: pane, at: 0)
        check("undo: nothing expires early", expiring.purgeExpired(at: 29.999).isEmpty)
        check("undo: the deadline expires the record", expiring.purgeExpired(at: 30).count == 1)
        check("undo: an expired record is gone", expiring.nextRestorable(at: 30) == nil)
    }

    private static func routerChecks(_ check: (String, Bool) -> Void) {
        let terminal = NSView()
        let field = NSTextField(labelWithString: "name")
        let editor = NSTextView()
        check("undo: nil responder uses workspace undo", UndoCommandRouter.route(for: nil) == .workspace)
        check("undo: a plain view uses workspace undo", UndoCommandRouter.route(for: terminal) == .workspace)
        check("undo: a text field keeps text undo", UndoCommandRouter.route(for: field) == .textField)
        check("undo: a text editor keeps text undo", UndoCommandRouter.route(for: editor) == .textField)
        check("undo: text undo predicate matches", UndoCommandRouter.keepsTextUndo(editor))
    }

    private static func targetChecks(_ check: (String, Bool) -> Void) {
        let host = FakeHost()
        let coordinator = UndoCloseCoordinator(host: host)
        let target = UndoCommandTarget(coordinator: coordinator)
        _ = coordinator.recordClose(scope: .pane, id: pane, at: 0)

        check(
            "undo: menu target leaves text undo alone",
            !target.performUndo(firstResponder: NSTextView(), at: 1)
        )
        check("undo: menu target keeps the record for text", coordinator.pendingCount == 1)
        check(
            "undo: menu target restores for a terminal",
            target.performUndo(firstResponder: NSView(), at: 1)
        )
        check("undo: menu target restored the pane", host.restored == [pane])
        check(
            "undo: target without a coordinator does nothing",
            !UndoCommandTarget().performUndo(firstResponder: NSView(), at: 1)
        )
    }

    private static func coordinatorChecks(_ check: (String, Bool) -> Void) {
        let host = FakeHost()
        let coordinator = UndoCloseCoordinator(host: host)
        _ = coordinator.recordClose(scope: .pane, id: pane, title: "shell", at: 0)
        check("undo: record retains content", host.retained.contains(pane))
        check("undo: record shows a toast", coordinator.toast?.remainingSeconds == 30)

        let editor = NSTextView()
        check(
            "undo: text field does not consume workspace undo",
            !coordinator.handleUndoCommand(firstResponder: editor, at: 1)
        )
        check("undo: record survives text undo", coordinator.pendingCount == 1)
        check("undo: text undo restores nothing", host.restored.isEmpty)

        check(
            "undo: terminal Command-Z restores",
            coordinator.handleUndoCommand(firstResponder: NSView(), at: 1)
        )
        check("undo: the same pane is restored", host.restored == [pane])
        check("undo: no content was terminated", host.terminated.isEmpty)
        check("undo: toast hides after undo", coordinator.toast == nil)

        _ = coordinator.recordClose(scope: .pane, id: pane, at: 2)
        _ = coordinator.recordClose(scope: .pane, id: otherPane, at: 3)
        check("undo: replacement terminates only the replaced content", host.terminated == [pane])
        check("undo: replacement stays retained", host.retained.contains(otherPane))

        check("undo: expiry reports a change", coordinator.expire(at: 33))
        check("undo: expiry terminates the retained content", host.terminated.contains(otherPane))
        check("undo: expiry clears the toast", coordinator.toast == nil)
        check("undo: expiry leaves nothing to undo", coordinator.undo(at: 34) == nil)
    }

    /// The task's acceptance case: a running build survives close and undo.
    private static func runningBuildChecks(_ check: (String, Bool) -> Void) {
        let host = FakeHost()
        let coordinator = UndoCloseCoordinator(host: host)
        host.startBuild(pane)

        _ = coordinator.recordClose(scope: .pane, id: pane, title: "build", at: 100)
        check("undo: closing a build keeps it running", host.runningBuilds.contains(pane))
        check("undo: closing a build terminates nothing", host.terminated.isEmpty)

        let restored = coordinator.undo(at: 129.9)
        check("undo: the build pane is restored", restored?.id == pane)
        check("undo: the build kept running through undo", host.runningBuilds.contains(pane))
        check("undo: undo never terminates the build", host.terminated.isEmpty)
        check("undo: the build was restored exactly once", host.restored == [pane])
    }

    private static func toastViewChecks(_ check: (String, Bool) -> Void) {
        let view = UndoToastView()
        check("undo: toast view starts hidden", view.isHidden)
        check(
            "undo: toast uses the system glass",
            DesignRenderChecks.glassProblems(
                in: view,
                content: view.glassContentView,
                radius: DesignTokens.Radius.overlay
            ).isEmpty
        )
        check(
            "undo: toast draws no hand-made border",
            DesignRenderChecks.borderProblems(in: view).isEmpty
        )

        let item = ClosedItem(id: pane, scope: .pane, title: "build", sequence: 1, closedAt: 0)
        view.apply(UndoToast(item: item, at: 5))
        check("undo: toast view shows the message", view.messageLabel.stringValue == "Pane closed: build")
        check("undo: toast view shows time left", view.detailLabel.stringValue == "25s to undo")
        check("undo: toast view is accessible", view.accessibilityLabel() == "Pane closed: build")

        view.apply(nil)
        check("undo: toast view hides with no record", view.isHidden)
    }
}

@MainActor
private final class FakeHost: UndoCloseHost {
    private(set) var retained: Set<UUID> = []
    private(set) var restored: [UUID] = []
    private(set) var terminated: [UUID] = []
    private(set) var runningBuilds: Set<UUID> = []

    func startBuild(_ id: UUID) {
        runningBuilds.insert(id)
    }

    func retain(_ item: ClosedItem) {
        retained.insert(item.id)
    }

    func restore(_ item: ClosedItem) {
        restored.append(item.id)
    }

    func discard(_ item: ClosedItem) {
        terminated.append(item.id)
        retained.remove(item.id)
        runningBuilds.remove(item.id)
    }
}
