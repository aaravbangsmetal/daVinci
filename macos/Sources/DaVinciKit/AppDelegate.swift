import AppKit
import CDavinci
import Darwin

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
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
            if !quitsAfterLaunch { session.start() }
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

        window.makeKeyAndOrderFront(nil)
        self.window = window
        startTheme(for: window)
        NSApp.activate()
        if !quitsAfterLaunch {
            window.makeFirstResponder(terminalSession?.paneView)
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

    private func startConfig() {
        let store = ConfigStore(url: ConfigFile.defaultURL())
        let dispatcher = ShortcutDispatcher(registry: store.config.shortcuts)
        dispatcher.handler = { action in
            NotificationCenter.default.post(name: .davinciShortcutAction, object: action)
        }
        dispatcher.start()
        shortcuts = dispatcher
        FinderPanelController.shared.shortcuts = store.config.shortcuts
        store.onChange = { [weak self] config in
            NSApp.appearance = config.appearance.nsAppearance
            self?.shortcuts?.registry = config.shortcuts
            FinderPanelController.shared.shortcuts = config.shortcuts
            self?.settingsWindow?.applyExternal(config)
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
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("daVinci: \(message)\n".utf8))
        exit(1)
    }
}
