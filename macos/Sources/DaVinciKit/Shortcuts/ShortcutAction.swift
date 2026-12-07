import Foundation

/// Every workspace command a user can rebind. The raw value is the stable
/// name used as `shortcut.<name>` in the settings file and as the command ID
/// the Finder already shows, so a binding survives renames of the menu title.
public enum ShortcutAction: String, CaseIterable, Hashable, Sendable, Identifiable {
    case newTab = "new-tab"
    case newWindow = "new-window"
    case splitRight = "split-right"
    case splitDown = "split-down"
    case closePane = "close-pane"
    case focusLeft = "focus-left"
    case focusRight = "focus-right"
    case focusUp = "focus-up"
    case focusDown = "focus-down"
    case nextTab = "next-tab"
    case previousTab = "previous-tab"
    case find = "find"
    case finder = "finder"
    case toggleFullScreen = "toggle-full-screen"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newTab: "New Tab"
        case .newWindow: "New Window"
        case .splitRight: "Split Right"
        case .splitDown: "Split Down"
        case .closePane: "Close Pane"
        case .focusLeft: "Focus Left"
        case .focusRight: "Focus Right"
        case .focusUp: "Focus Up"
        case .focusDown: "Focus Down"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .find: "Find in Terminal"
        case .finder: "Finder"
        case .toggleFullScreen: "Toggle Full Screen"
        }
    }

    public var detail: String {
        switch self {
        case .newTab: "Open a tab in this window"
        case .newWindow: "Open another window"
        case .splitRight: "Split the focused pane to the right"
        case .splitDown: "Split the focused pane below"
        case .closePane: "Close the focused pane"
        case .focusLeft: "Focus the pane to the left"
        case .focusRight: "Focus the pane to the right"
        case .focusUp: "Focus the pane above"
        case .focusDown: "Focus the pane below"
        case .nextTab: "Select the next tab"
        case .previousTab: "Select the previous tab"
        case .find: "Search screen and history"
        case .finder: "Search every pane, tab, window, directory and command"
        case .toggleFullScreen: "Fill the screen with this window"
        }
    }

    /// Defaults use hardware keys, so they read the same on every layout.
    /// They match the product table and the Finder catalog.
    public var defaultBinding: ShortcutBinding {
        switch self {
        case .newTab: ShortcutBinding(.command, .t)
        case .newWindow: ShortcutBinding([.command, .shift], .n)
        case .splitRight: ShortcutBinding(.command, .d)
        case .splitDown: ShortcutBinding([.command, .shift], .d)
        case .closePane: ShortcutBinding([.command, .option], .w)
        case .focusLeft: ShortcutBinding([.command, .option], .left)
        case .focusRight: ShortcutBinding([.command, .option], .right)
        case .focusUp: ShortcutBinding([.command, .option], .up)
        case .focusDown: ShortcutBinding([.command, .option], .down)
        case .nextTab: ShortcutBinding(.control, .tab)
        case .previousTab: ShortcutBinding([.control, .shift], .tab)
        case .find: ShortcutBinding(.command, .f)
        case .finder: ShortcutBinding(.command, .k)
        case .toggleFullScreen: ShortcutBinding([.control, .command], .f)
        }
    }
}

public extension Notification.Name {
    /// Posted when a bound shortcut fires. Workspace code observes this and
    /// performs the action; the shortcut module owns no panes or tabs.
    static let davinciShortcutAction = Notification.Name("davinci.shortcut.action")
}
