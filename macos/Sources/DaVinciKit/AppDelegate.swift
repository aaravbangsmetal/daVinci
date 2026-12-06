import AppKit
import CDavinci
import Darwin

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var window: NSWindow?
    private var configStore: ConfigStore?
    private var themeController: SystemThemeController?
    private var hideDelegate: WindowHideDelegate?
    private var windowMenuController: WindowMenuController?
    private var shortcuts: ShortcutDispatcher?
    private var settingsWindow: SettingsWindowController?
    private var machines: MachineWorkspaceController?
    private var launchAgent: LaunchAgentController?
    private var terminalSession: TerminalWindowSession?
    private var restoration: WindowRestorationController?
    private var firstRunGate = FirstRunGate()
    private let configWrite = ConfigWriteService()
    private let launchAgentQueue = DispatchQueue(label: "davinci.launch-agent")

    public var quitsAfterLaunch = false
    public private(set) var version = ""

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard let raw = davinci_client_version() else {
            fail("davinci_client_version() returned NULL")
        }
        version = String(cString: raw)
        guard !version.isEmpty else {
            fail("davinci_client_version() returned an empty string")
        }

        startConfig()
        startLaunchAgent()

        let window = AppWindow.make(version: version)
        let hideDelegate = WindowHideDelegate()
        hideDelegate.onHide = { [weak self] _ in
            self?.windowMenuController?.refresh()
        }
        window.delegate = hideDelegate
        self.hideDelegate = hideDelegate

        if let menu = NSApp.windowsMenu {
            let controller = WindowMenuController(menu: menu)
            controller.register(window)
            windowMenuController = controller
        }

        let machines = MachineWorkspaceController(version: version, windowMenu: windowMenuController)
        machines.adopt(window)
        windowMenuController?.machineName = { [weak machines] window in
            machines?.machineLabel(for: window)
        }
        FinderPanelController.shared.source = machines
        FinderPanelController.shared.connectionCandidate = { query in
            MachineHost.candidate(from: query).map { FinderItem.connectMachine(host: $0) }
        }
        self.machines = machines

        let container = NSView(frame: window.contentLayoutRect)
        if let session = try? TerminalWindowSession() {
            session.attach(to: window)
            terminalSession = session
            if !quitsAfterLaunch {
                if firstRunGate.isFirstRun {
                    session.showFirstRun { [weak self, weak session] in
                        self?.firstRunGate.complete()
                        session?.start()
                    }
                } else {
                    session.start()
                }
            }
        } else {
            let overlay = TerminalStatusOverlay()
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.show(
                title: "daVinci could not open a terminal",
                detail: "The client library could not allocate a connection."
            )
            container.addSubview(overlay)
            window.contentView = container
        }

        let restoration = WindowRestorationController(
            store: WindowRestorationController.defaultStore()
        )
        restoration.attach(to: window)
        restoration.isEnabled = configStore?.config.restoreWindowFrames ?? true
        restoration.restore()
        self.restoration = restoration

        window.makeKeyAndOrderFront(nil)
        self.window = window
        startTheme(for: window)
        applyChromeConfig(configStore?.config ?? .default)
        NSApp.activate()
        if !quitsAfterLaunch {
            // The welcome keeps focus so Return starts the shell rather than
            // typing into a terminal that is not connected yet.
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                window.makeFirstResponder(firstRun)
            } else {
                window.makeFirstResponder(terminalSession?.paneView)
            }
            terminalSession?.paneView.refresh()
        }

        if quitsAfterLaunch {
            print("daVinci: window opened with client version \(version)")
            // Let the window reach the server before terminating, so the
            // smoke test proves it opened rather than only constructed.
            perform(#selector(quitAfterLaunchSmokeTest), with: nil, afterDelay: 0.25)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The red button hides a window and its programs keep running. Quit is
        // an explicit Command-Q, never the side effect of putting a window away.
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        restoration?.save()
    }

    @objc private func quitAfterLaunchSmokeTest() {
        NSApp.terminate(nil)
    }

    @objc public func showSettings(_ sender: Any?) {
        guard let store = configStore else { return }
        if settingsWindow == nil {
            let model = SettingsModel(url: store.fileURL, config: store.config)
            settingsWindow = SettingsWindowController(model: model)
        }
        settingsWindow?.show()
    }

    // MARK: - Menus

    /// Every custom menu item routes here with its `MenuCommand` in
    /// `representedObject`. Workspace commands leave through notifications so
    /// this file never reaches into a tab, split or pane.
    @objc public func performMenuCommand(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let command = MenuCommand(rawValue: raw)
        else { return }
        perform(command)
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let raw = menuItem.representedObject as? String,
              let command = MenuCommand(rawValue: raw)
        else { return true }

        let context = menuContext
        menuItem.state = MenuValidation.isChecked(command, in: context) ? .on : .off
        return MenuValidation.isEnabled(command, in: context)
    }

    /// The session behind the key window. A remote machine window keeps its
    /// session inside `MachineWorkspaceController`; the first local window
    /// stays on the delegate.
    private var activeTerminalSession: TerminalWindowSession? {
        if let key = NSApp.keyWindow,
           let remote = machines?.session(for: key)
        {
            return remote
        }
        return terminalSession
    }

    private var menuContext: MenuContext {
        MenuContext(
            hasWindow: window != nil,
            hasPane: activeTerminalSession != nil,
            canPaste: NSPasteboard.general.string(forType: .string)?.isEmpty == false,
            hasSelection: false,
            canReopen: false,
            isZoomed: false,
            isFullScreen: window?.styleMask.contains(.fullScreen) ?? false,
            appearance: configStore?.config.appearance ?? .system,
            fontSize: configStore?.config.terminalFontSize ?? MenuValidation.defaultFontSize,
            hasUpdates: UpdateConfiguration.current() != nil
        )
    }

    private func perform(_ command: MenuCommand) {
        switch command {
        case .about:
            showAbout()
        case .settings:
            showSettings(nil)
        case .checkForUpdates:
            UpdateMenuController.shared.checkForUpdates(nil)
        case .help:
            showHelp()
        case .keyboardShortcuts:
            showSettings(nil)
        case .appearanceSystem:
            setAppearance(.system)
        case .appearanceLight:
            setAppearance(.light)
        case .appearanceDark:
            setAppearance(.dark)
        case .increaseFont:
            adjustFont(increasing: true)
        case .decreaseFont:
            adjustFont(increasing: false)
        case .resetFont:
            writeFontSize(MenuValidation.defaultFontSize)
        case .closeWindow:
            window?.performClose(nil)
        case .reopen:
            NotificationCenter.default.post(name: .davinciReopenClosed, object: nil)
        case .find:
            NotificationCenter.default.post(name: .davinciShowFind, object: nil)
        case .newWindow:
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                firstRun.start()
                return
            }
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.newWindow
            )
        case .newTab:
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                firstRun.start()
            } else if let session = activeTerminalSession {
                session.newTab()
            } else {
                NotificationCenter.default.post(
                    name: .davinciShortcutAction, object: ShortcutAction.newTab
                )
            }
        case .closeTab:
            activeTerminalSession?.closeSelectedTab()
        case .nextTab:
            activeTerminalSession?.selectNextTab()
        case .previousTab:
            activeTerminalSession?.selectPreviousTab()
        case .splitRight:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.splitRight
            )
        case .splitDown:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.splitDown
            )
        case .closePane:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.closePane
            )
        case .focusLeft:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.focusLeft
            )
        case .focusRight:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.focusRight
            )
        case .focusUp:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.focusUp
            )
        case .focusDown:
            NotificationCenter.default.post(
                name: .davinciShortcutAction, object: ShortcutAction.focusDown
            )
        case .toggleFullScreen:
            window?.toggleFullScreen(nil)
        case .zoomPane, .equalizePanes:
            NotificationCenter.default.post(
                name: .davinciMenuCommand, object: command.rawValue
            )
        case .copy:
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        case .paste:
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        case .selectAll:
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        case .undo:
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        case .redo:
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        case .finder:
            FinderPanelController.shared.showFinder(nil)
        }
    }

    private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(
            options: AboutPanel.options(clientVersion: version)
        )
        NSApp.activate()
    }

    private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "daVinci Help"
        alert.informativeText = """
        A window shows panes from the background daemon. Closing the window \
        hides it and keeps its shells running.

        Command-T opens a tab, Command-D splits right, Command-Shift-D splits \
        down, Command-K searches everything, and Command-comma opens Settings. \
        The full reference is in docs/ in the daVinci repository.
        """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func setAppearance(_ mode: AppearanceMode) {
        guard let store = configStore, store.config.appearance != mode else { return }
        configWrite.write([.string("appearance", mode.rawValue)], to: store.fileURL) {
            [weak self] result in
            Task { @MainActor [weak self] in
                switch result {
                case .success:
                    self?.configStore?.reload()
                case .failure(let error):
                    self?.reportConfigError(error.description)
                }
            }
        }
    }

    private func adjustFont(increasing: Bool) {
        let current = configStore?.config.terminalFontSize ?? MenuValidation.defaultFontSize
        writeFontSize(MenuValidation.adjustedFontSize(current, increasing: increasing))
    }

    private func writeFontSize(_ size: Double) {
        guard let store = configStore, store.config.terminalFontSize != size else { return }
        configWrite.write([.number("terminal.font.size", size)], to: store.fileURL) {
            [weak self] result in
            Task { @MainActor [weak self] in
                switch result {
                case .success:
                    self?.configStore?.reload()
                case .failure(let error):
                    self?.reportConfigError(error.description)
                }
            }
        }
    }

    private func reportConfigError(_ message: String) {
        // The line and reason are safe to print; values are not.
        FileHandle.standardError.write(Data("daVinci: config \(message)\n".utf8))
    }

    private func startConfig() {
        let store = ConfigStore(url: ConfigFile.defaultURL())
        let dispatcher = ShortcutDispatcher(registry: store.config.shortcuts)
        dispatcher.handler = { [weak self] action in
            // The monitor consumes Command-T and Command-N before the menu
            // sees them, so route them through the same path as the menu.
            switch action {
            case .newTab:
                self?.perform(.newTab)
            case .newWindow:
                self?.perform(.newWindow)
            default:
                NotificationCenter.default.post(name: .davinciShortcutAction, object: action)
            }
        }
        dispatcher.start()
        shortcuts = dispatcher
        FinderPanelController.shared.shortcuts = store.config.shortcuts
        store.onChange = { [weak self] config in
            NSApp.appearance = config.appearance.nsAppearance
            self?.shortcuts?.registry = config.shortcuts
            FinderPanelController.shared.shortcuts = config.shortcuts
            self?.settingsWindow?.applyExternal(config)
            self?.applyChromeConfig(config)
        }
        store.onError = { [weak self] error in
            self?.settingsWindow?.applyExternalError(error)
            guard let error else { return }
            // The line is the useful part. Never print setting values, which
            // may become passwords or tokens in a later format.
            FileHandle.standardError.write(Data("daVinci: config \(error.description)\n".utf8))
        }
        configStore = store
        store.start()
    }

    private func startLaunchAgent() {
        // Registration validates and rewrites small files; keep that off the
        // main thread and report only the result here.
        launchAgentQueue.async { [weak self] in
            guard let controller = LaunchAgentController.standard() else { return }
            let state = controller.ensureRegistered()
            let warning = controller.lastWarning
            DispatchQueue.main.async { [weak self] in
                self?.launchAgent = controller
                self?.reportLaunchAgent(state, warning: warning)
            }
        }
    }

    private func reportLaunchAgent(
        _ state: LaunchAgentState,
        warning: LaunchAgentError?
    ) {
        switch state {
        case .registered:
            break
        case .requiresApproval:
            FileHandle.standardError.write(
                Data("daVinci: launch agent needs approval in Login Items\n".utf8)
            )
        case let .failed(error):
            FileHandle.standardError.write(
                Data("daVinci: launch agent \(error.code)\n".utf8)
            )
        case .idle, .disabled:
            break
        }
        if let warning {
            FileHandle.standardError.write(
                Data("daVinci: launch agent record \(warning.code)\n".utf8)
            )
        }
    }

    private func startTheme(for window: NSWindow) {
        let controller = SystemThemeController()
        apply(theme: controller.theme, to: window)
        controller.onChange = { [weak self] theme in
            guard let self, let window = self.window else { return }
            self.apply(theme: theme, to: window)
        }
        controller.start()
        themeController = controller
    }

    private func apply(theme: SystemTheme, to window: NSWindow) {
        // The window's backing color matches the terminal paper so a theme
        // switch is one redraw rather than a flash between two surfaces.
        let color: NSColor = theme == .dark
            ? NSColor(srgbRed: 0x12 / 255, green: 0x16 / 255, blue: 0x1B / 255, alpha: 1)
            : NSColor(srgbRed: 0xFA / 255, green: 0xF7 / 255, blue: 0xF1 / 255, alpha: 1)
        window.backgroundColor = color
        window.contentView?.needsDisplay = true
        terminalSession?.apply(theme: theme)
    }

    /// Push the current file values into the live window. A settings save and a
    /// hand edit both arrive here, so a theme or font change takes effect
    /// without reopening the app.
    private func applyChromeConfig(_ config: AppConfig) {
        restoration?.isEnabled = config.restoreWindowFrames
        terminalSession?.apply(config: config, theme: themeController?.theme ?? .dark)
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("daVinci: \(message)\n".utf8))
        exit(1)
    }
}
