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
    }

    // MARK: - Remote hosts

    /// Ask for one SSH destination and open a window bound to it. This is the
    /// File > Add Remote Host… path now that the window has no toolbar.
    public func addRemoteHost(from parent: NSWindow?) {
        AddSSHHostSheet.present(on: parent) { [weak self] machine in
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
