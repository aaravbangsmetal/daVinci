import AppKit
import SwiftUI

/// Saved SSH hosts as the Hosts pane shows them. The list lives in
/// `machines.toml`, the same file the title-bar machine menu reads, so an
/// edit here shows up the next time that menu opens. File access stays off
/// the main actor.
@MainActor
public final class MachineListModel: ObservableObject {
    @Published public private(set) var machines: [SavedMachine] = []
    @Published public private(set) var error: String?

    private let url: URL
    private let queue = DispatchQueue(label: "davinci.settings.machines")

    public init(url: URL = SavedMachineStore.defaultURL()) {
        self.url = url
    }

    public func reload() {
        let url = self.url
        queue.async {
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in self?.machines = loaded }
        }
    }

    public func add(_ machine: SavedMachine) {
        let url = self.url
        queue.async {
            let saved = SavedMachineStore.save(machine, to: url)
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in
                self?.machines = loaded
                self?.error = saved ? nil : "Could not save \(machine.host.displayName)."
            }
        }
    }

    public func remove(_ host: MachineHost) {
        let url = self.url
        queue.async {
            let removed = Self.remove(host, from: url)
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in
                self?.machines = loaded
                self?.error = removed ? nil : "Could not remove \(host.displayName)."
            }
        }
    }

    /// Rewrites the file without `host`. Other entries are re-rendered from
    /// what parsed, matching how `SavedMachineStore.save` rewrites the file.
    public nonisolated static func remove(_ host: MachineHost, from url: URL) -> Bool {
        let kept = SavedMachineStore.load(from: url).filter { $0.host != host }
        do {
            try ConfigFile.write(Data(SavedMachineStore.render(kept).utf8), to: url)
            return true
        } catch {
            return false
        }
    }
}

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
                        Text("Hosts appear in the machine menu in the title bar.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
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
        HStack(spacing: 10) {
            Image(systemName: "server.rack")
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(machine.host.displayName)
                Text(detail)
                    .font(.callout)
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
