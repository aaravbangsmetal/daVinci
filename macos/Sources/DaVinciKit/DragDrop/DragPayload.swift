import Foundation

/// Placement of a dragged pane relative to a pane already in a split tree.
public enum SplitPlacement: String, Equatable, Sendable {
    case leading
    case trailing
    case above
    case below
    /// Drop onto the pane itself: the host decides whether that merges or
    /// replaces, and uses the pane to identify the destination.
    case center
}

/// Where a dragged pane can land.
///
/// The drag layer never holds the window/tab/split tree. These cases name a
/// location the workspace owns, and `PaneDragHost` resolves them.
public enum PaneDropTarget: Equatable, Sendable {
    case split(pane: UUID, placement: SplitPlacement)
    case tab(tab: UUID)
    case window(window: UUID)
    case newTab(window: UUID)
    case newWindow
}

/// A pane being dragged and where it came from. IDs are opaque to this layer;
/// the workspace maps its own pane identity onto them.
public struct PaneDrag: Equatable, Sendable {
    public let pane: UUID
    public let sourceTab: UUID
    public let sourceWindow: UUID

    public init(pane: UUID, sourceTab: UUID, sourceWindow: UUID) {
        self.pane = pane
        self.sourceTab = sourceTab
        self.sourceWindow = sourceWindow
    }
}

/// What an in-flight drag carries. A pane move between splits, tabs and
/// windows is one case; dropped files for a terminal are the other.
public enum DragPayload: Equatable, Sendable {
    case pane(PaneDrag)
    case files([URL])

    public var isPane: Bool {
        if case .pane = self { return true }
        return false
    }
}

/// What an accepted drop should do. The drag session produces this only on
/// commit, so a cancelled drag can never have changed anything.
public enum DragOperation: Equatable, Sendable {
    case movePane(PaneDrag, to: PaneDropTarget)
    case insertPaths(String, intoPane: UUID)
}
