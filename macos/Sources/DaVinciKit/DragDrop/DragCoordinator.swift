import Foundation

/// The workspace seam for drag and drop.
///
/// The split tree, tabs and windows own all mutation. A host answers
/// acceptance questions without changing anything, and only applies work from
/// `movePane` or `insertPaths`, which the coordinator calls after an accepted
/// drop.
@MainActor
public protocol PaneDragHost: AnyObject {
    /// Whether `drag` can move to `target`. Must not mutate.
    func canMovePane(_ drag: PaneDrag, to target: PaneDropTarget) -> Bool

    /// Apply a pane move after an accepted drop.
    func movePane(_ drag: PaneDrag, to target: PaneDropTarget)

    /// Whether dropped files can be inserted, as text, into `pane`.
    func canInsertPaths(into pane: UUID) -> Bool

    /// Insert already shell-quoted text into `pane`. The host routes it
    /// through the pane's paste path; the daemon supplies bracketed paste.
    func insertPaths(_ text: String, into pane: UUID)
}

/// Bridges an AppKit drag to a `DragSession` and a `PaneDragHost`.
///
/// A drag only records intent. `drop` is the single call that may mutate the
/// workspace, so a cancelled or rejected drag is guaranteed to change nothing.
@MainActor
public final class DragCoordinator {
    public private(set) var session = DragSession()
    private let host: any PaneDragHost

    public init(host: any PaneDragHost) {
        self.host = host
    }

    public var isDragging: Bool { session.isDragging }
    public var payload: DragPayload? { session.payload }
    public var hoveredTarget: PaneDropTarget? { session.hoveredTarget }

    /// Begin a drag. A file payload with no local files is refused.
    @discardableResult
    public func begin(_ payload: DragPayload) -> Bool {
        if case .files(let urls) = payload {
            guard DroppedFiles.quotedText(for: urls) != nil else { return false }
        }
        session.begin(payload)
        return true
    }

    /// The pointer entered or moved within `target`. Returns whether the host
    /// would accept a drop there. Records the hover either way so a later
    /// accepted drop knows the target; records nothing that mutates.
    @discardableResult
    public func hover(_ target: PaneDropTarget) -> Bool {
        guard let payload = session.payload else { return false }
        session.hover(target)
        switch payload {
        case .pane(let drag):
            return host.canMovePane(drag, to: target)
        case .files:
            guard case .split(let pane, _) = target else { return false }
            return host.canInsertPaths(into: pane)
        }
    }

    /// The pointer left the current target. Inert.
    public func leaveTarget() {
        session.leaveTarget()
    }

    /// Finish the drag at `target`, or at the last hovered target when nil.
    /// This is the only method that mutates the workspace.
    @discardableResult
    public func drop(on target: PaneDropTarget? = nil) -> Bool {
        guard let payload = session.payload else { return false }
        if let target { session.hover(target) }
        guard let target = session.hoveredTarget else {
            session.cancel()
            return false
        }

        let accepted: Bool
        switch payload {
        case .pane(let drag):
            accepted = host.canMovePane(drag, to: target)
        case .files:
            if case .split(let pane, _) = target {
                accepted = host.canInsertPaths(into: pane)
            } else {
                accepted = false
            }
        }

        guard let operation = session.commit(accepted: accepted) else { return false }
        switch operation {
        case .movePane(let drag, let target):
            host.movePane(drag, to: target)
        case .insertPaths(let text, let pane):
            host.insertPaths(text, into: pane)
        }
        return true
    }

    /// Abandon the drag without touching the workspace.
    public func cancel() {
        session.cancel()
    }
}
