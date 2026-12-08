import AppKit
import SwiftUI

/// Remote Hosts: the local machine, saved SSH hosts and the add sheet. This
/// file is the placeholder home of the pane until the remote-host work owns
/// it. Every row reads the real `machines.toml` list.
struct MachinesPane: View {
    @StateObject private var list = MachineListModel()
    @State private var selection: MachineHost?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text("Local").foregroundStyle(.secondary)
                } label: {
                    Label {
                        Text(Host.current().localizedName ?? "This Mac")
                    } icon: {
                        Image(systemName: "laptopcomputer").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("This Mac")
            }

            Section {
                if list.machines.isEmpty {
                    SettingsEmptyState(
                        symbol: "server.rack",
                        title: "No SSH Hosts",
                        caption: "Hosts you add appear in the machine menu in the title bar.",
                        actionTitle: "Add SSH Host\u{2026}",
                        action: addHost
                    )
                } else {
                    ForEach(list.machines, id: \.host) { machine in
                        MachineRow(machine: machine) { list.remove(machine.host) }
                    }
                }
            } header: {
                Text("SSH Hosts")
            } footer: {
                if !list.machines.isEmpty {
                    HStack {
                        SettingsFooterNote("Hosts appear in the machine menu in the title bar.")
                        Spacer()
                        Button("Add SSH Host\u{2026}", action: addHost)
                    }
                }
            }

            if let error = list.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { list.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            list.reload()
        }
    }

    private func addHost() {
        AddSSHHostSheet.present(on: NSApp.keyWindow) { machine in
            if let machine { list.add(machine) }
        }
    }
}

private struct MachineRow: View {
    let machine: SavedMachine
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            Image(systemName: "server.rack")
                .foregroundStyle(.secondary)
                .frame(width: DesignTokens.Icon.sidebar)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(machine.host.displayName)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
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
        .contextMenu {
            Button("Remove", role: .destructive, action: remove)
        }
    }

    private var detail: String {
        let host = machine.host
        var parts = [host.rawValue == host.address ? "User and port from SSH config" : host.rawValue]
        if let key = machine.identityFile {
            parts.append((key as NSString).abbreviatingWithTildeInPath)
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}
