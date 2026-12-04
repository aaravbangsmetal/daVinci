import Foundation

public enum RemoteForwardError: Error, Equatable, Sendable {
    case notLoopback
    case noLocalPort
    case launchFailed
    case invalidForwardedURL
}

/// One live `ssh -L` forward and the local address that reaches it.
public struct RemotePortForward: Equatable, Sendable {
    public let pane: UUID
    public let machine: RemoteSSHHost
    public let remoteAddress: RemoteLoopbackAddress
    public let localURL: URL
    public let localPort: UInt16
    /// True when the remote service port was unavailable and another local
    /// port had to be chosen. The UI shows this port to the person.
    public let portWasRemapped: Bool
    /// True when this call found an existing forward instead of starting one.
    public let reusedForward: Bool

    public init(
        pane: UUID,
        machine: RemoteSSHHost,
        remoteAddress: RemoteLoopbackAddress,
        localURL: URL,
        localPort: UInt16,
        portWasRemapped: Bool,
        reusedForward: Bool
    ) {
        self.pane = pane
        self.machine = machine
        self.remoteAddress = remoteAddress
        self.localURL = localURL
        self.localPort = localPort
        self.portWasRemapped = portWasRemapped
        self.reusedForward = reusedForward
    }
}

/// Owns the `ssh -L` processes for remote browser panes.
///
/// A forward belongs to exactly one pane and one remote origin. Reusing the
/// same pane and origin returns the existing forward. A different pane gets
/// its own process, so closing one pane can never break another, and closing a
/// pane stops every forward it owns. The manager never consults a remote
/// daemon; it only talks to the system SSH client.
@MainActor
public final class RemotePortForwarder {
    private struct Key: Hashable {
        let machine: RemoteSSHHost
        let address: RemoteLoopbackAddress
    }

    private struct Entry {
        let key: Key
        let forward: RemotePortForward
        let process: any RemoteCommandProcess
    }

    private let launcher: any RemoteCommandLaunching
    private let ports: any LocalPortAllocating
    private var entries: [UUID: [Key: Entry]] = [:]

    public init(
        launcher: any RemoteCommandLaunching = ProcessRemoteCommandLauncher(),
        ports: any LocalPortAllocating = SystemLocalPortAllocator()
    ) {
        self.launcher = launcher
        self.ports = ports
    }

    public var activeForwardCount: Int {
        entries.values.reduce(0) { $0 + $1.count }
    }

    public var activePaneCount: Int {
        entries.count
    }

    /// Start a forward for `url` on `pane`, or reuse the one this pane already
    /// has for the same remote origin. The original path, query and fragment
    /// are kept in the local URL.
    @discardableResult
    public func forward(
        pane: UUID,
        machine: RemoteSSHHost,
        url: URL
    ) throws -> RemotePortForward {
        guard let address = RemoteLoopback.address(for: url) else {
            throw RemoteForwardError.notLoopback
        }
        return try forward(
            pane: pane,
            machine: machine,
            address: address,
            sourceURL: url
        )
    }

    @discardableResult
    public func forward(
        pane: UUID,
        machine: RemoteSSHHost,
        address: RemoteLoopbackAddress
    ) throws -> RemotePortForward {
        try forward(pane: pane, machine: machine, address: address, sourceURL: nil)
    }

    /// Stop every forward owned by the pane. Safe to call for a pane that has
    /// none.
    public func close(pane: UUID) {
        guard let owned = entries.removeValue(forKey: pane) else { return }
        for entry in owned.values {
            entry.process.terminate()
        }
    }

    public func close(machine: RemoteSSHHost) {
        for pane in Array(entries.keys) {
            guard var owned = entries[pane] else { continue }
            let matching = owned.filter { $0.value.key.machine == machine }
            guard !matching.isEmpty else { continue }
            for entry in matching.values {
                entry.process.terminate()
                owned.removeValue(forKey: entry.key)
            }
            if owned.isEmpty {
                entries.removeValue(forKey: pane)
            } else {
                entries[pane] = owned
            }
        }
    }

    public func closeAll() {
        for owned in entries.values {
            for entry in owned.values {
                entry.process.terminate()
            }
        }
        entries.removeAll()
    }

    /// The argument vector for one forward. `ExitOnForwardFailure` makes SSH
    /// exit instead of running without a working forward. `--` ends option
    /// parsing and the host is already rejected when it starts with `-`.
    public static func command(
        machine: RemoteSSHHost,
        address: RemoteLoopbackAddress,
        localPort: UInt16
    ) -> RemoteCommand {
        RemoteCommand(
            executable: "/usr/bin/ssh",
            arguments: [
                "-N",
                "-o", "ExitOnForwardFailure=yes",
                "-L", "127.0.0.1:\(localPort):\(address.sshForwardTarget)",
                "--",
                machine.value,
            ]
        )
    }

    private func forward(
        pane: UUID,
        machine: RemoteSSHHost,
        address: RemoteLoopbackAddress,
        sourceURL: URL?
    ) throws -> RemotePortForward {
        let key = Key(machine: machine, address: address)
        if let existing = entries[pane]?[key] {
            return RemotePortForward(
                pane: existing.forward.pane,
                machine: existing.forward.machine,
                remoteAddress: existing.forward.remoteAddress,
                localURL: existing.forward.localURL,
                localPort: existing.forward.localPort,
                portWasRemapped: existing.forward.portWasRemapped,
                reusedForward: true
            )
        }

        guard let localPort = ports.select(preferred: address.port) else {
            throw RemoteForwardError.noLocalPort
        }
        let localURL: URL?
        if let sourceURL {
            localURL = RemoteLoopback.forwardedURL(for: sourceURL, localPort: localPort)
        } else {
            localURL = RemoteLoopback.localURL(for: address, localPort: localPort)
        }
        guard let localURL else {
            throw RemoteForwardError.invalidForwardedURL
        }

        let process: any RemoteCommandProcess
        do {
            process = try launcher.launch(
                Self.command(machine: machine, address: address, localPort: localPort)
            )
        } catch {
            throw RemoteForwardError.launchFailed
        }

        let forward = RemotePortForward(
            pane: pane,
            machine: machine,
            remoteAddress: address,
            localURL: localURL,
            localPort: localPort,
            portWasRemapped: localPort != address.port,
            reusedForward: false
        )
        entries[pane, default: [:]][key] = Entry(
            key: key,
            forward: forward,
            process: process
        )
        return forward
    }
}
