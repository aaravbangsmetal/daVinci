import Foundation

/// Opaque app-side identity. The daemon's model owns the real IDs; this layer
/// only needs stable keys while a window, tab or pane is on screen.
public struct WindowID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

public struct PaneID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

public enum PaneKind: Equatable, Sendable {
    case terminal
    case browser
}

public struct PaneState: Equatable, Sendable {
    public let id: PaneID
    public var title: String
    public var kind: PaneKind

    public init(id: PaneID, title: String, kind: PaneKind = .terminal) {
        self.id = id
        self.title = title
        self.kind = kind
    }
}

public struct TabState: Equatable, Sendable {
    public let id: TabID
    public var title: String
    public var panes: [PaneID]

    public init(id: TabID, title: String, panes: [PaneID] = []) {
        self.id = id
        self.title = title
        self.panes = panes
    }
}

/// Why a window is not on the active stage. A hidden window was put away by
/// the user; an off-stage window was moved there by Stage Manager. Neither
/// ends or pauses a program.
public enum WindowVisibility: Equatable, Sendable {
    case visible
    case hidden
    case offStage

    public var isRunningPrograms: Bool { true }
}

public struct WindowState: Equatable, Sendable {
    public let id: WindowID
    public var title: String
    public var tabIDs: [TabID]
    public var selectedTabID: TabID?
    public var visibility: WindowVisibility
    public var isFullScreen: Bool

    public init(
        id: WindowID,
        title: String,
        tabIDs: [TabID] = [],
        selectedTabID: TabID? = nil,
        visibility: WindowVisibility = .visible,
        isFullScreen: Bool = false
    ) {
        self.id = id
        self.title = title
        self.tabIDs = tabIDs
        self.selectedTabID = selectedTabID
        self.visibility = visibility
        self.isFullScreen = isFullScreen
    }
}

/// One row in the Window menu's hidden list.
public struct HiddenWindowEntry: Equatable, Sendable {
    public let id: WindowID
    public let title: String
    public let isFullScreen: Bool

    public init(id: WindowID, title: String, isFullScreen: Bool) {
        self.id = id
        self.title = title
        self.isFullScreen = isFullScreen
    }
}

/// What a mutation did. Only `paneHandedToClosing` can lead to a program
/// ending, and only an explicit `closeWindow` produces it. Hiding, showing,
/// moving, full screen and Stage Manager changes never release a program.
public enum WindowSceneChange: Equatable, Sendable {
    case windowCreated(WindowID)
    case windowClosed(WindowID)
    case windowHidden(WindowID)
    case windowShown(WindowID)
    case windowStageChanged(WindowID, WindowVisibility)
    case windowFullScreenChanged(WindowID, Bool)
    case tabAttached(TabID, WindowID)
    case tabDetached(TabID, WindowID)
    case tabClosed(TabID)
    case paneMoved(PaneID, from: TabID, to: TabID)
    /// The pane is handed to the daemon's closing list (P4.3). The program
    /// keeps running for the undo grace period; this layer never terminates it.
    case paneHandedToClosing(PaneID)
}

public enum WindowSceneError: Error, Equatable, Sendable {
    case unknownWindow(WindowID)
    case unknownTab(TabID)
    case unknownPane(PaneID)
    case tabNotInWindow(TabID, WindowID)
    case tabWouldStrand(TabID)
    case duplicateID(String)
}

/// The app-side shape of windows, tabs and panes.
///
/// A tab may be shown by more than one window: tabs live once in `tabs`, and
/// each window keeps its own ordered `tabIDs`. A pane belongs to exactly one
/// tab, so moving a pane changes its tab without touching the program behind
/// it. Programs end only through `closeWindow`, and even then the pane is
/// handed to the daemon's undo-close list rather than killed here.
public struct WindowScene: Equatable, Sendable {
    public private(set) var windows: [WindowID: WindowState]
    public private(set) var tabs: [TabID: TabState]
    public private(set) var panes: [PaneID: PaneState]
    /// Menu order is stable and independent of dictionary iteration.
    public private(set) var menuOrder: [WindowID]

    public init() {
        windows = [:]
        tabs = [:]
        panes = [:]
        menuOrder = []
    }

    /// Adopt the P10.2 tab model. A tab is identified by its opaque content
    /// handle, so two `TabWorkspace` tabs with the same content become one
    /// shared tab shown by both windows. That is how the same running session
    /// appears in two windows without being duplicated.
    public init(workspace: TabWorkspace, titles: [UUID: String] = [:]) {
        self.init()
        var contentTabs: [UUID: TabID] = [:]

        for window in workspace.windows {
            let windowID = WindowID(window.id)
            var tabIDs: [TabID] = []

            for tab in window.tabs {
                let tabID = contentTabs[tab.content] ?? tab.id
                contentTabs[tab.content] = tabID
                if tabs[tabID] == nil {
                    let paneID = PaneID(tab.content)
                    panes[paneID] = PaneState(id: paneID, title: tab.title.display)
                    tabs[tabID] = TabState(
                        id: tabID,
                        title: tab.title.display,
                        panes: [paneID]
                    )
                }
                if !tabIDs.contains(tabID) { tabIDs.append(tabID) }
            }

            let selected = window.selectedTab.flatMap { contentTabs[$0.content] }
                ?? tabIDs.first
            windows[windowID] = WindowState(
                id: windowID,
                title: titles[window.id]
                    ?? selected.flatMap { tabs[$0]?.title }
                    ?? "Window",
                tabIDs: tabIDs,
                selectedTabID: selected
            )
            menuOrder.append(windowID)
        }
    }

    /// Project the scene back onto the P10.2 tab model. A shared tab is
    /// written once per window that shows it, each with its own `TabID` and
    /// the same content handle, which is what the strip expects.
    public func tabWorkspace() -> TabWorkspace {
        var workspace = TabWorkspace()
        for windowID in menuOrder {
            guard let state = windows[windowID] else { continue }
            workspace.addWindow(windowID.rawValue)
            for tabID in state.tabIDs {
                guard let tab = tabs[tabID], let content = tab.panes.first else { continue }
                _ = workspace.newTab(
                    in: windowID.rawValue,
                    content: content.rawValue,
                    title: TabTitle(explicitName: tab.title),
                    select: state.selectedTabID == tabID
                )
            }
        }
        return workspace
    }

    // MARK: - Building

    @discardableResult
    public mutating func createWindow(title: String) -> WindowID {
        let id = WindowID()
        windows[id] = WindowState(id: id, title: title)
        menuOrder.append(id)
        return id
    }

    @discardableResult
    public mutating func createTab(in window: WindowID, title: String) throws -> TabID {
        guard var state = windows[window] else { throw WindowSceneError.unknownWindow(window) }
        let id = TabID()
        tabs[id] = TabState(id: id, title: title)
        state.tabIDs.append(id)
        state.selectedTabID = id
        windows[window] = state
        return id
    }

    @discardableResult
    public mutating func addPane(
        to tab: TabID,
        title: String,
        kind: PaneKind = .terminal
    ) throws -> PaneID {
        guard var state = tabs[tab] else { throw WindowSceneError.unknownTab(tab) }
        let id = PaneID()
        panes[id] = PaneState(id: id, title: title, kind: kind)
        state.panes.append(id)
        tabs[tab] = state
        return id
    }

    /// Build a tab and its first pane in one call so no empty tab is exposed.
    @discardableResult
    public mutating func createTabWithPane(
        in window: WindowID,
        tabTitle: String,
        paneTitle: String,
        kind: PaneKind = .terminal
    ) throws -> (tab: TabID, pane: PaneID) {
        let tab = try createTab(in: window, title: tabTitle)
        let pane = try addPane(to: tab, title: paneTitle, kind: kind)
        return (tab, pane)
    }

    // MARK: - Visibility

    /// The red button. The window leaves the screen and enters the Window
    /// menu; its tabs, panes and programs are untouched.
    @discardableResult
    public mutating func hideWindow(_ id: WindowID) throws -> [WindowSceneChange] {
        guard var state = windows[id] else { throw WindowSceneError.unknownWindow(id) }
        guard state.visibility != .hidden else { return [] }
        state.visibility = .hidden
        windows[id] = state
        return [.windowHidden(id)]
    }

    @discardableResult
    public mutating func showWindow(_ id: WindowID) throws -> [WindowSceneChange] {
        guard var state = windows[id] else { throw WindowSceneError.unknownWindow(id) }
        guard state.visibility != .visible else { return [] }
        state.visibility = .visible
        windows[id] = state
        return [.windowShown(id)]
    }

    /// Stage Manager can move a window off the active stage or bring it back.
    /// A user-hidden window stays hidden: the red button wins over the stage.
    @discardableResult
    public mutating func setOffStage(
        _ offStage: Bool,
        for id: WindowID
    ) throws -> [WindowSceneChange] {
        guard var state = windows[id] else { throw WindowSceneError.unknownWindow(id) }
        let next: WindowVisibility
        if state.visibility == .hidden {
            next = .hidden
        } else {
            next = offStage ? .offStage : .visible
        }
        guard next != state.visibility else { return [] }
        state.visibility = next
        windows[id] = state
        return [.windowStageChanged(id, next)]
    }

    @discardableResult
    public mutating func setFullScreen(
        _ fullScreen: Bool,
        for id: WindowID
    ) throws -> [WindowSceneChange] {
        guard var state = windows[id] else { throw WindowSceneError.unknownWindow(id) }
        guard state.isFullScreen != fullScreen else { return [] }
        state.isFullScreen = fullScreen
        windows[id] = state
        return [.windowFullScreenChanged(id, fullScreen)]
    }

    public var hiddenWindows: [HiddenWindowEntry] {
        menuOrder.compactMap { id in
            guard let state = windows[id], state.visibility == .hidden else { return nil }
            return HiddenWindowEntry(
                id: id,
                title: state.title,
                isFullScreen: state.isFullScreen
            )
        }
    }

    public var offStageWindows: [WindowID] {
        menuOrder.filter { windows[$0]?.visibility == .offStage }
    }

    // MARK: - Sharing and moving

    /// Show an existing tab in another window. Both windows keep their own
    /// tab order and selection, and closing either view leaves the other.
    @discardableResult
    public mutating func attachTab(
        _ tab: TabID,
        to window: WindowID
    ) throws -> [WindowSceneChange] {
        guard tabs[tab] != nil else { throw WindowSceneError.unknownTab(tab) }
        guard var state = windows[window] else { throw WindowSceneError.unknownWindow(window) }
        guard !state.tabIDs.contains(tab) else { return [] }
        state.tabIDs.append(tab)
        if state.selectedTabID == nil { state.selectedTabID = tab }
        windows[window] = state
        return [.tabAttached(tab, window)]
    }

    /// Remove one window's view of a tab. The last view cannot be detached
    /// this way: that would leave a live program with no window, so close the
    /// window explicitly instead.
    @discardableResult
    public mutating func detachTab(
        _ tab: TabID,
        from window: WindowID
    ) throws -> [WindowSceneChange] {
        guard tabs[tab] != nil else { throw WindowSceneError.unknownTab(tab) }
        guard var state = windows[window] else { throw WindowSceneError.unknownWindow(window) }
        guard state.tabIDs.contains(tab) else {
            throw WindowSceneError.tabNotInWindow(tab, window)
        }
        guard windows.values.contains(where: { $0.id != window && $0.tabIDs.contains(tab) }) else {
            throw WindowSceneError.tabWouldStrand(tab)
        }

        state.tabIDs.removeAll { $0 == tab }
        if state.selectedTabID == tab {
            state.selectedTabID = state.tabIDs.first
        }
        windows[window] = state
        return [.tabDetached(tab, window)]
    }

    /// Move a pane to another tab. The pane keeps its identity, so the program
    /// behind it keeps running. An emptied source tab leaves every window.
    @discardableResult
    public mutating func movePane(
        _ pane: PaneID,
        toTab destination: TabID
    ) throws -> [WindowSceneChange] {
        guard panes[pane] != nil else { throw WindowSceneError.unknownPane(pane) }
        guard tabs[destination] != nil else { throw WindowSceneError.unknownTab(destination) }
        guard let source = tabs.first(where: { $0.value.panes.contains(pane) })?.key else {
            throw WindowSceneError.unknownPane(pane)
        }
        guard source != destination else { return [] }

        var changes: [WindowSceneChange] = []
        tabs[source]?.panes.removeAll { $0 == pane }
        tabs[destination]?.panes.append(pane)
        changes.append(.paneMoved(pane, from: source, to: destination))

        var emptiedWindows: [WindowID] = []
        if tabs[source]?.panes.isEmpty == true {
            for windowID in menuOrder {
                guard var state = windows[windowID], state.tabIDs.contains(source) else {
                    continue
                }
                state.tabIDs.removeAll { $0 == source }
                if state.selectedTabID == source {
                    state.selectedTabID = state.tabIDs.first
                }
                windows[windowID] = state
                changes.append(.tabDetached(source, windowID))
                if state.tabIDs.isEmpty { emptiedWindows.append(windowID) }
            }
            tabs.removeValue(forKey: source)
            changes.append(.tabClosed(source))
        }

        for windowID in menuOrder where windows[windowID]?.tabIDs.contains(destination) == true {
            guard var state = windows[windowID] else { continue }
            state.selectedTabID = destination
            windows[windowID] = state
        }

        for windowID in emptiedWindows {
            windows.removeValue(forKey: windowID)
            menuOrder.removeAll { $0 == windowID }
            changes.append(.windowClosed(windowID))
        }
        return changes
    }

    /// Move a pane into a window's selected tab, creating a tab when the
    /// window is empty. The pane's program is never restarted.
    @discardableResult
    public mutating func movePane(
        _ pane: PaneID,
        toWindow window: WindowID
    ) throws -> [WindowSceneChange] {
        guard let state = windows[window] else { throw WindowSceneError.unknownWindow(window) }
        let destination: TabID
        if let selected = state.selectedTabID {
            destination = selected
        } else if let first = state.tabIDs.first {
            destination = first
        } else {
            destination = try createTab(in: window, title: "Terminal")
        }
        return try movePane(pane, toTab: destination)
    }

    /// Explicitly close a window. Tabs still shown by another window stay
    /// alive; the last view's panes are handed to the daemon's closing list so
    /// undo can restore them, still running.
    @discardableResult
    public mutating func closeWindow(_ id: WindowID) throws -> [WindowSceneChange] {
        guard let state = windows[id] else { throw WindowSceneError.unknownWindow(id) }
        var changes: [WindowSceneChange] = []
        let tabIDs = state.tabIDs

        windows.removeValue(forKey: id)
        menuOrder.removeAll { $0 == id }

        for tab in tabIDs {
            let stillShown = windows.values.contains { $0.tabIDs.contains(tab) }
            if stillShown {
                changes.append(.tabDetached(tab, id))
                continue
            }
            guard let tabState = tabs[tab] else {
                changes.append(.tabDetached(tab, id))
                continue
            }
            for pane in tabState.panes {
                panes.removeValue(forKey: pane)
                changes.append(.paneHandedToClosing(pane))
            }
            tabs.removeValue(forKey: tab)
            changes.append(.tabDetached(tab, id))
            changes.append(.tabClosed(tab))
        }

        changes.append(.windowClosed(id))
        return changes
    }

    // MARK: - Queries

    public func window(_ id: WindowID) -> WindowState? { windows[id] }
    public func tab(_ id: TabID) -> TabState? { tabs[id] }
    public func pane(_ id: PaneID) -> PaneState? { panes[id] }

    public func windowsShowing(_ tab: TabID) -> [WindowID] {
        menuOrder.filter { windows[$0]?.tabIDs.contains(tab) == true }
    }

    public func paneTab(_ pane: PaneID) -> TabID? {
        tabs.first { $0.value.panes.contains(pane) }?.key
    }

    /// Structural checks used by tests and by the workspace before applying a
    /// batch. An empty result means no pane is duplicated, no tab is empty or
    /// orphaned, and every window reference resolves.
    public func invariantViolations() -> [String] {
        var violations: [String] = []

        for (id, tab) in tabs where tab.panes.isEmpty {
            violations.append("tab \(id) has no panes")
        }

        var seenPanes = Set<PaneID>()
        for (tabID, tab) in tabs {
            for pane in tab.panes {
                if !seenPanes.insert(pane).inserted {
                    violations.append("pane \(pane) is in more than one tab")
                }
                if panes[pane] == nil {
                    violations.append("tab \(tabID) references missing pane \(pane)")
                }
            }
        }
        for pane in panes.keys where !seenPanes.contains(pane) {
            violations.append("pane \(pane) is not in any tab")
        }

        var seenTabs = Set<TabID>()
        for (windowID, state) in windows {
            for tab in state.tabIDs {
                seenTabs.insert(tab)
                if tabs[tab] == nil {
                    violations.append("window \(windowID) references missing tab \(tab)")
                }
            }
            if let selected = state.selectedTabID, !state.tabIDs.contains(selected) {
                violations.append("window \(windowID) selects a tab it does not show")
            }
            if state.selectedTabID == nil, !state.tabIDs.isEmpty {
                violations.append("window \(windowID) shows tabs but selects none")
            }
        }
        for tab in tabs.keys where !seenTabs.contains(tab) {
            violations.append("tab \(tab) is not shown by any window")
        }

        if Set(menuOrder) != Set(windows.keys) {
            violations.append("menu order does not match the window set")
        }
        if menuOrder.count != Set(menuOrder).count {
            violations.append("menu order contains duplicates")
        }
        return violations
    }
}
