import Foundation

/// One program and its argument vector. No part is passed through a shell.
public struct RemoteCommand: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]

    public init(executable: String, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }
}

/// A started child process the app can observe and stop.
///
/// SSH stderr is never read as protocol. The launcher discards standard input
/// and both output streams; a failure surfaces as a process exit, not text.
@MainActor
public protocol RemoteCommandProcess: AnyObject {
    var isRunning: Bool { get }
    var onExit: ((Int32) -> Void)? { get set }
    func terminate()
}

@MainActor
public protocol RemoteCommandLaunching: AnyObject {
    func launch(_ command: RemoteCommand) throws -> any RemoteCommandProcess
}

@MainActor
public final class ProcessRemoteCommandLauncher: RemoteCommandLaunching {
    public init() {}

    public func launch(_ command: RemoteCommand) throws -> any RemoteCommandProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let handle = ProcessRemoteCommandProcess()
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            Task { @MainActor in
                handle.deliverExit(status)
            }
        }
        handle.attach(process)
        try process.run()
        return handle
    }
}

@MainActor
final class ProcessRemoteCommandProcess: RemoteCommandProcess {
    private var process: Process?
    var onExit: ((Int32) -> Void)?

    init() {}

    func attach(_ process: Process) {
        self.process = process
    }

    var isRunning: Bool {
        process?.isRunning ?? false
    }

    func terminate() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    func deliverExit(_ status: Int32) {
        process = nil
        onExit?(status)
    }
}
