import AppKit

/// Builds the full macOS menu bar. Custom items all carry a `MenuCommand` in
/// `representedObject` and route through one action, so validation has a single
/// source of truth and a workspace module only has to observe notifications.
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
            keyEquivalent: "",
            target: commandTarget
        )
        menu.addItem(.separator())
        let settings = menu.addItem(
            withTitle: "Settings…",
            action: #selector(AppDelegate.showSettings(_:)),
            keyEquivalent: ","
        )
        settings.target = settingsTarget
        let updates = menu.addItem(
            withTitle: "Check for Updates…",
            action: #selector(UpdateMenuController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updates.target = UpdateMenuController.shared
        updates.representedObject = MenuCommand.checkForUpdates.rawValue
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
            keyEquivalent: "n",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "New Window",
            command: .newWindow,
            keyEquivalent: "n",
            modifiers: [.command, .shift],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Add Remote Host…",
            command: .addRemoteHost,
            keyEquivalent: "",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Go to Directory…",
            command: .goToDirectory,
            keyEquivalent: "g",
            modifiers: [.command, .shift],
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
            title: "Rename Session…",
            command: .renameSession,
            keyEquivalent: "",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Close Session",
            command: .closeSession,
            keyEquivalent: "w",
            modifiers: [.command, .shift],
            target: commandTarget
        )
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Close Window",
            command: .closeWindow,
            keyEquivalent: "w",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Reopen Closed Pane",
            command: .reopen,
            keyEquivalent: "t",
            modifiers: [.command, .shift],
            target: commandTarget
        )
        item.submenu = menu
        return item
    }

    // MARK: - Edit

    private static func editMenu(commandTarget: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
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
        menu.addItem(
            withTitle: "Find…",
            action: #selector(FindBarController.showFind(_:)),
            keyEquivalent: "f"
        )
        let finder = menu.addItem(
            withTitle: "Command Palette…",
            action: #selector(FinderPanelController.showFinder(_:)),
            keyEquivalent: "k"
        )
        finder.target = FinderPanelController.shared
        item.submenu = menu
        return item
    }

    // MARK: - View

    private static func viewMenu(commandTarget: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "View")
        addCommand(
            to: menu,
            title: "Split Right",
            command: .splitRight,
            keyEquivalent: "d",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Split Down",
            command: .splitDown,
            keyEquivalent: "d",
            modifiers: [.command, .shift],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Close Pane",
            command: .closePane,
            keyEquivalent: "w",
            modifiers: [.command, .option],
            target: commandTarget
        )
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Focus Left",
            command: .focusLeft,
            keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
            modifiers: [.command, .option],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Focus Right",
            command: .focusRight,
            keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!),
            modifiers: [.command, .option],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Focus Up",
            command: .focusUp,
            keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!),
            modifiers: [.command, .option],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Focus Down",
            command: .focusDown,
            keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            modifiers: [.command, .option],
            target: commandTarget
        )
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Zoom Pane",
            command: .zoomPane,
            keyEquivalent: "\r",
            modifiers: [.command, .shift],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Equalize Splits",
            command: .equalizePanes,
            keyEquivalent: "",
            target: commandTarget
        )
        menu.addItem(.separator())
        let fullScreen = menu.addItem(
            withTitle: "Enter Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        fullScreen.representedObject = MenuCommand.toggleFullScreen.rawValue

        let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let appearance = NSMenu(title: "Appearance")
        addCommand(
            to: appearance,
            title: "System",
            command: .appearanceSystem,
            keyEquivalent: "",
            target: commandTarget
        )
        addCommand(
            to: appearance,
            title: "Light",
            command: .appearanceLight,
            keyEquivalent: "",
            target: commandTarget
        )
        addCommand(
            to: appearance,
            title: "Dark",
            command: .appearanceDark,
            keyEquivalent: "",
            target: commandTarget
        )
        appearanceItem.submenu = appearance
        menu.addItem(appearanceItem)
        menu.addItem(.separator())
        addCommand(
            to: menu,
            title: "Increase Font Size",
            command: .increaseFont,
            keyEquivalent: "+",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Decrease Font Size",
            command: .decreaseFont,
            keyEquivalent: "-",
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Actual Size",
            command: .resetFont,
            keyEquivalent: "0",
            target: commandTarget
        )
        item.submenu = menu
        return item
    }

    // MARK: - Window

    private static func windowMenu() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Window")
        menu.addItem(
            withTitle: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        menu.addItem(
            withTitle: "Zoom",
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        let fullScreen = menu.addItem(
            withTitle: "Enter Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        fullScreen.keyEquivalentModifierMask = [.command, .control]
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
            keyEquivalent: "?",
            modifiers: [.command, .shift],
            target: commandTarget
        )
        addCommand(
            to: menu,
            title: "Keyboard Shortcuts",
            command: .keyboardShortcuts,
            keyEquivalent: "",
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
        keyEquivalent: String,
        modifiers: NSEvent.ModifierFlags = [.command],
        target: AnyObject?
    ) -> NSMenuItem {
        let item = menu.addItem(
            withTitle: title,
            action: #selector(AppDelegate.performMenuCommand(_:)),
            keyEquivalent: keyEquivalent
        )
        item.keyEquivalentModifierMask = modifiers
        item.representedObject = command.rawValue
        item.target = target
        return item
    }
}
