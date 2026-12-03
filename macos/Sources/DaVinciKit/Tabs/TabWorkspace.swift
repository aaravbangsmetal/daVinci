import Foundation

/// A tab removed from the tree, with enough information for a later task to
/// restore its exact position. P10.2 does not undo closes; P10.4 will.
public struct ClosedTab: Equatable, Sendable {
    public let tab: Tab
    public let windowID: UUID
    public let index: Int
    public let wasSelected: Bool

    public init(tab: Tab, windowID: UUID, index: Int, wasSelected: Bool) {
        self.tab = tab
        self.windowID = windowID
        self.index = index
        self.wasSelected = wasSelected
    }
}

/// The app-side `window → [tab]` layer.
///
/// It never owns a pane or a PTY. Each tab carries an opaque `content`
/// handle supplied by the split/pane host, so tabs can be created, reordered
/// and moved between windows without the daemon being involved. Every method
/// validates its IDs and returns a result instead of trapping on stale input.
public struct TabWorkspace: Equatable, Sendable {
    public private(set) var windows: [TabWindow]

    public init(windows: [TabWindow] = []) {
        self.windows = windows.map {
            var window = $0
            window.normalizeSelection()
            return window
        }
    }

    // MARK: Lookup

    public func windowIndex(_ id: UUID) -> Int? {
        windows.firstIndex { $0.id == id }
    }

    public func window(_ id: UUID) -> TabWindow? {
        windowIndex(id).map { windows[$0] }
    }

    public func tab(_ id: TabID) -> Tab? {
        guard let location = location(of: id) else { return nil }
        return windows[location.window].tabs[location.tab]
    }

    public func window(containing id: TabID) -> TabWindow? {
        guard let location = location(of: id) else { return nil }
        return windows[location.window]
    }

    public func tabStripItems(in windowID: UUID) -> [TabStripItem] {
        guard let window = window(windowID) else { return [] }
        return window.tabs.map(\.stripItem)
    }

    private func location(of id: TabID) -> (window: Int, tab: Int)? {
        for (windowIndex, window) in windows.enumerated() {
            if let tabIndex = window.index(of: id) {
                return (windowIndex, tabIndex)
            }
        }
        return nil
    }

    // MARK: Windows

    /// Add an empty window. An existing ID is returned unchanged, so a
    /// retried action cannot create a duplicate window.
    @discardableResult
    public mutating func addWindow(_ id: UUID = UUID()) -> UUID {
        if windowIndex(id) == nil {
            windows.append(TabWindow(id: id))
        }
        return id
    }

    /// Remove a window and return the tabs it held. The caller is responsible
    /// for closing whatever those tabs were running.
    @discardableResult
    public mutating func removeWindow(_ id: UUID) -> [Tab]? {
        guard let index = windowIndex(id) else { return nil }
        return windows.remove(at: index).tabs
    }

    // MARK: Tabs

    /// Create a tab from a host-owned content handle. `at` is the final index;
    /// nil appends. A newly selected tab clears its own marks.
    @discardableResult
    public mutating func newTab(
        in windowID: UUID,
        content: UUID,
        title: TabTitle = TabTitle(),
        select: Bool = true,
        at index: Int? = nil
    ) -> TabID? {
        guard let windowIndex = windowIndex(windowID) else { return nil }
        let tab = Tab(content: content, title: title)
        let insertion = min(max(0, index ?? windows[windowIndex].tabs.count),
                            windows[windowIndex].tabs.count)
        windows[windowIndex].tabs.insert(tab, at: insertion)
        if select || windows[windowIndex].selectedTabID == nil {
            windows[windowIndex].selectedTabID = tab.id
        }
        windows[windowIndex].normalizeSelection()
        return tab.id
    }

    /// Close a tab. Closing the last tab in a window removes the window.
    @discardableResult
    public mutating func closeTab(_ id: TabID) -> ClosedTab? {
        guard let location = location(of: id) else { return nil }
        let window = windows[location.window]
        let wasSelected = window.selectedTabID == id
        let removed = windows[location.window].tabs.remove(at: location.tab)

        if windows[location.window].tabs.isEmpty {
            windows.remove(at: location.window)
        } else {
            if wasSelected {
                let next = min(location.tab, windows[location.window].tabs.count - 1)
                windows[location.window].selectedTabID =
                    windows[location.window].tabs[next].id
            }
            windows[location.window].normalizeSelection()
        }

        return ClosedTab(
            tab: removed,
            windowID: window.id,
            index: location.tab,
            wasSelected: wasSelected
        )
    }

    @discardableResult
    public mutating func selectTab(_ id: TabID) -> Bool {
        guard let location = location(of: id) else { return false }
        windows[location.window].selectedTabID = id
        windows[location.window].tabs[location.tab].hasUnseenOutput = false
        windows[location.window].tabs[location.tab].hasBell = false
        return true
    }

    @discardableResult
    public mutating func selectTab(in windowID: UUID, at index: Int) -> Bool {
        guard let window = window(windowID), window.tabs.indices.contains(index) else {
            return false
        }
        return selectTab(window.tabs[index].id)
    }

    @discardableResult
    public mutating func selectNextTab(in windowID: UUID, wrapping: Bool = true) -> Bool {
        stepSelection(in: windowID, by: 1, wrapping: wrapping)
    }

    @discardableResult
    public mutating func selectPreviousTab(in windowID: UUID, wrapping: Bool = true) -> Bool {
        stepSelection(in: windowID, by: -1, wrapping: wrapping)
    }

    @discardableResult
    public mutating func selectFirstTab(in windowID: UUID) -> Bool {
        selectTab(in: windowID, at: 0)
    }

    @discardableResult
    public mutating func selectLastTab(in windowID: UUID) -> Bool {
        guard let window = window(windowID), !window.tabs.isEmpty else { return false }
        return selectTab(in: windowID, at: window.tabs.count - 1)
    }

    private mutating func stepSelection(
        in windowID: UUID,
        by delta: Int,
        wrapping: Bool
    ) -> Bool {
        guard let index = windowIndex(windowID), !windows[index].tabs.isEmpty else {
            return false
        }
        let count = windows[index].tabs.count
        let current = windows[index].selectedIndex ?? (delta > 0 ? -1 : count)
        var next = current + delta
        if next >= count {
            guard wrapping else { return false }
            next = 0
        } else if next < 0 {
            guard wrapping else { return false }
            next = count - 1
        }
        return selectTab(in: windowID, at: next)
    }

    /// Reorder a tab within its window. `index` is the final position.
    @discardableResult
    public mutating func moveTab(
        _ id: TabID,
        toIndex index: Int,
        in windowID: UUID
    ) -> Bool {
        guard let location = location(of: id), location.window == windowIndex(windowID) else {
            return false
        }
        var tabs = windows[location.window].tabs
        let tab = tabs.remove(at: location.tab)
        let destination = min(max(0, index), tabs.count)
        tabs.insert(tab, at: destination)
        windows[location.window].tabs = tabs
        windows[location.window].normalizeSelection()
        return true
    }

    /// Move a tab to another window. The moved tab becomes selected there;
    /// the source window selects its neighbour or disappears when emptied.
    @discardableResult
    public mutating func moveTab(
        _ id: TabID,
        to windowID: UUID,
        at index: Int
    ) -> Bool {
        guard let location = location(of: id),
              let sourceWindowID = windows[safe: location.window]?.id
        else {
            return false
        }
        if sourceWindowID == windowID {
            return moveTab(id, toIndex: index, in: windowID)
        }
        guard windowIndex(windowID) != nil else { return false }

        let wasSelected = windows[location.window].selectedTabID == id
        let tab = windows[location.window].tabs.remove(at: location.tab)

        if windows[location.window].tabs.isEmpty {
            windows.remove(at: location.window)
        } else {
            if wasSelected {
                let next = min(location.tab, windows[location.window].tabs.count - 1)
                windows[location.window].selectedTabID =
                    windows[location.window].tabs[next].id
            }
            windows[location.window].normalizeSelection()
        }

        guard let destinationIndex = windowIndex(windowID) else {
            // The destination vanished while the source was mutating; put the
            // tab back so the action is not silently destructive.
            addWindow(sourceWindowID)
            if let restored = windowIndex(sourceWindowID) {
                windows[restored].tabs.insert(tab, at: min(location.tab, windows[restored].tabs.count))
                windows[restored].normalizeSelection()
            }
            return false
        }

        let insertion = min(max(0, index), windows[destinationIndex].tabs.count)
        windows[destinationIndex].tabs.insert(tab, at: insertion)
        windows[destinationIndex].selectedTabID = id
        windows[destinationIndex].normalizeSelection()
        return true
    }

    // MARK: Labels

    @discardableResult
    public mutating func renameTab(_ id: TabID, to name: String?) -> Bool {
        updateTab(id) { $0.title.rename(name) }
    }

    @discardableResult
    public mutating func setProgramTitle(_ id: TabID, _ title: String?) -> Bool {
        updateTab(id) { $0.title.setProgramTitle(title) }
    }

    @discardableResult
    public mutating func setDirectory(_ id: TabID, _ path: String?) -> Bool {
        updateTab(id) { $0.title.setDirectory(path) }
    }

    private mutating func updateTab(_ id: TabID, _ body: (inout Tab) -> Void) -> Bool {
        guard let location = location(of: id) else { return false }
        body(&windows[location.window].tabs[location.tab])
        windows[location.window].normalizeSelection()
        return true
    }

    // MARK: Activity

    /// Mark output that arrived while the tab was not selected. Output for the
    /// selected tab is already visible, so it leaves no mark.
    @discardableResult
    public mutating func noteOutput(_ id: TabID) -> Bool {
        guard let location = location(of: id) else { return false }
        guard windows[location.window].selectedTabID != id else { return false }
        windows[location.window].tabs[location.tab].hasUnseenOutput = true
        return true
    }

    /// A bell stays marked until the tab is selected or acknowledged, even if
    /// the bell arrived while the tab was active.
    @discardableResult
    public mutating func noteBell(_ id: TabID) -> Bool {
        guard let location = location(of: id) else { return false }
        windows[location.window].tabs[location.tab].hasBell = true
        return true
    }

    @discardableResult
    public mutating func acknowledgeBell(_ id: TabID) -> Bool {
        guard let location = location(of: id) else { return false }
        windows[location.window].tabs[location.tab].hasBell = false
        return true
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
