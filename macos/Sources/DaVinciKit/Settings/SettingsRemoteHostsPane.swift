import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Remote Hosts: the saved SSH hosts in file order, their live connection
/// state, and the one add/connect surface. Every row reads the real
/// `machines.toml` list and the app's machine controller; no host is shown
/// that the app cannot reach.
struct MachinesPane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    @StateObject private var list = MachineListModel()
    @StateObject private var agentStatus = SSHAgentStatusModel()
    @State private var editing: SavedMachine?
    @State private var duplicating: SavedMachine?
    @State private var dragging: MachineHost?

    private let refresh = Timer.publish(
        every: MachineListModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .machines)
    }

    private var showsHosts: Bool {
        guard filter.isActive else { return true }
        if filter.showsRow(["remote host", "host", "ssh", "connect", "connection", "hosts"]) {
            return true
        }
        return list.machines.contains {
            filter.showsRow([$0.host.rawValue, $0.host.displayName])
        }
    }

    private var showsSSH: Bool { filter.shows(.sshAgent) }

    private var agentBinding: Binding<SSHAgentChoice> {
        Binding(
            get: { model.sshAgent },
            set: { choice in
                if choice == .custom {
                    SSHAgentEnvironment.chooseSocket(startingAt: model.sshAgentSocket) { path in
                        model.sshAgentSocket = path
                        model.sshAgent = .custom
                        model.commitSSHAgent()
                    }
                } else {
                    model.sshAgent = choice
                    model.commitSSHAgent()
                }
            }
        )
    }

    var body: some View {
        SettingsForm(model: model) {
            if showsHosts {
                hostsSection
            }
            if showsSSH {
                sshSection
            }
            if filter.filtersControls, !showsHosts, !showsSSH {
                SettingsNoMatches(query: query)
            }
        }
        .onAppear {
            list.workspace = FinderPanelController.shared.source as? MachineWorkspaceController
            list.reload()
        }
        .onReceive(refresh) { _ in
            list.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            list.reload()
        }
        .task(id: "\(model.sshAgent.rawValue)|\(model.sshAgentSocket)") {
            await agentStatus.refresh(
                choice: model.sshAgent,
                socket: model.sshAgentSocket
            )
        }
        .sheet(item: $editing) { machine in
            RemoteHostEditSheet(
                original: machine,
                mode: .edit,
                conflicts: { conflicts($0, ignoring: machine) },
                onSave: { replacement in
                    list.update(machine, to: replacement)
                    editing = nil
                },
                onCancel: { editing = nil }
            )
        }
        .sheet(item: $duplicating) { machine in
            RemoteHostEditSheet(
                original: machine,
                mode: .duplicate,
                conflicts: { conflicts($0, ignoring: nil) },
                onSave: { copy in
                    list.add(copy)
                    duplicating = nil
                },
                onCancel: { duplicating = nil }
            )
        }
    }

    @ViewBuilder private var hostsSection: some View {
        if list.machines.isEmpty {
            Section {
                SettingsEmptyState(
                    symbol: "globe",
                    title: "No remote hosts",
                    caption: "Add a host you reach over SSH.",
                    actionTitle: "Add Remote Host\u{2026}",
                    action: addHost
                )
            } footer: {
                if let error = list.error {
                    SettingsFooterNote(error, icon: "exclamationmark.triangle.fill")
                }
            }
        } else {
            Section {
                ForEach(list.machines) { machine in
                    row(for: machine)
                }
            } footer: {
                VStack(alignment: .trailing, spacing: DesignTokens.Space.s) {
                    if let error = list.error {
                        SettingsFooterNote(error, icon: "exclamationmark.triangle.fill")
                    }
                    HStack {
                        Spacer()
                        Button("Add Remote Host\u{2026}", action: addHost)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.regular)
                    }
                }
            }
        }
    }

    private func row(for machine: SavedMachine) -> some View {
        RemoteHostRow(
            machine: machine,
            status: list.status(for: machine.host),
            lastConnected: list.lastConnected[machine.host],
            connect: {
                if list.status(for: machine.host).isConnected {
                    list.disconnect(machine)
                } else {
                    list.connect(machine)
                }
            },
            edit: { editing = machine },
            duplicate: { duplicating = machine },
            remove: { confirmRemoval(machine) },
            startDrag: { dragging = machine.host },
            drop: { host, after in
                list.move(host, relativeTo: machine.host, after: after)
                dragging = nil
            },
            dragging: dragging
        )
    }

    @ViewBuilder private var sshSection: some View {
        SettingsSection("SSH") {
            SettingsControlRow(
                title: "SSH agent",
                detail: "Where ssh finds keys for ssh:// hosts."
            ) {
                HStack(spacing: DesignTokens.Space.s) {
                    if model.sshAgent == .custom {
                        Button("Choose\u{2026}") {
                            SSHAgentEnvironment.chooseSocket(
                                startingAt: model.sshAgentSocket
                            ) { path in
                                model.sshAgentSocket = path
                                model.commitSSHAgent()
                            }
                        }
                        .buttonBorderShape(.capsule)
                    }
                    Picker("SSH agent", selection: agentBinding) {
                        Text("System").tag(SSHAgentChoice.system)
                        Text("None").tag(SSHAgentChoice.none)
                        Text("Custom").tag(SSHAgentChoice.custom)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }
        } footer: {
            SettingsFooterNote(agentStatus.footnote, icon: "info.circle")
        }
    }

    private func addHost() {
        list.addRemoteHost(from: NSApp.keyWindow)
    }

    private func conflicts(_ machine: SavedMachine, ignoring original: SavedMachine?) -> Bool {
        list.machines.contains {
            $0.host == machine.host && $0 != original
        }
    }

    private func confirmRemoval(_ machine: SavedMachine) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            list.remove(machine.host)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Remove Remote Host?"
        alert.informativeText =
            "The saved host is removed. A window that is already connected keeps running."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                list.remove(machine.host)
            }
        }
    }
}

/// One saved host: the drag handle, the globe with its live dot, the address
/// and status, and the one action its state offers.
private struct RemoteHostRow: View {
    let machine: SavedMachine
    let status: RemoteHostStatus
    let lastConnected: Date?
    let connect: () -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let remove: () -> Void
    let startDrag: () -> Void
    let drop: (MachineHost, Bool) -> Void
    let dragging: MachineHost?

    var body: some View {
        HStack(spacing: DesignTokens.Space.l) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: DesignTokens.SettingsRemoteHosts.dragSymbol))
                .foregroundStyle(.tertiary)
                .contentShape(Rectangle())
                .onDrag {
                    startDrag()
                    return NSItemProvider(object: machine.host.rawValue as NSString)
                }
                .accessibilityHidden(true)
                .help("Drag to reorder")

            ZStack(alignment: .topTrailing) {
                Image(systemName: machine.host.sidebarSymbol)
                    .font(.system(size: DesignTokens.SettingsRemoteHosts.globeSymbol))
                    .foregroundStyle(.secondary)
                    .frame(
                        width: DesignTokens.SettingsRemoteHosts.globeFrame,
                        height: DesignTokens.SettingsRemoteHosts.globeFrame
                    )
                if status != .idle {
                    SettingsStatusDot(status: status)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(machine.host.displayName)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: DesignTokens.Space.m)

            if status.isFailure {
                RemoteHostActionButton(title: "Retry", action: connect)
            } else if status.isConnected {
                RemoteHostActionButton(title: "Disconnect", action: connect)
            } else if !status.isConnecting {
                RemoteHostActionButton(title: "Connect", action: connect)
            }

            RemoteHostInfoButton(
                machine: machine,
                status: status,
                lastConnected: lastConnected,
                edit: edit,
                remove: remove
            )
        }
        .padding(.leading, DesignTokens.Space.xs)
        .onDrop(
            of: [UTType.plainText],
            delegate: RemoteHostDropDelegate(
                target: machine.host,
                dragging: dragging,
                move: drop
            )
        )
        .contextMenu {
            Button(status.isConnected ? "Disconnect" : "Connect", action: connect)
            Button("Duplicate\u{2026}", action: duplicate)
            Button("Edit\u{2026}", action: edit)
            Divider()
            Button("Remove\u{2026}", role: .destructive, action: remove)
        }
    }

    private var subtitle: String {
        "\(machine.host.rawValue) \u{00B7} \(status.label)"
    }
}

/// The row's one action, a regular bordered capsule so it matches every other
/// Settings button and needs no fill or hover of its own.
private struct RemoteHostActionButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
    }
}

/// The `info.circle` button and its native popover: the connection facts, when
/// the host last connected, and the edit and remove actions.
private struct RemoteHostInfoButton: View {
    let machine: SavedMachine
    let status: RemoteHostStatus
    let lastConnected: Date?
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        SettingsInfoButton(label: "Remote host details") {
            content
                .frame(
                    width: DesignTokens.SettingsRemoteHosts.infoPopoverWidth,
                    alignment: .leading
                )
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.m) {
            Text(machine.host.displayName)
                .font(.headline)
            Grid(
                alignment: .leadingFirstTextBaseline,
                horizontalSpacing: DesignTokens.Space.m,
                verticalSpacing: DesignTokens.Space.xs
            ) {
                detailRow("Host", machine.host.rawValue)
                detailRow("User", machine.host.user ?? "From SSH config")
                detailRow(
                    "Port",
                    machine.host.port.map(String.init) ?? "From SSH config"
                )
                detailRow(
                    "Identity file",
                    machine.identityFile.map { ($0 as NSString).abbreviatingWithTildeInPath }
                        ?? "From SSH config"
                )
                detailRow("Status", status.label)
                detailRow("Last connected", lastConnectedText)
            }
            Divider()
            HStack {
                Button("Edit\u{2026}") {
                    edit()
                }
                Button("Remove\u{2026}", role: .destructive) {
                    remove()
                }
                Spacer()
            }
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }

    private var lastConnectedText: String {
        guard let lastConnected else { return "Not connected yet" }
        return lastConnected.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Reorders the host list by dropping a dragged row on another row. Dropping
/// on the lower half of a row puts the host after it.
private struct RemoteHostDropDelegate: DropDelegate {
    let target: MachineHost
    let dragging: MachineHost?
    let move: (MachineHost, Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragging else { return false }
        return dragging != target
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let dragging, dragging != target else { return false }
        let after = info.location.y > DesignTokens.Height.settingsRow / 2
        move(dragging, after)
        return true
    }
}

extension SavedMachine: Identifiable {
    public var id: MachineHost { host }
}
