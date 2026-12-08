import AppKit
import CDavinci
import Darwin

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate,
    ObservableObject
{
    private var window: NSWindow?
    private var settingsWindowController: SettingsWindowController?
    private var configStore: ConfigStore?
    private var themeController: SystemThemeController?
    private var hideDelegate: WindowHideDelegate?
    private var windowMenuController: WindowMenuController?
    private var shortcuts: ShortcutDispatcher?
    /// The Settings scene's model, made once the config file has loaded.
    @Published public private(set) var settingsModel: SettingsModel?
    private var machines: MachineWorkspaceController?
    private var launchAgent: LaunchAgentController?
    private var terminalSession: TerminalWindowSession?
    private var extraWindows: [NSWindow] = []
    private var extraSessions: [ObjectIdentifier: TerminalWindowSession] = [:]
    private var extraHideDelegates: [ObjectIdentifier: WindowHideDelegate] = [:]
    private var restoration: WindowRestorationController?
    private var firstRunGate = FirstRunGate()
    private let configWrite = ConfigWriteService()
    private let launchAgentQueue = DispatchQueue(label: "davinci.launch-agent")

    public var quitsAfterLaunch = false
    public private(set) var version = ""

    public override init() {
        quitsAfterLaunch = CommandLine.arguments.contains("--smoke-test")
        super.init()
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        MainMenuBuilder.install(into: NSApplication.shared, delegate: self)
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

        // A first run always shows its welcome; otherwise the user may start
        // with sessions running and no window until File > New Window.
        let showsWindow = quitsAfterLaunch || firstRunGate.isFirstRun
            || (configStore?.config.showWindowOnLaunch ?? true)
        if showsWindow {
            window.makeKeyAndOrderFront(nil)
        }
        self.window = window
        startTheme(for: window)
        applyChromeConfig(configStore?.config ?? .default)
        if showsWindow {
            NSApp.activate()
        }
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

    /// Clicking the Dock icon brings back the main window when none is
    /// showing, including after a launch with `window.showOnLaunch = false`.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows, let window {
            window.makeKeyAndOrderFront(nil)
        }
        return true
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
        guard let model = settingsModel else { return }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(model: model)
        }
        settingsWindowController?.show()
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
    private var activeWindow: NSWindow? {
        NSApp.keyWindow ?? window
    }

    private var activeTerminalSession: TerminalWindowSession? {
        if let key = NSApp.keyWindow {
            if let remote = machines?.session(for: key) {
                return remote
            }
            if let local = extraSessions[ObjectIdentifier(key)] {
                return local
            }
        }
        return terminalSession
    }

    private var allSessions: [TerminalWindowSession] {
        [terminalSession].compactMap { $0 } + Array(extraSessions.values)
    }

    private var menuContext: MenuContext {
        MenuContext(
            hasWindow: activeWindow != nil,
            hasPane: activeTerminalSession != nil,
            canPaste: NSPasteboard.general.string(forType: .string)?.isEmpty == false,
            hasSelection: false,
            canReopen: false,
            isZoomed: false,
            isFullScreen: activeWindow?.styleMask.contains(.fullScreen) ?? false,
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
            activeWindow?.performClose(nil)
        case .reopen:
            NotificationCenter.default.post(name: .davinciReopenClosed, object: nil)
        case .find:
            NotificationCenter.default.post(name: .davinciShowFind, object: nil)
        case .newWindow:
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                firstRun.start()
                return
            }
            openWindow()
        case .newSession:
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                firstRun.start()
            } else if let session = activeTerminalSession {
                session.newTab()
            } else {
                openWindow()
            }
        case .newTab:
            if let firstRun = terminalSession?.firstRunView, firstRun.isShowing {
                firstRun.start()
            } else if let session = activeTerminalSession {
                session.newTab()
            } else {
                openWindow()
            }
        case .closeTab, .closeSession:
            activeTerminalSession?.closeSelectedTab()
        case .renameSession:
            renameSession()
        case .goToDirectory:
            goToDirectory()
        case .addRemoteHost:
            machines?.addRemoteHost(from: activeWindow)
        case .nextTab:
            selectRelativeSession(1)
        case .previousTab:
            selectRelativeSession(-1)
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
            activeWindow?.toggleFullScreen(nil)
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

    // MARK: - Sessions

    /// Rebuild the open-session list from the key window's session. AppKit
    /// calls this just before the menu appears, so no polling is needed.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.title == "Open Session" else { return }
        menu.removeAllItems()
        guard let session = activeTerminalSession else { return }
        for (index, name) in session.sessionNames.enumerated() {
            let item = NSMenuItem(
                title: name,
                action: #selector(openSession(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSNumber(value: index)
            item.state = index == session.selectedTabIndex ? .on : .off
            menu.addItem(item)
        }
    }

    @objc public func openSession(_ sender: Any?) {
        guard let index = (sender as? NSMenuItem)?.representedObject as? NSNumber,
              let session = activeTerminalSession
        else { return }
        session.selectTab(at: index.intValue)
        activeWindow?.makeKeyAndOrderFront(nil)
    }

    private func selectRelativeSession(_ delta: Int) {
        guard let session = activeTerminalSession, !session.tabs.isEmpty else { return }
        let count = session.tabs.count
        let index = ((session.selectedTabIndex + delta) % count + count) % count
        session.selectTab(at: index)
    }

    private func renameSession() {
        guard let session = activeTerminalSession,
              let current = session.selectedSessionName
        else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Session"
        alert.informativeText = "Use one lowercase word with letters only."
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = current
        field.setAccessibilityLabel("Session name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if case let .failure(error) = session.renameSelectedSession(to: field.stringValue) {
            let warning = NSAlert()
            warning.messageText = "That name cannot be used"
            warning.informativeText = error.message
            warning.addButton(withTitle: "OK")
            warning.runModal()
        }
    }

    private func goToDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if let session = self.activeTerminalSession {
                session.newTab(directory: url.path)
            } else {
                self.openWindow()
            }
        }
    }

    /// A second window starts its own daemon window instead of adopting the
    /// first one, so each window shows one session.
    @discardableResult
    private func openWindow() -> NSWindow {
        let newWindow = AppWindow.make(version: version)
        newWindow.backgroundColor = DesignTokens.Surface.window
        let hide = WindowHideDelegate()
        hide.onHide = { [weak self] _ in
            self?.windowMenuController?.refresh()
        }
        newWindow.delegate = hide
        extraHideDelegates[ObjectIdentifier(newWindow)] = hide
        extraWindows.append(newWindow)
        windowMenuController?.register(newWindow)

        do {
            let session = try TerminalWindowSession(forceNewWindow: true)
            session.attach(to: newWindow)
            extraSessions[ObjectIdentifier(newWindow)] = session
            session.start()
            applyChromeConfig(configStore?.config ?? .default)
            newWindow.makeFirstResponder(session.paneView)
        } catch {
            let container = NSView(frame: newWindow.contentLayoutRect)
            let overlay = TerminalStatusOverlay()
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.show(
                title: "daVinci could not open a terminal",
                detail: "The client library could not allocate a connection."
            )
            container.addSubview(overlay)
            newWindow.contentView = container
        }

        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return newWindow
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
        A window shows one session from the background daemon. Closing the \
        window hides it and keeps its shells running.

        Command-N opens a session, Shift-Command-N opens a window, Command-D \
        splits right, Command-Shift-D splits down, Command-K searches \
        everything, and Command-comma opens Settings. The full reference is \
        in docs/ in the daVinci repository.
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

    /// Runs a bound shortcut through the same path as its menu item, so a
    /// rebinding and the menu can never disagree about what an action does.
    private func run(_ action: ShortcutAction) {
        switch action {
        case .commandPalette: perform(.finder)
        case .settings: perform(.settings)
        case .help: perform(.help)
        case .checkForUpdates: perform(.checkForUpdates)
        case .newWindow: perform(.newWindow)
        case .closeWindow: perform(.closeWindow)
        case .minimizeWindow: activeWindow?.performMiniaturize(nil)
        case .toggleFullScreen: perform(.toggleFullScreen)
        case .newTab: perform(.newTab)
        case .closeSession: perform(.closeSession)
        case .renameSession: perform(.renameSession)
        case .nextTab: perform(.nextTab)
        case .previousTab: perform(.previousTab)
        case .goToDirectory: perform(.goToDirectory)
        case .addRemoteHost: perform(.addRemoteHost)
        case .reopenClosedPane: perform(.reopen)
        case .zoomPane: perform(.zoomPane)
        case .equalizePanes: perform(.equalizePanes)
        case .find: perform(.find)
        case .findNext:
            NSApp.sendAction(#selector(TerminalPaneView.findNext(_:)), to: nil, from: nil)
        case .findPrevious:
            NSApp.sendAction(#selector(TerminalPaneView.findPrevious(_:)), to: nil, from: nil)
        case .useSelectionForFind:
            NSApp.sendAction(#selector(TerminalPaneView.useSelectionForFind(_:)), to: nil, from: nil)
        case .increaseFontSize: perform(.increaseFont)
        case .decreaseFontSize: perform(.decreaseFont)
        case .resetFontSize: perform(.resetFont)
        case .splitRight, .splitDown, .closePane, .focusLeft, .focusRight, .focusUp, .focusDown,
             .focusNextPane, .focusPreviousPane, .resizeLeft, .resizeRight, .resizeUp, .resizeDown:
            NotificationCenter.default.post(name: .davinciShortcutAction, object: action)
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
            self?.run(action)
        }
        // Shortcuts act on terminal windows. In Settings or a sheet the chord
        // falls through to the menu and text fields, so Command-W closes the
        // window in front and typing in a field is never swallowed.
        dispatcher.isActive = { [weak self] in
            guard let self, let key = NSApp.keyWindow, key.attachedSheet == nil else { return false }
            return key === self.window || self.extraWindows.contains(key)
                || self.machines?.session(for: key) != nil
        }
        dispatcher.start()
        shortcuts = dispatcher
        FinderPanelController.shared.shortcuts = store.config.shortcuts
        if let menu = NSApp.mainMenu {
            MainMenuBuilder.applyShortcuts(store.config.shortcuts, to: menu)
        }
        store.onChange = { [weak self] config in
            NSApp.appearance = config.appearance.nsAppearance
            self?.shortcuts?.registry = config.shortcuts
            if let menu = NSApp.mainMenu {
                MainMenuBuilder.applyShortcuts(config.shortcuts, to: menu)
            }
            FinderPanelController.shared.shortcuts = config.shortcuts
            self?.settingsModel?.applyExternal(config)
            self?.applyChromeConfig(config)
        }
        store.onError = { [weak self] error in
            self?.settingsModel?.applyExternalError(error)
            guard let error else { return }
            // The line is the useful part. Never print setting values, which
            // may become passwords or tokens in a later format.
            FileHandle.standardError.write(Data("daVinci: config \(error.description)\n".utf8))
        }
        configStore = store
        settingsModel = SettingsModel(url: store.fileURL, config: store.config)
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
            self?.applyThemeToAllWindows(theme)
        }
        controller.start()
        themeController = controller
    }

    private func applyThemeToAllWindows(_ theme: SystemTheme) {
        for window in [window].compactMap({ $0 }) + extraWindows {
            apply(theme: theme, to: window)
        }
        for session in allSessions {
            session.apply(theme: theme)
        }
    }

    private func apply(theme: SystemTheme, to window: NSWindow) {
        // The window fills with the gap surface so a theme switch is one
        // redraw rather than a flash between two colours.
        window.backgroundColor = DesignTokens.Surface.window
        window.contentView?.needsDisplay = true
        terminalSession?.apply(theme: theme)
    }

    /// Push the current file values into the live window. A settings save and a
    /// hand edit both arrive here, so a theme or font change takes effect
    /// without reopening the app.
    private func applyChromeConfig(_ config: AppConfig) {
        restoration?.isEnabled = config.restoreWindowFrames
        for session in allSessions {
            session.apply(config: config, theme: themeController?.theme ?? .dark)
        }
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("daVinci: \(message)\n".utf8))
        exit(1)
    }
}
