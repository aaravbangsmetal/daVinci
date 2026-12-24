import Foundation

@main
struct ScreenTunnelChecks {
    @MainActor
    static func main() throws {
        let host = RemoteSSHHost("guest@mac.example")!
        let secondHost = RemoteSSHHost("guest@other.example")!
        let command = try ScreenTunnelCoordinator.command(
            machine: host, sshPort: 2222, localPort: 49152
        )
        require(command.executable == "/usr/bin/ssh", "system SSH")
        require(command.arguments.suffix(4).elementsEqual([
            "-L", "127.0.0.1:49152:127.0.0.1:5900", "--", host.value
        ]), "fixed loopback endpoints and single destination")
        require(command.arguments.contains("2222"), "custom SSH port")
        for option in [
            "ExitOnForwardFailure=yes", "ControlMaster=no", "ControlPath=none",
            "ControlPersist=no", "ForkAfterAuthentication=no", "GatewayPorts=no",
            "StrictHostKeyChecking=yes", "BatchMode=yes",
        ] {
            require(command.arguments.contains(option), "required SSH option \(option)")
        }
        require(!command.arguments.contains("-f"), "no backgrounding")
        require(RemoteSSHHost("-oProxyCommand=id") == nil, "reject option-like host")

        let launcher = FakeLauncher()
        let owner = ScreenTunnelCoordinator(
            launcher: launcher, ports: FakePorts(unavailable: [], ephemeral: 49152)
        )
        let first = UUID(), second = UUID()
        var exits: [Int32] = []
        let a = try owner.reserve(pane: first, machine: host) { exits.append($0) }
        let b = try owner.reserve(pane: second, machine: secondHost) { exits.append($0) }
        require(a.localPort == 5900 && !a.portWasRemapped, "prefer screen sharing port")
        require(b.localPort == 49152 && b.portWasRemapped, "pending pane port collision")
        require(owner.reservationCount == 2, "independent reservations")
        require(launcher.commands.count == 2, "two processes")
        expect(.paneAlreadyHasTunnel) {
            _ = try owner.reserve(pane: first, machine: secondHost) { _ in }
        }
        expect(.noLocalPort) {
            _ = try owner.reserve(pane: UUID(), machine: host) { _ in }
        }
        require(launcher.commands.count == 2, "no process on rejected reservations")

        let lateExit = launcher.processes[0].onExit
        owner.close(pane: first)
        owner.close(pane: first)
        require(launcher.processes[0].terminations == 1, "idempotent close")
        require(launcher.processes[1].isRunning, "other pane remains alive")
        let reopened = try owner.reserve(pane: first, machine: host) { exits.append($0) }
        require(reopened.localPort == 5900, "closed port is reusable")
        lateExit?(255)
        require(owner.reservationCount == 2 && exits.isEmpty, "stale callback is ignored")
        launcher.processes[2].finish(255)
        require(owner.reservationCount == 1 && exits == [255], "exit releases ownership")
        owner.close(machine: secondHost)
        require(owner.reservationCount == 0, "machine teardown")
        require(launcher.processes[1].terminations == 1, "machine process terminated")

        let conflict = FakeLauncher()
        let conflictOwner = ScreenTunnelCoordinator(
            launcher: conflict, ports: FakePorts(unavailable: [5900], ephemeral: 49153)
        )
        let c = try conflictOwner.reserve(pane: UUID(), machine: host) { _ in }
        require(c.localPort == 49153 && c.portWasRemapped, "external port conflict")
        conflictOwner.closeAll()
        require(conflict.processes[0].terminations == 1, "app teardown")

        let broken = FakeLauncher()
        broken.fail = true
        let brokenOwner = ScreenTunnelCoordinator(
            launcher: broken, ports: FakePorts(unavailable: [], ephemeral: nil)
        )
        expect(.launchFailed) {
            _ = try brokenOwner.reserve(pane: UUID(), machine: host) { _ in }
        }
        require(brokenOwner.reservationCount == 0, "failed launch leaves no reservation")
        expect(.invalidSSHPort) {
            _ = try brokenOwner.reserve(pane: UUID(), machine: host, sshPort: 0) { _ in }
        }

        let empty = ScreenTunnelCoordinator(
            launcher: FakeLauncher(), ports: FakePorts(unavailable: [5900], ephemeral: nil)
        )
        expect(.noLocalPort) {
            _ = try empty.reserve(pane: UUID(), machine: host) { _ in }
        }

        print("Screen tunnel checks passed")
    }

    static func require(_ condition: @autoclosure () -> Bool, _ name: String) {
        precondition(condition(), "Failed: \(name)")
    }

    static func expect(_ error: ScreenTunnelError, _ body: () throws -> Void) {
        do {
            try body()
            preconditionFailure("Expected \(error)")
        } catch let actual as ScreenTunnelError {
            require(actual == error, "expected \(error), got \(actual)")
        } catch {
            preconditionFailure("Unexpected error: \(error)")
        }
    }
}

private struct FakePorts: LocalPortAllocating {
    let unavailable: Set<UInt16>
    let ephemeral: UInt16?
    func isAvailable(_ port: UInt16) -> Bool { !unavailable.contains(port) }
    func allocateEphemeral() -> UInt16? { ephemeral }
}

@MainActor
private final class FakeLauncher: RemoteCommandLaunching {
    var commands: [RemoteCommand] = []
    var processes: [FakeProcess] = []
    var fail = false

    func launch(_ command: RemoteCommand) throws -> any RemoteCommandProcess {
        if fail { throw ScreenTunnelError.launchFailed }
        commands.append(command)
        let process = FakeProcess()
        processes.append(process)
        return process
    }
}

@MainActor
private final class FakeProcess: RemoteCommandProcess {
    var isRunning = true
    var onExit: ((Int32) -> Void)?
    var terminations = 0

    func terminate() {
        terminations += 1
        isRunning = false
    }

    func finish(_ status: Int32) {
        isRunning = false
        onExit?(status)
    }
}
