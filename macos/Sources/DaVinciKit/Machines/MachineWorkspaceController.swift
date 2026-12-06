import AppKit
import Foundation

/// Asks for one SSH destination. The field accepts exactly what the system
/// `ssh` accepts as a destination; nothing is passed through a shell.
@MainActor
public enum MachineHostPrompt {
    public static func present(from parent: NSWindow?) -> MachineHost? {
        let alert = NSAlert()
        alert.messageText = "Connect to a Machine"
        alert.informativeText = "Type user@host. The other Mac needs Remote Login enabled."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "user@host"
        field.setAccessibilityLabel("SSH host")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return MachineHost(rawValue: value)
    }
}

/// Owns the app's machines and the windows bound to them. The ⌘K panel asks
/// this controller for rows and hands the chosen action back to it.
@MainActor
public final class MachineWorkspaceController: NSObject, FinderSource {
    public private(set) var workspace: MachineWorkspace
    private let version: String
    private weak var windowMenu: WindowMenuController?
    private var bindings: [ObjectIdentifier: (window: WindowID, machine: MachineID, title: String)] = [:]
    private var windows: [MachineID: [NSWindow]] = [:]
    private var hideDelegates: [ObjectIdentifier: WindowHideDelegate] = [:]
    /// One session per window. Keeping it here is what lets the terminal keep
    /// drawing after the local variable that opened the window goes away.
    private var sessions: [ObjectIdentifier: TerminalWindowSession] = [:]

    public init(version: String, windowMenu: WindowMenuController?) {
        self.version = version
        self.workspace = MachineWorkspace()
        self.windowMenu = windowMenu
        super.init()
        TabStripView.identityMenuProvider = { [weak self] strip in
            self?.machineMenu(for: strip)
        }
    }

    // MARK: - Title-bar machine menu

    /// The menu behind the title bar's machine indicator: this Mac, every
    /// saved or connected SSH machine, then "Add SSH Host…".
    public func machineMenu(for strip: TabStripView) -> NSMenu {
        let current = strip.window.flatMap { bindings[ObjectIdentifier($0)]?.machine }
            ?? workspace.localMachineID
        let menu = NSMenu(title: "Machines")
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Machines"))

        let local = NSMenuItem(
            title: TabStripView.localMachineName,
            action: #selector(focusLocalMachine(_:)),
            keyEquivalent: ""
        )
        local.target = self
        local.image = Self.menuSymbol(TabStripView.localMachineSymbolName)
        local.state = current == workspace.localMachineID ? .on : .off
        menu.addItem(local)

        var hosts: [MachineHost] = SavedMachineStore.load().map(\.host)
        for machine in workspace.remoteMachines {
            if let host = machine.host, !hosts.contains(host) { hosts.append(host) }
        }
        let connected = Dictionary(
            workspace.remoteMachines.compactMap { machine in machine.host.map { ($0, machine) } },
            uniquingKeysWith: { first, _ in first }
        )
        for host in hosts {
            let item = NSMenuItem(
                title: host.user.map { "\($0)@\(host.displayName)" } ?? host.displayName,
                action: #selector(connectMachine(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = host.rawValue
            item.image = Self.menuSymbol("server.rack")
            if let machine = connected[host] {
                item.state = machine.id == current ? .on : .off
                if !machine.state.acceptsInput {
                    item.toolTip = machine.state.label
                    if #available(macOS 14.4, *) { item.subtitle = machine.state.label }
                }
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let add = NSMenuItem(
            title: "Add SSH Host…",
            action: #selector(addSSHHost(_:)),
            keyEquivalent: ""
        )
        add.target = self
        add.image = Self.menuSymbol("plus")
        menu.addItem(add)
        return menu
    }

    private static func menuSymbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    @objc private func focusLocalMachine(_ sender: NSMenuItem) {
        guard let window = windows[workspace.localMachineID]?.first(where: { $0.isVisible })
            ?? windows[workspace.localMachineID]?.first
        else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func connectMachine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let host = MachineHost(rawValue: raw)
        else { return }
        connect(to: host)
    }

    @objc private func addSSHHost(_ sender: NSMenuItem) {
        AddSSHHostSheet.present(on: NSApp.keyWindow) { [weak self] machine in
            guard let machine else { return }
            SavedMachineStore.save(machine)
            self?.connect(to: machine.host)
        }
    }

    public var localMachineID: MachineID { workspace.localMachineID }

    /// The session that owns a window opened for a remote machine. Menu tab
    /// commands use it so they act on the key window, not only the local one.
    public func session(for window: NSWindow) -> TerminalWindowSession? {
        sessions[ObjectIdentifier(window)]
    }

    /// Take ownership of a window created by the app shell. The initial
    /// window belongs to this Mac.
    public func adopt(_ window: NSWindow, machine: MachineID? = nil) {
        let id = machine ?? workspace.localMachineID
        let windowID = register(window, machine: id, title: window.title)
        window.title = workspace.title(tabTitle: window.title, for: windowID)
    }

    /// Connect from ⌘K, or reuse the machine if this host is already known.
    @discardableResult
    public func connect(to host: MachineHost) -> NSWindow {
        let machineID = workspace.connect(to: host)
        if let existing = windows[machineID]?.first {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return existing
        }

        let window = AppWindow.make(version: version)
        let windowID = register(window, machine: machineID, title: "Terminal")
        window.title = workspace.title(tabTitle: "Terminal", for: windowID)

        do {
            let session = try TerminalWindowSession(endpoint: .remote(host))
            session.onConnectionStateChange = { [weak self] state in
                self?.setState(state, for: machineID)
            }
            session.attach(to: window)
            session.tabStripView.identityTitle = host.displayName
            session.tabStripView.identityIsRemote = true
            sessions[ObjectIdentifier(window)] = session
            session.start()
        } catch {
            let overlay = TerminalStatusOverlay()
            overlay.frame = window.contentLayoutRect
            overlay.autoresizingMask = [.width, .height]
            overlay.show(
                title: "The remote terminal could not open",
                detail: "The client library could not allocate a connection for this machine."
            )
            let container = NSView(frame: window.contentLayoutRect)
            overlay.frame = container.bounds
            container.addSubview(overlay)
            window.contentView = container
            setState(.disconnected(reason: .network), for: machineID)
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return window
    }

    /// The Window menu groups hidden windows with this label.
    public func machineLabel(for window: NSWindow) -> String? {
        guard let binding = bindings[ObjectIdentifier(window)] else { return nil }
        return workspace.machine(binding.machine)?.displayName
    }

    public func setState(_ state: MachineConnectionState, for machine: MachineID) {
        workspace.setState(state, for: machine)
        for window in windows[machine] ?? [] {
            guard let binding = bindings[ObjectIdentifier(window)] else { continue }
            window.title = workspace.title(tabTitle: binding.title, for: binding.window)
        }
    }

    // MARK: - FinderSource

    public func finderItems() -> [FinderItem] {
        let hidden = windowMenu?.hiddenWindows ?? []
        var entries: [HiddenWindowEntry] = []
        for window in hidden {
            guard let binding = bindings[ObjectIdentifier(window)] else { continue }
            entries.append(
                HiddenWindowEntry(
                    id: binding.window,
                    title: window.title,
                    isFullScreen: window.styleMask.contains(.fullScreen)
                )
            )
        }
        return [FinderItem.connectMachinePrompt()]
            + workspace.finderItems(hiddenWindows: entries)
            + FinderCommandCatalog.items
    }

    public func performFinderAction(_ action: FinderAction) -> Bool {
        switch action {
        case .promptConnectMachine:
            guard let host = MachineHostPrompt.present(from: NSApp.keyWindow) else { return false }
            _ = connect(to: host)
            return true
        case let .connectMachine(host):
            _ = connect(to: host)
            return true
        case let .focusMachine(machine):
            guard let window = windows[machine]?.first else { return false }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return true
        case let .showHiddenWindow(id):
            guard let window = windows.values.joined().first(where: { window in
                bindings[ObjectIdentifier(window)]?.window.rawValue == id
            }) else { return false }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            windowMenu?.refresh()
            return true
        case .focusPane, .selectTab, .openDirectory, .runCommand:
            return false
        }
    }

    // MARK: - Windows

    private func register(_ window: NSWindow, machine: MachineID, title: String) -> WindowID {
        let windowID = bindings[ObjectIdentifier(window)]?.window ?? WindowID()
        try? workspace.bind(window: windowID, to: machine)
        bindings[ObjectIdentifier(window)] = (windowID, machine, title)
        windows[machine, default: []].append(window)

        let hide = WindowHideDelegate()
        hide.onHide = { [weak self] _ in
            self?.windowMenu?.refresh()
        }
        window.delegate = hide
        hideDelegates[ObjectIdentifier(window)] = hide
        windowMenu?.register(window)
        return windowID
    }
}
