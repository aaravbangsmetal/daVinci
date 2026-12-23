import Foundation

/// Starts the hidden brain pane on the daemon: `window.create` with
/// `AskBrain.windowTitle` and a fresh temporary working folder, then
/// `pane.send` of `davinci brain --provider codex`. The app never opens an
/// `NSWindow` for that window; Sessions hides it by title.
public enum CodexBrainPane {
    public struct Started: Equatable, Sendable {
        public let windowID: String
        public let paneID: String
        public let cwd: String
        public let revision: UInt64

        public init(windowID: String, paneID: String, cwd: String, revision: UInt64 = 0) {
            self.windowID = windowID
            self.paneID = paneID
            self.cwd = cwd
            self.revision = revision
        }
    }

    public enum PaneError: Error, Equatable, Sendable {
        case temporaryFolder
        case invalidReply
    }

    public static let defaultCommand = "davinci brain --provider codex"

    public static func temporaryFolder() throws -> String {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-brain-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw PaneError.temporaryFolder
        }
        return folder.path
    }

    /// Runs the daemon requests off the main thread and returns the new
    /// window and pane IDs. The relay finds the app socket from
    /// `DAVINCI_SOCKET`, the same directory as the daemon socket.
    public static func start(
        socketPath: String = TerminalDaemonLocator.selectedSocketPath(),
        command: String = defaultCommand
    ) async throws -> Started {
        let folder = try temporaryFolder()
        return try await Task.detached(priority: .userInitiated) {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: socketPath)
            var created: [String: Any] = [
                "title": AskBrain.windowTitle,
                "pane": ["cwd": folder],
            ]
            created["tab_title"] = AskBrain.windowTitle
            let result = try client.request(method: "window.create", params: created)
            guard let windowID = result["window_id"] as? String,
                  let paneID = result["pane_id"] as? String,
                  let revision = (result["revision"] as? NSNumber)?.uint64Value
            else { throw PaneError.invalidReply }
            _ = try client.request(
                method: "pane.send",
                params: ["pane_id": paneID, "text": command + "\n"]
            )
            return Started(windowID: windowID, paneID: paneID, cwd: folder, revision: revision)
        }.value
    }

    /// Closes the hidden relay window created by `start`.
    public static func stop(
        _ started: Started,
        socketPath: String = TerminalDaemonLocator.selectedSocketPath()
    ) async {
        await Task.detached(priority: .utility) {
            guard let client = try? DavinciClient(onWake: {}) else { return }
            guard (try? client.connect(socketPath: socketPath)) != nil else { return }
            guard (try? client.request(
                method: "window.close",
                params: ["window_id": started.windowID, "expected_revision": started.revision]
            )) != nil else { return }
            try? FileManager.default.removeItem(atPath: started.cwd)
        }.value
    }
}
