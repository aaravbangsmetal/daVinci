import Foundation

/// In-flight drag state.
///
/// Recording a payload and hovering a target are inert. Only `commit` can
/// produce a `DragOperation`, and the caller applies that operation. This is
/// what makes a cancelled drag a no-op by construction: nothing outside this
/// value is touched until a drop is accepted.
public struct DragSession: Equatable, Sendable {
    public private(set) var payload: DragPayload?
    public private(set) var hoveredTarget: PaneDropTarget?

    public init() {}

    public var isDragging: Bool { payload != nil }

    /// Start a drag. Any prior hover is cleared so a stale target can never
    /// be committed by a later drop.
    public mutating func begin(_ payload: DragPayload) {
        self.payload = payload
        hoveredTarget = nil
    }

    /// The pointer entered or moved within a target. Inert until commit.
    public mutating func hover(_ target: PaneDropTarget) {
        guard payload != nil else { return }
        hoveredTarget = target
    }

    /// The pointer left the last target. Inert.
    public mutating func leaveTarget() {
        hoveredTarget = nil
    }

    /// Finish the drag. Returns an operation only when the drop is accepted
    /// and both a payload and a target exist. The session is cleared either
    /// way, so a rejected drop behaves like a cancel.
    public mutating func commit(accepted: Bool) -> DragOperation? {
        defer { reset() }
        guard accepted, let payload, let target = hoveredTarget else { return nil }
        switch payload {
        case .pane(let drag):
            return .movePane(drag, to: target)
        case .files(let urls):
            // Files go into the terminal identified by the split target; a
            // tab or window alone does not name a pane to paste into.
            guard case .split(let pane, _) = target,
                  let text = DroppedFiles.quotedText(for: urls)
            else { return nil }
            return .insertPaths(text, intoPane: pane)
        }
    }

    /// Abandon the drag without producing an operation.
    public mutating func cancel() {
        reset()
    }

    private mutating func reset() {
        payload = nil
        hoveredTarget = nil
    }
}
