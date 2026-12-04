import Foundation

public enum RemoteFileUploadFailure: Error, Equatable, Sendable {
    case cancelled
    case launchFailed(index: Int)
    case commandFailed(index: Int, status: Int32)
}

/// Runs the `scp` commands for one accepted drop, one file at a time.
///
/// The session is cancellable between and during files. It reports success
/// only after every file finished with status zero; only then may the caller
/// paste `upload.pasteText` into the remote terminal.
@MainActor
public final class RemoteFileUploadSession {
    public let upload: RemoteFileUpload

    private let launcher: any RemoteCommandLaunching
    private var index = 0
    private var process: (any RemoteCommandProcess)?
    private var completion:
        ((Result<RemoteFileUpload, RemoteFileUploadFailure>) -> Void)?
    private var cancelled = false

    public init(
        upload: RemoteFileUpload,
        launcher: any RemoteCommandLaunching = ProcessRemoteCommandLauncher()
    ) {
        self.upload = upload
        self.launcher = launcher
    }

    public var isRunning: Bool {
        completion != nil
    }

    public var completedCount: Int {
        index
    }

    public func start(
        completion: @escaping @MainActor (Result<RemoteFileUpload, RemoteFileUploadFailure>) -> Void
    ) {
        guard self.completion == nil else { return }
        self.completion = completion
        startNext()
    }

    public func cancel() {
        guard completion != nil else { return }
        cancelled = true
        process?.terminate()
        finish(.failure(.cancelled))
    }

    private func startNext() {
        guard completion != nil else { return }
        guard !cancelled else {
            finish(.failure(.cancelled))
            return
        }
        guard index < upload.commands.count else {
            finish(.success(upload))
            return
        }

        let commandIndex = index
        let started: any RemoteCommandProcess
        do {
            started = try launcher.launch(upload.commands[commandIndex])
        } catch {
            finish(.failure(.launchFailed(index: commandIndex)))
            return
        }
        process = started
        started.onExit = { [weak self] status in
            self?.commandFinished(index: commandIndex, status: status)
        }
    }

    private func commandFinished(index commandIndex: Int, status: Int32) {
        guard completion != nil else { return }
        process = nil
        guard !cancelled else {
            finish(.failure(.cancelled))
            return
        }
        guard status == 0 else {
            finish(.failure(.commandFailed(index: commandIndex, status: status)))
            return
        }
        index += 1
        startNext()
    }

    private func finish(_ result: Result<RemoteFileUpload, RemoteFileUploadFailure>) {
        guard let completion else { return }
        self.completion = nil
        process = nil
        completion(result)
    }
}
