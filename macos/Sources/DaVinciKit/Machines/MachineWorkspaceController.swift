import AppKit
import Foundation

/// One selectable session in the title bar's device menu. A window with one
/// session has no tab index; a window showing several daemon tabs carries the
/// index so the menu can select the exact one.
public struct MachineSessionSummary: Equatable, Sendable {
    public let machine: MachineID
    public let windowID: WindowID
    public let title: String
    public let tabIndex: Int?
    public let isSelected: Bool
    public let isVisible: Bool

    public init(
        machine: MachineID,
        windowID: WindowID,
        title: String,
        tabIndex: Int?,
        isSelected: Bool,
        isVisible: Bool
    ) {
        self.machine = machine
        self.windowID = windowID
        self.title = title
        self.tabIndex = tabIndex
        self.isSelected = isSelected
        self.isVisible = isVisible
    }
}

/// Owns the app's machines and the windows bound to them. The ⌘K panel asks
/// this controller for rows and hands the chosen action back to it.
@MainActor
public final class MachineWorkspaceController: NSObject, FinderSource {
    /// Posted after any change the device switcher shows: a window bound or
    /// released, a machine state or a saved host. No view polls.
    public static let didChangeNotification = Notification.Name(
        "DaVinciMachineWorkspaceDidChange"
    )

    public private(set) var workspace: MachineWorkspace
    private let version: String
    private weak var windowMenu: WindowMenuController?
    private var bindings: [ObjectIdentifier: (window: WindowID, machine: MachineID, title: String)] = [:]
    private var windows: [MachineID: [NSWindow]] = [:]
    private var hideDelegates: [ObjectIdentifier: WindowHideDelegate] = [:]
    /// One session per window. Keeping it here is what lets the terminal keep
    /// drawing after the local variable that opened the window goes away.
    private var sessions: [ObjectIdentifier: TerminalWindowSession] = [:]
    private var switchers: [ObjectIdentifier: MachineSwitcher] = [:]
    /// The app shell owns the first local session and any extra local windows,
    /// so it lends them to the device menu instead of duplicating the registry.
    public var windowSession: ((NSWindow) -> TerminalWindowSession?)?

    public init(version: String, windowMenu: WindowMenuController?) {
        self.version = version
        self.workspace = MachineWorkspace()
        self.windowMenu = windowMenu
        super.init()
    }

    // MARK: - Remote hosts

    /// File › Add Remote Host… opens the quick-connect panel. Connecting
    /// saves the host so it appears below the field next time.
    public func addRemoteHost(from parent: NSWindow?) {
        QuickConnectPanel.present(from: parent) { [weak self] machine in
            SavedMachineStore.save(machine)
            self?.notifyChanged()
            self?.connect(to: machine.host)
        }
    }

    public var localMachineID: MachineID { workspace.localMachineID }

    /// The session that owns a window. Remote sessions live here; the app
    /// shell lends its local sessions so tab commands and the device menu act
    /// on the key window whichever machine it belongs to.
    public func session(for window: NSWindow) -> TerminalWindowSession? {
        sessions[ObjectIdentifier(window)] ?? windowSession?(window)
    }

    /// Read-only machines in workspace order, with This Mac first.
    public var machinesInOrder: [Machine] {
        workspace.order.compactMap { workspace.machine($0) }
    }

    /// The machine a window belongs to, or This Mac before the first bind.
    public func machine(for window: NSWindow) -> Machine {
        guard let binding = bindings[ObjectIdentifier(window)],
              let machine = workspace.machine(binding.machine)
        else {
            return workspace.machine(localMachineID)
                ?? Machine(id: localMachineID, host: nil, state: .connected)
        }
        return machine
    }

    public func windowID(for window: NSWindow) -> WindowID? {
        bindings[ObjectIdentifier(window)]?.window
    }

    /// Every session the device menu can show for a machine, in window order.
    /// A window with several daemon tabs contributes one row per tab.
    public func sessions(for machine: MachineID) -> [MachineSessionSummary] {
        (windows[machine] ?? []).flatMap { window -> [MachineSessionSummary] in
            guard let windowID = bindings[ObjectIdentifier(window)]?.window else { return [] }
            if let session = session(for: window), !session.sessionNames.isEmpty {
                let selected = session.selectedTabIndex
                return session.sessionNames.enumerated().map { index, name in
                    MachineSessionSummary(
                        machine: machine,
                        windowID: windowID,
                        title: name,
                        tabIndex: index,
                        isSelected: index == selected,
                        isVisible: window.isVisible
                    )
                }
            }
            return [
                MachineSessionSummary(
                    machine: machine,
                    windowID: windowID,
                    title: window.title.isEmpty ? "Session" : window.title,
                    tabIndex: nil,
                    isSelected: true,
                    isVisible: window.isVisible
                ),
            ]
        }
    }

    /// Bring a session forward from the device menu. Selecting a tab only
    /// chooses a daemon tab in its existing window; no program restarts.
    @discardableResult
    public func selectSession(windowID: WindowID, tabIndex: Int?) -> Bool {
        guard let window = window(with: windowID) else { return false }
        if let tabIndex, let session = session(for: window) {
            session.selectTab(at: tabIndex)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        windowMenu?.refresh()
        return true
    }

    /// A saved host is shown until a machine is open for it.
    public func savedRemoteHosts() -> [MachineHost] {
        SavedMachineStore.load().map(\.host)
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
        return openWindow(for: machineID, host: host)
    }

    /// Reconnect a known remote machine from the device menu. Its daemon kept
    /// the programs; this opens a fresh attachment window for the machine.
    @discardableResult
    public func connect(_ machine: MachineID) -> NSWindow? {
        guard let host = workspace.machine(machine)?.host else { return nil }
        if let existing = windows[machine]?.first {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return existing
        }
        setState(.connecting(attempt: 1), for: machine)
        return openWindow(for: machine, host: host)
    }

    /// Leave a remote machine without ending its programs. Its windows are
    /// released, which closes the client transport; the daemon on the other
    /// machine keeps running. The machine stays in the menu so it can be
    /// connected again.
    public func disconnect(_ machine: MachineID) {
        guard machine != workspace.localMachineID,
              let value = workspace.machine(machine),
              !value.isLocal
        else { return }
        for window in windows[machine] ?? [] {
            release(window)
        }
        windows.removeValue(forKey: machine)
        setState(.disconnected(reason: .closed), for: machine)
        notifyChanged()
    }

    private func openWindow(for machine: MachineID, host: MachineHost) -> NSWindow {
        let window = AppWindow.make(version: version)
        let windowID = register(window, machine: machine, title: "")
        window.title = workspace.title(tabTitle: "", for: windowID)

        do {
            let session = try TerminalWindowSession(endpoint: .remote(host))
            session.onConnectionStateChange = { [weak self] state in
                self?.setState(state, for: machine)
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
            setState(.disconnected(reason: .network), for: machine)
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        notifyChanged()
        return window
    }

    private func release(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        switchers.removeValue(forKey: key)?.detach()
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        bindings.removeValue(forKey: key)
        hideDelegates.removeValue(forKey: key)
        sessions.removeValue(forKey: key)
        windowMenu?.refresh()
    }

    private func window(with id: WindowID) -> NSWindow? {
        windows.values.joined().first { window in
            bindings[ObjectIdentifier(window)]?.window == id
        }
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
            // The session owns the name once it has one; the machine title is
            // only the fallback while a window is still empty.
            let tabTitle = session(for: window)?.selectedSessionName ?? binding.title
            window.title = workspace.title(tabTitle: tabTitle, for: binding.window)
        }
        notifyChanged()
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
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
            let anchor = NSApp.mainWindow ?? NSApp.keyWindow
            QuickConnectPanel.present(from: anchor) { [weak self] machine in
                SavedMachineStore.save(machine)
                self?.connect(to: machine.host)
            }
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
        let key = ObjectIdentifier(window)
        let windowID = bindings[key]?.window ?? WindowID()
        try? workspace.bind(window: windowID, to: machine)
        bindings[key] = (windowID, machine, title)
        if !(windows[machine] ?? []).contains(where: { $0 === window }) {
            windows[machine, default: []].append(window)
        }

        let hide = WindowHideDelegate()
        hide.onHide = { [weak self] _ in
            self?.windowMenu?.refresh()
        }
        window.delegate = hide
        hideDelegates[key] = hide
        windowMenu?.register(window)

        if switchers[key] == nil {
            let switcher = MachineSwitcher(window: window, controller: self)
            window.addTitlebarAccessoryViewController(switcher.accessory)
            switchers[key] = switcher
        }
        notifyChanged()
        return windowID
    }
}
