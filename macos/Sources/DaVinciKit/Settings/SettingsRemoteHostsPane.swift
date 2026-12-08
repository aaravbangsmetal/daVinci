import AppKit
import Combine
import Foundation
import SwiftUI

/// Remote Hosts: saved SSH hosts, their live connection state, and the one
/// add/connect surface. Every row reads the real `machines.toml` list and the
/// app's machine controller; no host is shown that the app cannot reach.
struct MachinesPane: View {
    @StateObject private var list = MachineListModel()
    @State private var pendingRemoval: SavedMachine?

    private let refresh = Timer.publish(
        every: MachineListModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    private var removalBinding: Binding<Bool> {
        Binding(
            get: { pendingRemoval != nil },
            set: { showing in if !showing { pendingRemoval = nil } }
        )
    }

    var body: some View {
        Form {
            Section {
                if list.machines.isEmpty {
                    SettingsEmptyState(
                        symbol: "globe",
                        title: "No Remote Hosts",
                        caption: "Add an SSH host to run its sessions in a window on this Mac.",
                        actionTitle: "Add Remote Host\u{2026}",
                        action: addHost
                    )
                } else {
                    ForEach(list.machines, id: \.host) { machine in
                        RemoteHostRow(
                            machine: machine,
                            status: list.status(for: machine.host),
                            connect: { list.connect(machine) },
                            remove: { pendingRemoval = machine }
                        )
                        .contextMenu {
                            Button("Connect") { list.connect(machine) }
                            Button("Remove\u{2026}", role: .destructive) {
                                pendingRemoval = machine
                            }
                        }
                    }
                }
            } header: {
                Text("Remote Hosts")
            } footer: {
                if !list.machines.isEmpty {
                    HStack {
                        SettingsFooterNote(
                            "Hosts are saved in machines.toml and appear in the machine menu."
                        )
                        Spacer()
                        Button("Add Remote Host\u{2026}", action: addHost)
                    }
                }
            }

            Section {
                SettingsControlRow(
                    title: "Agent",
                    detail: "Connections use the system SSH client and its agent."
                ) {
                    Text("System")
                        .foregroundStyle(.secondary)
                }
                SettingsControlRow(
                    title: "Keys",
                    detail: "A host can name an identity file; otherwise ssh reads ~/.ssh/config and its keys."
                ) {
                    Text("SSH key files")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("SSH Agent")
            } footer: {
                SettingsFooterNote(
                    "daVinci never stores passwords, passphrases or key contents."
                )
            }

            if let error = list.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityLabel("Remote hosts error: \(error)")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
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
        .alert(
            "Remove Remote Host?",
            isPresented: removalBinding,
            presenting: pendingRemoval
        ) { machine in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                list.remove(machine.host)
            }
        } message: { _ in
            Text("The saved host is removed. A window that is already connected keeps running.")
        }
    }

    private func addHost() {
        list.addRemoteHost(from: NSApp.keyWindow)
    }
}

/// One saved host: the address, the typed destination and identity file, the
/// live connection status, and the connect and remove actions.
private struct RemoteHostRow: View {
    let machine: SavedMachine
    let status: RemoteHostStatus
    let connect: () -> Void
    let remove: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            SettingsStatusDot(status: status)
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(machine.host.displayName)
                    .font(.body)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: DesignTokens.Space.m)
            Text(status.label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Connect", action: connect)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Connect to \(machine.host.displayName)")
            Button(role: .destructive, action: remove) {
                Image(systemName: "minus.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(hovering ? Color.red : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove \(machine.host.displayName)")
            .accessibilityLabel("Remove \(machine.host.displayName)")
        }
        .onHover { hovering = $0 }
    }

    /// The typed destination keeps the user and port the user chose, and the
    /// identity path is shown exactly as saved.
    private var detail: String {
        let host = machine.host
        if host.rawValue == host.address, machine.identityFile == nil {
            return "User, port and key from SSH config"
        }
        var parts = [
            host.rawValue == host.address ? "User and port from SSH config" : host.rawValue
        ]
        if let key = machine.identityFile {
            parts.append((key as NSString).abbreviatingWithTildeInPath)
        } else {
            parts.append("Key from SSH config")
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}
