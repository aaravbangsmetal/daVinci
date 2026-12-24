import Foundation

#if canImport(DaVinciKit)
import DaVinciKit
#endif

public enum ScreenTunnelError: Error, Equatable, Sendable {
    case invalidSSHPort
    case paneAlreadyHasTunnel
    case noLocalPort
    case launchFailed
}

/// A requested local binding, not proof that SSH has established it.
/// A screen client must confirm the forward before using this port.
public struct ScreenTunnelReservation: Equatable, Sendable {
    public let pane: UUID
    public let machine: RemoteSSHHost
    public let localPort: UInt16

    public var portWasRemapped: Bool { localPort != 5900 }
}

/// Owns the foreground SSH process reserved for each screen pane. This is
/// independent of pane placement and rendering; the workspace must call
/// close when a reservation is refused, closed or superseded.
@MainActor
public final class ScreenTunnelCoordinator {
    private struct Entry {
        let token: UUID
        let reservation: ScreenTunnelReservation
        let process: any RemoteCommandProcess
    }

    private let launcher: any RemoteCommandLaunching
    private let ports: any LocalPortAllocating
    private var entries: [UUID: Entry] = [:]

    public init(
        launcher: any RemoteCommandLaunching = ProcessRemoteCommandLauncher(),
        ports: any LocalPortAllocating = SystemLocalPortAllocator()
    ) {
        self.launcher = launcher
        self.ports = ports
    }

    public var reservationCount: Int { entries.count }

    /// Uses the same SSH host/configuration as the machine. The new process
    /// must not become a background process or attach to a shared master:
    /// closing a screen pane may not affect any other pane's connection.
    public static func command(
        machine: RemoteSSHHost,
        sshPort: UInt16?,
        localPort: UInt16
    ) throws -> RemoteCommand {
        guard sshPort != 0 else { throw ScreenTunnelError.invalidSSHPort }
        guard localPort >= 1024 else { throw ScreenTunnelError.noLocalPort }
        var arguments = [
            "-N", "-T",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "ControlPersist=no",
            "-o", "ForkAfterAuthentication=no",
            "-o", "GatewayPorts=no",
            "-o", "PermitLocalCommand=no",
            "-o", "RemoteCommand=none",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "BatchMode=yes",
        ]
        if let sshPort {
            arguments += ["-p", String(sshPort)]
        }
        arguments += [
            "-L", "127.0.0.1:\(localPort):127.0.0.1:5900",
            "--", machine.value,
        ]
        return RemoteCommand(executable: "/usr/bin/ssh", arguments: arguments)
    }

    /// Starts the foreground process. A successful launch is not a successful
    /// SSH handshake or bind. The caller must not connect RFB to localPort
    /// until forward establishment has independently been confirmed.
    ///
    /// A nonzero exit releases the reservation and is delivered without
    /// exposing SSH stderr, authentication details or remote screen contents.
    public func reserve(
        pane: UUID,
        machine: RemoteSSHHost,
        sshPort: UInt16? = nil,
        onExit: @escaping @MainActor (Int32) -> Void
    ) throws -> ScreenTunnelReservation {
        guard entries[pane] == nil else { throw ScreenTunnelError.paneAlreadyHasTunnel }
        guard sshPort != 0 else { throw ScreenTunnelError.invalidSSHPort }
        guard let port = selectPort() else { throw ScreenTunnelError.noLocalPort }
        let command = try Self.command(machine: machine, sshPort: sshPort, localPort: port)
        let process: any RemoteCommandProcess
        do {
            process = try launcher.launch(command)
        } catch {
            throw ScreenTunnelError.launchFailed
        }
        guard process.isRunning else {
            process.terminate()
            throw ScreenTunnelError.launchFailed
        }

        let reservation = ScreenTunnelReservation(pane: pane, machine: machine, localPort: port)
        let token = UUID()
        entries[pane] = Entry(token: token, reservation: reservation, process: process)
        process.onExit = { [weak self] status in
            // An exit callback queued by an older process must not release a
            // new reservation for a pane that has since been reopened.
            guard let self, self.entries[pane]?.token == token else { return }
            self.entries.removeValue(forKey: pane)
            onExit(status)
        }
        return reservation
    }

    /// Clear ownership before terminating so a late callback cannot affect
    /// another reservation. Repeated closes are harmless.
    public func close(pane: UUID) {
        guard let entry = entries.removeValue(forKey: pane) else { return }
        entry.process.onExit = nil
        entry.process.terminate()
    }

    public func close(machine: RemoteSSHHost) {
        let panes = entries.values
            .filter { $0.reservation.machine == machine }
            .map { $0.reservation.pane }
        for pane in panes { close(pane: pane) }
    }

    public func closeAll() {
        for pane in Array(entries.keys) { close(pane: pane) }
    }

    private func selectPort() -> UInt16? {
        let reserved = Set(entries.values.map { $0.reservation.localPort })
        if !reserved.contains(5900), ports.isAvailable(5900) { return 5900 }

        // A second pending pane might have selected a port that the first
        // process has not bound yet. Check our own reservations too.
        for _ in 0..<8 {
            guard let candidate = ports.allocateEphemeral() else { return nil }
            if candidate >= 1024, !reserved.contains(candidate), ports.isAvailable(candidate) {
                return candidate
            }
        }
        return nil
    }
}
