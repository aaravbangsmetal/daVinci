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
        queue.async { [weak self] in
            let loaded = SavedMachineStore.load(from: url)
            DispatchQueue.main.async { [weak self] in self?.machines = loaded }
        }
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
