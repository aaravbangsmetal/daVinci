import Foundation

/// Every command a user can rebind. The raw value is the stable name used as
/// `shortcut.<name>` in the settings file and as the command ID the Finder
/// already shows, so a binding survives renames of the menu title. Raw values
/// never change once shipped; `new-tab` keeps its name although it now opens
/// a session.
public enum ShortcutAction: String, CaseIterable, Hashable, Sendable, Identifiable {
    // App
    case commandPalette = "finder"
    case settings = "settings"
    case help = "help"
    case checkForUpdates = "check-for-updates"
    // Window
    case newWindow = "new-window"
    case closeWindow = "close-window"
    case minimizeWindow = "minimize-window"
    case toggleFullScreen = "toggle-full-screen"
    // Session
    case newTab = "new-tab"
    case closeSession = "close-session"
    case renameSession = "rename-session"
    case nextTab = "next-tab"
    case previousTab = "previous-tab"
    case goToDirectory = "go-to-directory"
    case addRemoteHost = "add-remote-host"
    // Pane
    case splitRight = "split-right"
    case splitDown = "split-down"
    case closePane = "close-pane"
    case reopenClosedPane = "reopen-closed-pane"
    case zoomPane = "zoom-pane"
    case equalizePanes = "equalize-panes"
    case focusLeft = "focus-left"
    case focusRight = "focus-right"
    case focusUp = "focus-up"
    case focusDown = "focus-down"
    case focusNextPane = "focus-next-pane"
    case focusPreviousPane = "focus-previous-pane"
    case resizeLeft = "resize-pane-left"
    case resizeRight = "resize-pane-right"
    case resizeUp = "resize-pane-up"
    case resizeDown = "resize-pane-down"
    // Terminal
    case find = "find"
    case findNext = "find-next"
    case findPrevious = "find-previous"
    case useSelectionForFind = "use-selection-for-find"
    case increaseFontSize = "increase-font-size"
    case decreaseFontSize = "decrease-font-size"
    case resetFontSize = "reset-font-size"

    /// The old Swift name for the command palette action, kept for callers
    /// that predate the rename.
    public static let finder = ShortcutAction.commandPalette

    public var id: String { rawValue }

    /// Settings groups, in display order.
    public enum Group: String, CaseIterable, Sendable, Identifiable {
        case app = "App"
        case window = "Window"
        case session = "Sessions"
        case pane = "Panes"
        case terminal = "Terminal"

        public var id: String { rawValue }

        public var actions: [ShortcutAction] {
            ShortcutAction.allCases.filter { $0.group == self }
        }
    }

    public var group: Group {
        switch self {
        case .commandPalette, .settings, .help, .checkForUpdates: .app
        case .newWindow, .closeWindow, .minimizeWindow, .toggleFullScreen: .window
        case .newTab, .closeSession, .renameSession, .nextTab, .previousTab, .goToDirectory,
             .addRemoteHost:
            .session
        case .splitRight, .splitDown, .closePane, .reopenClosedPane, .zoomPane, .equalizePanes,
             .focusLeft, .focusRight, .focusUp, .focusDown, .focusNextPane, .focusPreviousPane,
             .resizeLeft, .resizeRight, .resizeUp, .resizeDown:
            .pane
        case .find, .findNext, .findPrevious, .useSelectionForFind,
             .increaseFontSize, .decreaseFontSize, .resetFontSize:
            .terminal
        }
    }

    public var title: String {
        switch self {
        case .commandPalette: "Command Palette\u{2026}"
        case .settings: "Settings\u{2026}"
        case .help: "daVinci Help"
        case .checkForUpdates: "Check for Updates\u{2026}"
        case .newWindow: "New Window"
        case .closeWindow: "Close Window"
        case .minimizeWindow: "Minimize Window"
        case .toggleFullScreen: "Toggle Full Screen"
        case .newTab: "New Session"
        case .closeSession: "Close Session"
        case .renameSession: "Rename Session\u{2026}"
        case .nextTab: "Next Session"
        case .previousTab: "Previous Session"
        case .goToDirectory: "Go to Directory\u{2026}"
        case .addRemoteHost: "Add Remote Host\u{2026}"
        case .splitRight: "Split Right"
        case .splitDown: "Split Down"
        case .closePane: "Close Pane"
        case .reopenClosedPane: "Reopen Closed Pane"
        case .zoomPane: "Zoom Pane"
        case .equalizePanes: "Equalize Panes"
        case .focusLeft: "Focus Pane Left"
        case .focusRight: "Focus Pane Right"
        case .focusUp: "Focus Pane Above"
        case .focusDown: "Focus Pane Below"
        case .focusNextPane: "Focus Next Pane"
        case .focusPreviousPane: "Focus Previous Pane"
        case .resizeLeft: "Move Divider Left"
        case .resizeRight: "Move Divider Right"
        case .resizeUp: "Move Divider Up"
        case .resizeDown: "Move Divider Down"
        case .find: "Find\u{2026}"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .useSelectionForFind: "Use Selection for Find"
        case .increaseFontSize: "Increase Font Size"
        case .decreaseFontSize: "Decrease Font Size"
        case .resetFontSize: "Actual Size"
        }
    }

    public var detail: String {
        switch self {
        case .commandPalette: "Search every pane, session, window, directory and command"
        case .settings: "Open this window"
        case .help: "Open the user guide"
        case .checkForUpdates: "Look for a newer daVinci now"
        case .newWindow: "Open another window"
        case .closeWindow: "Put the window away; its programs keep running"
        case .minimizeWindow: "Minimize the window to the Dock"
        case .toggleFullScreen: "Fill the screen with this window"
        case .newTab: "Start a session in this window"
        case .closeSession: "End the session and its programs"
        case .renameSession: "Give the session a new name"
        case .nextTab: "Show the next session"
        case .previousTab: "Show the previous session"
        case .goToDirectory: "Open a directory in a new pane"
        case .addRemoteHost: "Connect to a machine over SSH"
        case .splitRight: "Split the focused pane to the right"
        case .splitDown: "Split the focused pane below"
        case .closePane: "Close the focused pane"
        case .reopenClosedPane: "Bring back the last pane you closed"
        case .zoomPane: "Show only the focused pane, or show all again"
        case .equalizePanes: "Give every pane the same size"
        case .focusLeft: "Focus the pane to the left"
        case .focusRight: "Focus the pane to the right"
        case .focusUp: "Focus the pane above"
        case .focusDown: "Focus the pane below"
        case .focusNextPane: "Focus the next pane in reading order"
        case .focusPreviousPane: "Focus the previous pane in reading order"
        case .resizeLeft: "Move the nearest vertical divider left"
        case .resizeRight: "Move the nearest vertical divider right"
        case .resizeUp: "Move the nearest horizontal divider up"
        case .resizeDown: "Move the nearest horizontal divider down"
        case .find: "Search the screen and history"
        case .findNext: "Select the next match"
        case .findPrevious: "Select the previous match"
        case .useSelectionForFind: "Search for the selected text"
        case .increaseFontSize: "Make terminal text larger"
        case .decreaseFontSize: "Make terminal text smaller"
        case .resetFontSize: "Return to the configured font size"
        }
    }

    /// Defaults use hardware keys, so they read the same on every layout.
    /// `nil` ships unbound; the user can record one in Settings.
    public var defaultBinding: ShortcutBinding? {
        switch self {
        case .commandPalette: ShortcutBinding(.command, .k)
        case .settings: ShortcutBinding(.command, .comma)
        case .help: ShortcutBinding([.command, .shift], .slash)
        case .checkForUpdates: nil
        case .newWindow: ShortcutBinding([.command, .shift], .n)
        case .closeWindow: ShortcutBinding(.command, .w)
        case .minimizeWindow: ShortcutBinding(.command, .m)
        case .toggleFullScreen: ShortcutBinding([.control, .command], .f)
        case .newTab: ShortcutBinding(.command, .n)
        case .closeSession: ShortcutBinding([.command, .shift], .w)
        case .renameSession: nil
        case .nextTab: ShortcutBinding(.control, .tab)
        case .previousTab: ShortcutBinding([.control, .shift], .tab)
        case .goToDirectory: ShortcutBinding([.command, .shift], .o)
        case .addRemoteHost: nil
        case .splitRight: ShortcutBinding(.command, .d)
        case .splitDown: ShortcutBinding([.command, .shift], .d)
        case .closePane: ShortcutBinding([.command, .option], .w)
        case .reopenClosedPane: ShortcutBinding([.command, .shift], .t)
        case .zoomPane: ShortcutBinding([.command, .shift], .returnKey)
        case .equalizePanes: ShortcutBinding([.control, .command], .equal)
        case .focusLeft: ShortcutBinding([.command, .option], .left)
        case .focusRight: ShortcutBinding([.command, .option], .right)
        case .focusUp: ShortcutBinding([.command, .option], .up)
        case .focusDown: ShortcutBinding([.command, .option], .down)
        case .focusNextPane: ShortcutBinding(.command, .rightBracket)
        case .focusPreviousPane: ShortcutBinding(.command, .leftBracket)
        case .resizeLeft: ShortcutBinding([.control, .command], .left)
        case .resizeRight: ShortcutBinding([.control, .command], .right)
        case .resizeUp: ShortcutBinding([.control, .command], .up)
        case .resizeDown: ShortcutBinding([.control, .command], .down)
        case .find: ShortcutBinding(.command, .f)
        case .findNext: ShortcutBinding(.command, .g)
        case .findPrevious: ShortcutBinding([.command, .shift], .g)
        case .useSelectionForFind: ShortcutBinding(.command, .e)
        case .increaseFontSize: ShortcutBinding(.command, .equal)
        case .decreaseFontSize: ShortcutBinding(.command, .minus)
        case .resetFontSize: ShortcutBinding(.command, .digit0)
        }
    }
}

public extension Notification.Name {
    /// Posted when a bound shortcut fires. Workspace code observes this and
    /// performs the action; the shortcut module owns no panes or tabs.
    static let davinciShortcutAction = Notification.Name("davinci.shortcut.action")
}
