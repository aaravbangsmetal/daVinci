import Foundation

/// What a File › Sessions row does when chosen. The model only carries the
/// command; `MachineWorkspaceController` owns every effect.
public enum MachineMenuCommand: Equatable, Sendable {
    case selectSession(windowID: WindowID, tabIndex: Int?)
    case addRemoteHost
    case connect(MachineID)
    case disconnect(MachineID)
    case connectHost(MachineHost)
}

/// One row in a machine section. A row without a command is a quiet fact, such
/// as a connection state or an empty session list, and is never selectable.
public struct MachineMenuItem: Equatable, Sendable {
    public let title: String
    public let command: MachineMenuCommand?
    public let isChecked: Bool
    public let isEnabled: Bool

    public init(
        title: String,
        command: MachineMenuCommand? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true
    ) {
        self.title = title
        self.command = command
        self.isChecked = isChecked
        self.isEnabled = isEnabled
    }
}

/// A machine and its rows. A nil title is the trailing action group, which has
/// no heading of its own.
public struct MachineMenuSection: Equatable, Sendable {
    public let title: String?
    public let items: [MachineMenuItem]

    public init(title: String?, items: [MachineMenuItem]) {
        self.title = title
        self.items = items
    }
}

/// One machine as the menu shows it. Building this separately from AppKit
/// keeps the grouping and checkmark rules testable without a window.
public struct MachineMenuDevice: Equatable, Sendable {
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

/// The File › Sessions rows before they become `NSMenuItem`s. The current
/// machine comes first, each machine keeps one section, and only the selected
/// tab of the current window carries the checkmark.
public enum MachineMenuModel {
    public static let noSessionsTitle = "No Sessions"
    public static let savedHostsTitle = "Saved Hosts"
    public static let addRemoteHostTitle = "Add Remote Host\u{2026}"
    public static let connectTitle = "Connect"
    public static let disconnectTitle = "Disconnect"

    public static func sections(
        currentMachine: MachineID,
        devices: [MachineMenuDevice],
        savedHosts: [MachineHost],
        currentWindow: WindowID?
    ) -> [MachineMenuSection] {
        var ordered: [MachineMenuDevice] = []
        if let current = devices.first(where: { $0.id == currentMachine }) {
            ordered.append(current)
        }
        ordered.append(contentsOf: devices.filter { $0.id != currentMachine })

        var sections = ordered.map { device in
            MachineMenuSection(
                title: device.displayName,
                items: items(for: device, currentWindow: currentWindow)
            )
        }

        let openHosts = Set(devices.compactMap(\.host))
        let availableHosts = savedHosts.filter { !openHosts.contains($0) }
        if !availableHosts.isEmpty {
            sections.append(
                MachineMenuSection(
                    title: savedHostsTitle,
                    items: availableHosts.map { host in
                        MachineMenuItem(
                            title: host.displayName,
                            command: .connectHost(host)
                        )
                    }
                )
            )
        }

        sections.append(
            MachineMenuSection(
                title: nil,
                items: [
                    MachineMenuItem(title: addRemoteHostTitle, command: .addRemoteHost),
                ]
            )
        )
        return sections
    }

    private static func items(
        for device: MachineMenuDevice,
        currentWindow: WindowID?
    ) -> [MachineMenuItem] {
        var items: [MachineMenuItem] = []
        if device.state != .connected {
            items.append(
                MachineMenuItem(title: device.state.label, isEnabled: false)
            )
        }

        if device.sessions.isEmpty {
            items.append(
                MachineMenuItem(title: noSessionsTitle, isEnabled: false)
            )
        } else {
            for session in device.sessions {
                let isCurrent = session.windowID == currentWindow && session.isSelected
                items.append(
                    MachineMenuItem(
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

        guard !device.isLocal else { return items }
        switch device.state {
        case .disconnected:
            items.append(
                MachineMenuItem(title: connectTitle, command: .connect(device.id))
            )
        default:
            items.append(
                MachineMenuItem(title: disconnectTitle, command: .disconnect(device.id))
            )
        }
        return items
    }
}
