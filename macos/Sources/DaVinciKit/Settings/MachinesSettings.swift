import AppKit
import SwiftUI

/// The machine controller a Settings pane can drive. The app assigns the
/// shared `MachineWorkspaceController`; tests use a small stand-in so add,
/// connect and remove wiring is checked without opening an SSH window.
@MainActor
public protocol RemoteHostWorkspace: AnyObject {
    var remoteMachines: [Machine] { get }
    func addRemoteHost(from parent: NSWindow?)
    @discardableResult func connect(to host: MachineHost) -> NSWindow
}

extension MachineWorkspaceController: RemoteHostWorkspace {
    public var remoteMachines: [Machine] { workspace.remoteMachines }
}

/// What a Remote Hosts row reports. A saved host has no connection until the
/// app opens one; a disconnected machine is a failure the user can retry.
public enum RemoteHostStatus: Equatable, Sendable {
    case connected
    case connecting
    case failed
    case idle

    public init(state: MachineConnectionState?) {
        switch state {
        case .connected: self = .connected
        case .connecting, .reconnecting, .suspended: self = .connecting
        case .disconnected: self = .failed
        case nil: self = .idle
        }
    }

    public var label: String {
        switch self {
        case .connected: "Connected"
        case .connecting: "Connecting\u{2026}"
        case .failed: "Failed"
        case .idle: "Idle"
        }
    }

    /// The dot's system tint. Idle stays in the tertiary text colour so a
    /// saved but unused host is quiet.
    @MainActor public var color: NSColor {
        switch self {
        case .connected: DesignTokens.Color.settingsStatusConnected
        case .connecting: DesignTokens.Color.settingsStatusConnecting
        case .failed: DesignTokens.Color.settingsStatusFailed
        case .idle: DesignTokens.Text.tertiary
        }
    }
}

/// The small connection dot in front of a Remote Hosts row. Its label is
/// carried by the row's status text, so the dot itself is not announced.
struct SettingsStatusDot: View {
    let status: RemoteHostStatus

    var body: some View {
        Circle()
            .fill(Color(nsColor: status.color))
            .frame(
                width: DesignTokens.Size.settingsStatusDot,
                height: DesignTokens.Size.settingsStatusDot
            )
            .accessibilityHidden(true)
    }
}

/// Saved SSH hosts as the Hosts pane shows them. The list lives in
/// `machines.toml`, the same file the title-bar machine menu reads, so an
/// edit here shows up the next time that menu opens. File access stays off
/// the main actor.
@MainActor
public final class MachineListModel: ObservableObject {
    /// How often the pane refreshes connection state while it is visible.
    /// The workspace itself lives in memory, so the read is tiny.
    public static let refreshInterval: TimeInterval = 2

    @Published public private(set) var machines: [SavedMachine] = []
    @Published public private(set) var error: String?
    @Published public private(set) var statuses: [MachineHost: MachineConnectionState] = [:]

    /// The controller behind add and connect. The pane attaches the app's
    /// shared controller; a test can attach a stand-in.
    public weak var workspace: (any RemoteHostWorkspace)?

    private let url: URL
    private let queue = DispatchQueue(label: "davinci.settings.machines")

    public init(url: URL = SavedMachineStore.defaultURL()) {
        self.url = url
    }

    public func reload() {
        let url = self.url
        queue.async { [weak self] in
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in
                self?.machines = loaded
                self?.refreshStatus()
            }
        }
    }

    /// Copy the live connection state of every remote machine. The workspace
    /// is in-memory, so this is cheap enough to repeat while Settings is open.
    public func refreshStatus() {
        var next: [MachineHost: MachineConnectionState] = [:]
        for machine in workspace?.remoteMachines ?? [] {
            guard let host = machine.host else { continue }
            next[host] = machine.state
        }
        if next != statuses {
            statuses = next
        }
    }

    public func status(for host: MachineHost) -> RemoteHostStatus {
        RemoteHostStatus(state: statuses[host])
    }

    /// Opens the app's one add-host surface (the quick-connect panel) and
    /// connects when it returns a host. The controller also saves it, so the
    /// next reload shows the new row.
    public func addRemoteHost(from window: NSWindow?) {
        guard let workspace else {
            AddSSHHostSheet.present(on: window) { [weak self] machine in
                guard let machine else { return }
                self?.add(machine)
            }
            return
        }
        workspace.addRemoteHost(from: window)
        refreshStatus()
    }

    /// Bring the machine's window forward, or open it on first connect.
    public func connect(_ machine: SavedMachine) {
        workspace?.connect(to: machine.host)
        refreshStatus()
    }

    public func add(_ machine: SavedMachine) {
        let url = self.url
        queue.async { [weak self] in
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
        queue.async { [weak self] in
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
