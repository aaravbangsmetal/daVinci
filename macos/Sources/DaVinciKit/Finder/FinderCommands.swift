import Foundation

/// Named workspace commands the finder can surface.
///
/// The catalog owns names and shortcuts only. Choosing one hands its raw value
/// to `FinderAction.runCommand`, and the host decides whether it can act. That
/// keeps the finder independent of the tab, split and window implementations.
public enum FinderCommand: String, CaseIterable, Sendable {
    case newTab = "new-tab"
    case newWindow = "new-window"
    case splitRight = "split-right"
    case splitDown = "split-down"
    case closePane = "close-pane"
    case nextTab = "next-tab"
    case previousTab = "previous-tab"
    case find = "find"
    case finder = "finder"
    case toggleFullScreen = "toggle-full-screen"

    public var title: String {
        switch self {
        case .newTab: "New Tab"
        case .newWindow: "New Window"
        case .splitRight: "Split Right"
        case .splitDown: "Split Down"
        case .closePane: "Close Pane"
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
        case .nextTab: "Select the next tab"
        case .previousTab: "Select the previous tab"
        case .find: "Search screen and history"
        case .finder: "Search every pane, tab, window, directory and command"
        case .toggleFullScreen: "Fill the screen with this window"
        }
    }

    public var keywords: [String] {
        switch self {
        case .newTab: ["create", "open", "tab"]
        case .newWindow: ["create", "open", "window"]
        case .splitRight: ["divide", "pane", "vertical", "right"]
        case .splitDown: ["divide", "pane", "horizontal", "below"]
        case .closePane: ["quit", "pane", "remove"]
        case .nextTab: ["tab", "forward", "cycle"]
        case .previousTab: ["tab", "back", "cycle"]
        case .find: ["search", "text", "history"]
        case .finder: ["command", "palette", "search", "jump"]
        case .toggleFullScreen: ["window", "screen", "zoom"]
        }
    }

    public var shortcut: FinderShortcut {
        switch self {
        case .newTab: FinderShortcut("t", .command)
        case .newWindow: FinderShortcut("n", .command)
        case .splitRight: FinderShortcut("d", .command)
        case .splitDown: FinderShortcut("d", .shift, .command)
        case .closePane: FinderShortcut("w", .command)
        case .nextTab: FinderShortcut("tab", .control)
        case .previousTab: FinderShortcut("tab", .control, .shift)
        case .find: FinderShortcut("f", .command)
        case .finder: FinderShortcut("k", .command)
        case .toggleFullScreen: FinderShortcut("f", .control, .command)
        }
    }

    public var item: FinderItem {
        FinderItem(
            id: .command(rawValue),
            kind: .command,
            title: title,
            detail: detail,
            shortcut: shortcut,
            keywords: keywords,
            action: .runCommand(rawValue)
        )
    }
}

/// The built-in command rows, in catalog order.
public enum FinderCommandCatalog {
    public static var items: [FinderItem] {
        FinderCommand.allCases.map(\.item)
    }
}
