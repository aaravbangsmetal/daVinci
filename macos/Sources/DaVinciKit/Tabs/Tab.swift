import Foundation

/// Stable tab identity. Never derived from position or process.
public struct TabID: Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

/// One tab in a window.
///
/// `content` is the host-owned split tree root or single pane. The tab model
/// never reads or mutates it; it only carries the handle so a tab can move
/// between windows without disturbing what is running inside.
public struct Tab: Identifiable, Equatable, Sendable {
    public let id: TabID
    public let content: UUID
    public var title: TabTitle
    public var hasUnseenOutput: Bool
    public var hasBell: Bool

    public init(
        id: TabID = TabID(),
        content: UUID,
        title: TabTitle = TabTitle(),
        hasUnseenOutput: Bool = false,
        hasBell: Bool = false
    ) {
        self.id = id
        self.content = content
        self.title = title
        self.hasUnseenOutput = hasUnseenOutput
        self.hasBell = hasBell
    }

    public var hasActivity: Bool { hasUnseenOutput || hasBell }

    /// A flat value the strip can draw without holding the live model.
    public var stripItem: TabStripItem {
        TabStripItem(
            id: id,
            title: title.display,
            hasUnseenOutput: hasUnseenOutput,
            hasBell: hasBell
        )
    }
}

/// A window's ordered tabs and the selected one.
public struct TabWindow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var tabs: [Tab]
    public var selectedTabID: TabID?

    public init(id: UUID = UUID(), tabs: [Tab] = [], selectedTabID: TabID? = nil) {
        self.id = id
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        normalizeSelection()
    }

    public var selectedIndex: Int? {
        guard let selectedTabID else { return nil }
        return tabs.firstIndex { $0.id == selectedTabID }
    }

    public var selectedTab: Tab? {
        selectedIndex.map { tabs[$0] }
    }

    public func index(of id: TabID) -> Int? {
        tabs.firstIndex { $0.id == id }
    }

    /// Keep the selection pointing at a real tab. An empty window has none.
    /// Marks are cleared only by an actual selection, so renaming or moving a
    /// background tab cannot erase another tab's activity.
    public mutating func normalizeSelection() {
        if let selectedTabID, index(of: selectedTabID) != nil {
            return
        }
        selectedTabID = tabs.first?.id
    }
}
