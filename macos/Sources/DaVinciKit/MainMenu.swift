import AppKit

/// Builds the full macOS menu bar. Custom items all carry a `MenuCommand` in
/// `representedObject` and route through one action, so validation has a single
/// source of truth and a workspace module only has to observe notifications.
///
/// Items that a user can rebind also carry the action's raw value as their
/// identifier. `applyShortcuts` reads that identifier, so the menu always shows
/// the binding the dispatcher and the settings window use.
@MainActor
public enum MainMenuBuilder {
    public static func make(
        appName: String,
        settingsTarget: AnyObject? = nil,
        commandTarget: AnyObject? = nil
    ) -> NSMenu {
        let mainMenu = NSMenu(title: appName)
        mainMenu.addItem(appMenu(appName: appName, settingsTarget: settingsTarget,
                                 commandTarget: commandTarget))
        mainMenu.addItem(fileMenu(commandTarget: commandTarget))
        mainMenu.addItem(editMenu(commandTarget: commandTarget))
        mainMenu.addItem(viewMenu(commandTarget: commandTarget))
        mainMenu.addItem(windowMenu())
        mainMenu.addItem(helpMenu(commandTarget: commandTarget))
        applyShortcuts(.defaults, to: mainMenu)
        return mainMenu
    }

    /// Installs the one menu bar the app runs with. The app menu gains the
    /// Services submenu, the Window menu gains AppKit's window list, and the
    /// Help menu gains its search field.
    @MainActor
    public static func install(
        into application: NSApplication,
        delegate: AppDelegate,
        appName: String = DaVinciApplication.appName
    ) {
        let menu = make(appName: appName, settingsTarget: delegate, commandTarget: delegate)

        let services = NSMenu(title: "Services")
        if let appMenu = menu.items.first?.submenu,
           let hide = appMenu.items.firstIndex(where: {
               $0.action == #selector(NSApplication.hide(_:))
           }) {
            let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
            servicesItem.submenu = services
            appMenu.insertItem(servicesItem, at: hide)
            appMenu.insertItem(.separator(), at: hide + 1)
        }

        application.mainMenu = menu
        application.servicesMenu = services
        application.windowsMenu = submenu(titled: "Window", in: menu)
        application.helpMenu = submenu(titled: "Help", in: menu)
    }

    /// Give every command item the binding its action has now. An unbound
    /// action loses its key equivalent, so the terminal receives the key back.
    /// AppKit calls this at install and after every settings reload, which
    /// keeps a rebind and the menu in step.
    public static func applyShortcuts(_ registry: ShortcutRegistry, to menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                applyShortcuts(registry, to: submenu)
            }
            guard let name = item.identifier?.rawValue,
                  let action = ShortcutAction(rawValue: name)
            else { continue }
            if let binding = registry.binding(for: action) {
                item.keyEquivalent = binding.key.menuKeyEquivalent
                item.keyEquivalentModifierMask = binding.modifiers.menuFlags
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = [.command]
            }
        }
    }

    private static func submenu(titled title: String, in menu: NSMenu) -> NSMenu? {
        menu.items.first { $0.submenu?.title == title }?.submenu
    }

    // MARK: - App

    private static func appMenu(
        appName: String,
        settingsTarget: AnyObject?,
        commandTarget: AnyObject?
    ) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: appName)
        addCommand(
            to: menu,
            title: "About \(appName)",
            command: .about,
            target: commandTarget
        )
        let updates = menu.addItem(
            withTitle: "Check for Updates\u{2026}",
            action: #selector(UpdateMenuController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updates.target = UpdateMenuController.shared
        updates.representedObject = MenuCommand.checkForUpdates.rawValue
        updates.identifier = NSUserInterfaceItemIdentifier(ShortcutAction.checkForUpdates.rawValue)
        menu.addItem(.separator())
        let settings = menu.addItem(
            withTitle: "Settings\u{2026}",
            action: #selector(AppDelegate.showSettings(_:)),
            keyEquivalent: ""
        )
        settings.target = settingsTarget
        settings.identifier = NSUserInterfaceItemIdentifier(ShortcutAction.settings.rawValue)
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Hide \(appName)",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        let hideOthers = menu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(
            withTitle: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit \(appName)",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        item.submenu = menu
        return item
    }

    // MARK: - File

    private static func fileMenu(commandTarget: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "File")
        addCommand(
            to: menu,
            title: "New Session",
            command: .newSession,
            shortcut: .newTab,
            symbol: "plus.rectangle",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "New Window",
            command: .newWindow,
            shortcut: .newWindow,
            symbol: "macwindow.badge.plus",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Add Remote Host\u{2026}",
            command: .addRemoteHost,
            shortcut: .addRemoteHost,
            symbol: "network",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Go to Directory\u{2026}",
            command: .goToDirectory,
            shortcut: .goToDirectory,
            symbol: "folder",
            target: commandTarget
        )
        menu.addItem(.separator())

        let open = NSMenuItem(title: "Open Session", action: nil, keyEquivalent: "")
        let sessions = NSMenu(title: "Open Session")
        sessions.autoenablesItems = false
        sessions.delegate = commandTarget as? NSMenuDelegate
        open.submenu = sessions
        menu.addItem(open)

        addCommand(
            to: menu,
            title: "Next Session",
            command: .nextTab,
            shortcut: .nextTab,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Previous Session",
            command: .previousTab,
            shortcut: .previousTab,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Rename Session\u{2026}",
            command: .renameSession,
            shortcut: .renameSession,
            symbol: "pencil",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Close Session",
            command: .closeSession,
            shortcut: .closeSession,
            symbol: "xmark.rectangle",
            target: commandTarget
        )
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Close Pane",
            command: .closePane,
            shortcut: .closePane,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Close Window",
            command: .closeWindow,
            shortcut: .closeWindow,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Reopen Closed Pane",
            command: .reopen,
            shortcut: .reopenClosedPane,
            symbol: "arrow.uturn.backward",
            target: commandTarget
        )
        item.submenu = menu
        return item
    }

    // MARK: - Edit

    private static func editMenu(commandTarget: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Edit")
        let undo = menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        undo.keyEquivalentModifierMask = [.command]
        let redo = menu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(
            withTitle: "Select All",
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )
        menu.addItem(.separator())

        let find = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        let findMenu = NSMenu(title: "Find")
        addResponderCommand(
            to: findMenu,
            title: "Find\u{2026}",
            shortcut: .find,
            action: #selector(FindBarController.showFind(_:))
        )
        addResponderCommand(
            to: findMenu,
            title: "Find Next",
            shortcut: .findNext,
            action: #selector(TerminalPaneView.findNext(_:))
        )
        addResponderCommand(
            to: findMenu,
            title: "Find Previous",
            shortcut: .findPrevious,
            action: #selector(TerminalPaneView.findPrevious(_:))
        )
        addResponderCommand(
            to: findMenu,
            title: "Use Selection for Find",
            shortcut: .useSelectionForFind,
            action: #selector(TerminalPaneView.useSelectionForFind(_:))
        )
        find.submenu = findMenu
        menu.addItem(find)
        item.submenu = menu
        return item
    }

    // MARK: - View

    private static func viewMenu(commandTarget: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "View")
        addCommand(
            to: menu,
            title: "Command Palette\u{2026}",
            command: .finder,
            shortcut: .commandPalette,
            symbol: "command",
            target: commandTarget
        )
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Split Right",
            command: .splitRight,
            shortcut: .splitRight,
            symbol: "rectangle.split.2x1",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Split Down",
            command: .splitDown,
            shortcut: .splitDown,
            symbol: "rectangle.split.1x2",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Zoom Pane",
            command: .zoomPane,
            shortcut: .zoomPane,
            symbol: "arrow.up.left.and.arrow.down.right",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Equalize Panes",
            command: .equalizePanes,
            shortcut: .equalizePanes,
            target: commandTarget
        )

        let panes = NSMenuItem(title: "Panes", action: nil, keyEquivalent: "")
        let panesMenu = NSMenu(title: "Panes")
        addCommand(
            to: panesMenu,
            title: "Focus Pane Left",
            command: .focusLeft,
            shortcut: .focusLeft,
            target: commandTarget
        )
        addCommand(
            to: panesMenu,
            title: "Focus Pane Right",
            command: .focusRight,
            shortcut: .focusRight,
            target: commandTarget
        )
        addCommand(
            to: panesMenu,
            title: "Focus Pane Above",
            command: .focusUp,
            shortcut: .focusUp,
            target: commandTarget
        )
        addCommand(
            to: panesMenu,
            title: "Focus Pane Below",
            command: .focusDown,
            shortcut: .focusDown,
            target: commandTarget
        )
        addWorkspaceCommand(
            to: panesMenu,
            title: "Focus Next Pane",
            shortcut: .focusNextPane
        )
        addWorkspaceCommand(
            to: panesMenu,
            title: "Focus Previous Pane",
            shortcut: .focusPreviousPane
        )
        panesMenu.addItem(.separator())
        addWorkspaceCommand(
            to: panesMenu,
            title: "Move Divider Left",
            shortcut: .resizeLeft
        )
        addWorkspaceCommand(
            to: panesMenu,
            title: "Move Divider Right",
            shortcut: .resizeRight
        )
        addWorkspaceCommand(
            to: panesMenu,
            title: "Move Divider Up",
            shortcut: .resizeUp
        )
        addWorkspaceCommand(
            to: panesMenu,
            title: "Move Divider Down",
            shortcut: .resizeDown
        )
        panes.submenu = panesMenu
        menu.addItem(panes)
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Bigger",
            command: .increaseFont,
            shortcut: .increaseFontSize,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Smaller",
            command: .decreaseFont,
            shortcut: .decreaseFontSize,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Actual Size",
            command: .resetFont,
            shortcut: .resetFontSize,
            target: commandTarget
        )
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Enter Full Screen",
            command: .toggleFullScreen,
            shortcut: .toggleFullScreen,
            target: commandTarget
        )
        item.submenu = menu
        return item
    }

    // MARK: - Window

    private static func windowMenu() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Window")
        let minimize = menu.addItem(
            withTitle: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: ""
        )
        minimize.identifier = NSUserInterfaceItemIdentifier(ShortcutAction.minimizeWindow.rawValue)
        menu.addItem(
            withTitle: "Zoom",
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Bring All to Front",
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )
        item.submenu = menu
        return item
    }

    // MARK: - Help

    private static func helpMenu(commandTarget: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Help")
        addCommand(
            to: menu,
            title: "daVinci Help",
            command: .help,
            shortcut: .help,
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Keyboard Shortcuts",
            command: .keyboardShortcuts,
            target: commandTarget
        )
        item.submenu = menu
        return item
    }

    // MARK: - Helpers

    @discardableResult
    private static func addCommand(
        to menu: NSMenu,
        title: String,
        command: MenuCommand,
        shortcut: ShortcutAction? = nil,
        symbol: String? = nil,
        target: AnyObject?
    ) -> NSMenuItem {
        let item = menu.addItem(
            withTitle: title,
            action: #selector(AppDelegate.performMenuCommand(_:)),
            keyEquivalent: ""
        )
        item.representedObject = command.rawValue
        item.target = target
        if let shortcut {
            item.identifier = NSUserInterfaceItemIdentifier(shortcut.rawValue)
        }
        setSymbol(symbol, on: item, accessibilityDescription: title)
        return item
    }

    /// Pane commands without a `MenuCommand` case travel through the same
    /// notification the shortcut dispatcher posts.
    @discardableResult
    private static func addWorkspaceCommand(
        to menu: NSMenu,
        title: String,
        shortcut: ShortcutAction
    ) -> NSMenuItem {
        let item = menu.addItem(
            withTitle: title,
            action: #selector(WorkspaceCommandTarget.performWorkspaceCommand(_:)),
            keyEquivalent: ""
        )
        item.representedObject = shortcut.rawValue
        item.target = WorkspaceCommandTarget.shared
        item.identifier = NSUserInterfaceItemIdentifier(shortcut.rawValue)
        return item
    }

    /// Items that AppKit resolves through the responder chain, such as the
    /// focused terminal pane's find and clipboard commands.
    @discardableResult
    private static func addResponderCommand(
        to menu: NSMenu,
        title: String,
        shortcut: ShortcutAction,
        action: Selector
    ) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(shortcut.rawValue)
        return item
    }

    /// macOS 26 menus show SF Symbols for the app's important commands. The
    /// same images would make macOS 14 and 15 look busier than the contract
    /// asks, so only the newer systems receive them.
    private static func setSymbol(
        _ name: String?,
        on item: NSMenuItem,
        accessibilityDescription: String
    ) {
        guard let name else { return }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            item.image = NSImage(
                systemSymbolName: name,
                accessibilityDescription: accessibilityDescription
            )
        }
        #endif
    }
}

extension ShortcutKey {
    /// The character AppKit compares against a key event. Named keys use the
    /// function-key Unicode values, and letters stay lowercase with the Shift
    /// modifier mask carrying the uppercase state.
    var menuKeyEquivalent: String {
        switch self {
        case .returnKey: "\r"
        case .tab: "\t"
        case .escape: "\u{1b}"
        case .delete: "\u{7f}"
        case .forwardDelete: String(UnicodeScalar(NSDeleteFunctionKey)!)
        case .left: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case .right: String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case .up: String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case .down: String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case .home: String(UnicodeScalar(NSHomeFunctionKey)!)
        case .end: String(UnicodeScalar(NSEndFunctionKey)!)
        case .pageUp: String(UnicodeScalar(NSPageUpFunctionKey)!)
        case .pageDown: String(UnicodeScalar(NSPageDownFunctionKey)!)
        case .space: " "
        case .f1: String(UnicodeScalar(NSF1FunctionKey)!)
        case .f2: String(UnicodeScalar(NSF2FunctionKey)!)
        case .f3: String(UnicodeScalar(NSF3FunctionKey)!)
        case .f4: String(UnicodeScalar(NSF4FunctionKey)!)
        case .f5: String(UnicodeScalar(NSF5FunctionKey)!)
        case .f6: String(UnicodeScalar(NSF6FunctionKey)!)
        case .f7: String(UnicodeScalar(NSF7FunctionKey)!)
        case .f8: String(UnicodeScalar(NSF8FunctionKey)!)
        case .f9: String(UnicodeScalar(NSF9FunctionKey)!)
        case .f10: String(UnicodeScalar(NSF10FunctionKey)!)
        case .f11: String(UnicodeScalar(NSF11FunctionKey)!)
        case .f12: String(UnicodeScalar(NSF12FunctionKey)!)
        case .f13: String(UnicodeScalar(NSF13FunctionKey)!)
        case .f14: String(UnicodeScalar(NSF14FunctionKey)!)
        case .f15: String(UnicodeScalar(NSF15FunctionKey)!)
        case .f16: String(UnicodeScalar(NSF16FunctionKey)!)
        case .f17: String(UnicodeScalar(NSF17FunctionKey)!)
        case .f18: String(UnicodeScalar(NSF18FunctionKey)!)
        case .f19: String(UnicodeScalar(NSF19FunctionKey)!)
        case .f20: String(UnicodeScalar(NSF20FunctionKey)!)
        default: rawValue
        }
    }
}

extension ShortcutModifiers {
    var menuFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        return flags
    }
}
