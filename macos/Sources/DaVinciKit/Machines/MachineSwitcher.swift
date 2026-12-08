import AppKit

/// What the device menu does when a row is chosen. The switcher only carries
/// the command; `MachineWorkspaceController` owns every effect.
public enum MachineSwitcherCommand: Equatable, Sendable {
    case selectSession(windowID: WindowID, tabIndex: Int?)
    case addRemoteHost
    case connect(MachineID)
    case disconnect(MachineID)
    case connectHost(MachineHost)
}

/// One row in a device section. A row without a command is a quiet fact, such
/// as a connection state or an empty session list, and is never selectable.
public struct MachineSwitcherItem: Equatable, Sendable {
    public let title: String
    public let command: MachineSwitcherCommand?
    public let isChecked: Bool
    public let isEnabled: Bool

    public init(
        title: String,
        command: MachineSwitcherCommand? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true
    ) {
        self.title = title
        self.command = command
        self.isChecked = isChecked
        self.isEnabled = isEnabled
    }
}

/// A device and its rows. A nil title is the trailing action group, which has
/// no heading of its own.
public struct MachineSwitcherSection: Equatable, Sendable {
    public let title: String?
    public let items: [MachineSwitcherItem]

    public init(title: String?, items: [MachineSwitcherItem]) {
        self.title = title
        self.items = items
    }
}

/// One machine as the menu shows it. Building this separately from AppKit
/// keeps the grouping and checkmark rules testable without a window.
public struct MachineSwitcherDevice: Equatable, Sendable {
    public let id: MachineID
    public let displayName: String
    public let state: MachineConnectionState
    public let isLocal: Bool
    public let host: MachineHost?
    public let sessions: [MachineSessionSummary]

    public init(
        id: MachineID,
        displayName: String,
        state: MachineConnectionState,
        isLocal: Bool,
        host: MachineHost?,
        sessions: [MachineSessionSummary]
    ) {
        self.id = id
        self.displayName = displayName
        self.state = state
        self.isLocal = isLocal
        self.host = host
        self.sessions = sessions
    }
}

/// The menu's rows before they become `NSMenuItem`s. The current device comes
/// first, each machine keeps one section, and only the selected tab of the
/// current window carries the checkmark.
public enum MachineSwitcherModel {
    public static let noSessionsTitle = "No Sessions"
    public static let savedHostsTitle = "Saved Hosts"
    public static let addRemoteHostTitle = "Add Remote Host\u{2026}"

    public static func sections(
        currentMachine: MachineID,
        devices: [MachineSwitcherDevice],
        savedHosts: [MachineHost],
        currentWindow: WindowID?
    ) -> [MachineSwitcherSection] {
        var ordered: [MachineSwitcherDevice] = []
        if let current = devices.first(where: { $0.id == currentMachine }) {
            ordered.append(current)
        }
        ordered.append(contentsOf: devices.filter { $0.id != currentMachine })

        var sections = ordered.map { device in
            MachineSwitcherSection(
                title: device.displayName,
                items: items(for: device, currentMachine: currentMachine, currentWindow: currentWindow)
            )
        }

        let openHosts = Set(devices.compactMap(\.host))
        let availableHosts = savedHosts.filter { !openHosts.contains($0) }
        if !availableHosts.isEmpty {
            sections.append(
                MachineSwitcherSection(
                    title: savedHostsTitle,
                    items: availableHosts.map { host in
                        MachineSwitcherItem(
                            title: host.displayName,
                            command: .connectHost(host)
                        )
                    }
                )
            )
        }

        var actions = [
            MachineSwitcherItem(title: addRemoteHostTitle, command: .addRemoteHost),
        ]
        if let current = ordered.first(where: { $0.id == currentMachine }), !current.isLocal {
            if case .disconnected = current.state {
                actions.append(
                    MachineSwitcherItem(title: "Connect", command: .connect(current.id))
                )
            } else {
                actions.append(
                    MachineSwitcherItem(title: "Disconnect", command: .disconnect(current.id))
                )
            }
        }
        sections.append(MachineSwitcherSection(title: nil, items: actions))
        return sections
    }

    private static func items(
        for device: MachineSwitcherDevice,
        currentMachine: MachineID,
        currentWindow: WindowID?
    ) -> [MachineSwitcherItem] {
        var items: [MachineSwitcherItem] = []
        if device.state != .connected {
            items.append(
                MachineSwitcherItem(title: device.state.label, isEnabled: false)
            )
        }

        if device.sessions.isEmpty {
            items.append(
                MachineSwitcherItem(title: noSessionsTitle, isEnabled: false)
            )
            if !device.isLocal, case .disconnected = device.state, device.id != currentMachine {
                items.append(
                    MachineSwitcherItem(title: "Connect", command: .connect(device.id))
                )
            }
        } else {
            for session in device.sessions {
                let isCurrent = session.windowID == currentWindow && session.isSelected
                items.append(
                    MachineSwitcherItem(
                        title: session.title,
                        command: .selectSession(
                            windowID: session.windowID,
                            tabIndex: session.tabIndex
                        ),
                        isChecked: isCurrent
                    )
                )
            }
        }
        return items
    }
}

/// The title bar's device control. A small pull-down button shows the window's
/// machine and its connection dot; its menu is rebuilt from the workspace's
/// live window registry in `menuNeedsUpdate`, so it never polls. The control
/// is a public `NSTitlebarAccessoryViewController`, and AppKit keeps every
/// standard window button where it put it.
@MainActor
public final class MachineSwitcher: NSObject, NSMenuDelegate {
    /// Commands travel through the menu item's represented object; the enum
    /// itself is not an `NSObject`.
    private final class CommandBox: NSObject {
        let command: MachineSwitcherCommand

        init(_ command: MachineSwitcherCommand) {
            self.command = command
        }
    }

    private weak var window: NSWindow?
    private weak var controller: MachineWorkspaceController?
    private let button: NSPopUpButton
    private let titleItem: NSMenuItem
    private let menu: NSMenu
    public let accessory: NSTitlebarAccessoryViewController

    public init(window: NSWindow, controller: MachineWorkspaceController) {
        self.window = window
        self.controller = controller
        self.button = NSPopUpButton(frame: .zero, pullsDown: true)
        self.menu = NSMenu(title: "Device")
        self.titleItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        self.accessory = NSTitlebarAccessoryViewController()
        super.init()

        titleItem.image = nil
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.delegate = self
        menu.autoenablesItems = false

        button.menu = menu
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.imagePosition = .imageLeading
        button.focusRingType = .default
        button.cell?.lineBreakMode = .byTruncatingTail
        button.setAccessibilityIdentifier("device.switcher")
        button.setAccessibilityLabel("Device")
        button.setAccessibilityHelp("Shows this device and its sessions")

        accessory.view = button
        accessory.layoutAttribute = .trailing

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(workspaceChanged(_:)),
            name: MachineWorkspaceController.didChangeNotification,
            object: controller
        )
        refresh()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Take the control out of the title bar. The window keeps AppKit's
    /// buttons; only this accessory leaves.
    public func detach() {
        NotificationCenter.default.removeObserver(
            self,
            name: MachineWorkspaceController.didChangeNotification,
            object: controller
        )
        if let window,
           let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
            window.removeTitlebarAccessoryViewController(at: index)
        }
    }

    /// Update the button's name, dot and accessibility value without opening
    /// the menu. The controller calls this through its change notification.
    public func refresh() {
        guard let controller, let window else { return }
        let machine = controller.machine(for: window)
        let dot = statusImage(for: machine.state)
        titleItem.title = machine.displayName
        titleItem.image = dot
        button.image = dot
        button.setAccessibilityValue("\(machine.displayName), \(machine.state.label)")
        button.toolTip = "\(machine.displayName) \u{2014} \(machine.state.label)"
        resizeButton()
    }

    /// A title bar accessory is frame-sized. Size to the title and cap the
    /// width so a long host name truncates instead of crowding the window.
    private func resizeButton() {
        button.sizeToFit()
        button.frame.size.width = min(
            button.frame.width,
            DesignTokens.Size.deviceSwitcherMaxWidth
        )
    }

    /// Rebuild the menu immediately before it opens. The first item is the
    /// pull-down button's own title and stays hidden by AppKit.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        refresh()
        while menu.items.count > 1 {
            menu.removeItem(at: menu.items.count - 1)
        }

        var needsSeparator = false
        for section in sections() {
            if needsSeparator {
                menu.addItem(.separator())
            }
            if let title = section.title {
                menu.addItem(.sectionHeader(title: title))
            }
            for item in section.items {
                menu.addItem(menuItem(for: item))
            }
            needsSeparator = true
        }
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        refresh()
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        switch box.command {
        case let .selectSession(windowID, tabIndex):
            controller?.selectSession(windowID: windowID, tabIndex: tabIndex)
        case .addRemoteHost:
            controller?.addRemoteHost(from: window)
        case let .connect(machine):
            controller?.connect(machine)
        case let .disconnect(machine):
            controller?.disconnect(machine)
        case let .connectHost(host):
            controller?.connect(to: host)
        }
        refresh()
    }

    private func sections() -> [MachineSwitcherSection] {
        guard let controller, let window else { return [] }
        let current = controller.machine(for: window)
        let devices = controller.machinesInOrder.map { machine in
            MachineSwitcherDevice(
                id: machine.id,
                displayName: machine.displayName,
                state: machine.state,
                isLocal: machine.isLocal,
                host: machine.host,
                sessions: controller.sessions(for: machine.id)
            )
        }
        return MachineSwitcherModel.sections(
            currentMachine: current.id,
            devices: devices,
            savedHosts: controller.savedRemoteHosts(),
            currentWindow: controller.windowID(for: window)
        )
    }

    private func menuItem(for item: MachineSwitcherItem) -> NSMenuItem {
        let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        if let command = item.command {
            menuItem.action = #selector(performCommand(_:))
            menuItem.target = self
            menuItem.representedObject = CommandBox(command)
            menuItem.isEnabled = item.isEnabled
        } else {
            menuItem.isEnabled = false
        }
        menuItem.state = item.isChecked ? .on : .off
        return menuItem
    }

    private func statusImage(for state: MachineConnectionState) -> NSImage? {
        let color = statusColor(for: state)
        let configuration = NSImage.SymbolConfiguration(
            pointSize: DesignTokens.Size.settingsStatusDot,
            weight: .regular
        ).applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(
            systemSymbolName: "circle.fill",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration)
    }

    private func statusColor(for state: MachineConnectionState) -> NSColor {
        switch state {
        case .connected:
            DesignTokens.Color.settingsStatusConnected
        case .connecting, .reconnecting, .suspended:
            DesignTokens.Color.settingsStatusConnecting
        case .disconnected:
            DesignTokens.Color.settingsStatusFailed
        }
    }
}
