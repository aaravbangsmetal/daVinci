import AppKit
import CDavinci
import Foundation

/// Resolves the local daemon socket and starts the bundled daemon when it is
/// not running. The launch agent is the installed path, but a direct start is
/// always allowed so development and first run never depend on it.
public enum TerminalDaemonLocator {
    public static var defaultSocketPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Application Support/daVinci/run/davincid.sock")
            .path
    }

    public static func candidates(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var result: [String] = []
        if let custom = environment["DAVINCI_SOCKET"], !custom.isEmpty {
            result.append(custom)
        }
        if !result.contains(defaultSocketPath) {
            result.append(defaultSocketPath)
        }
        return result
    }

    public static func selectedSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        for candidate in candidates(environment: environment)
        where FileManager.default.fileExists(atPath: candidate) {
            return candidate
        }
        return defaultSocketPath
    }

    public static func daemonExecutable() -> URL? {
        if let custom = ProcessInfo.processInfo.environment["DAVINCI_DAEMON"],
           !custom.isEmpty,
           FileManager.default.isExecutableFile(atPath: custom) {
            return URL(fileURLWithPath: custom)
        }
        if let directory = Bundle.main.executableURL?.deletingLastPathComponent() {
            let sibling = directory.appendingPathComponent("davincid")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("zig-out/bin/davincid")
        if FileManager.default.isExecutableFile(atPath: local.path) {
            return local
        }
        return nil
    }

    /// Starts the daemon and waits briefly for its socket. The daemon owns the
    /// child process; this app never waits for it after launch.
    public static func ensureDaemon(at path: String) throws {
        if FileManager.default.fileExists(atPath: path) { return }
        guard let executable = daemonExecutable() else { throw LocatorError.daemonMissing }
        let process = Process()
        process.executableURL = executable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: path) { return }
            usleep(50_000)
        }
        throw LocatorError.startTimeout
    }

    public enum LocatorError: Error, Sendable {
        case daemonMissing
        case startTimeout
    }
}

/// Owns one window's first terminal pane: control setup, attach, drawing and
/// input. The pane view is installed only after the daemon accepted the
/// attach, so a failure always has a real overlay instead of a blank window.
@MainActor
public final class TerminalWindowSession {
    public let containerView = NSView(frame: .zero)
    public let overlay = TerminalStatusOverlay()
    public let paneView: TerminalPaneView
    public let client: DavinciClient

    private weak var window: NSWindow?
    private let setupQueue = DispatchQueue(label: "davinci.terminal-setup", qos: .userInitiated)
    private var started = false

    public init() throws {
        let client = try DavinciClient(onWake: {})
        self.client = client
        self.paneView = TerminalPaneView(client: client)
        client.setWakeHandler { [weak paneView = paneView] in
            paneView?.refresh()
        }
        paneView.onError = { [weak self] error in
            self?.overlay.show(
                title: "The terminal connection was interrupted",
                detail: TerminalWindowSession.describe(error),
                actionTitle: "Reconnect"
            )
        }
        overlay.onAction = { [weak self] in
            self?.start()
        }
        containerView.addSubview(paneView)
        paneView.frame = containerView.bounds
        paneView.autoresizingMask = [.width, .height]
        containerView.addSubview(overlay)
        overlay.frame = containerView.bounds
        overlay.autoresizingMask = [.width, .height]
    }

    public func attach(to window: NSWindow) {
        self.window = window
        containerView.frame = window.contentLayoutRect
        window.contentView = containerView
    }

    public func start() {
        guard !started else { return }
        started = true
        overlay.show(title: "Connecting to the daemon", detail: "Starting your shell…")
        let client = self.client
        let size = paneView.measuredViewSize()
        let path = TerminalDaemonLocator.selectedSocketPath()

        setupQueue.async { [weak self] in
            let result = Self.prepare(client: client, socketPath: path, size: size)
            Task { @MainActor in
                self?.apply(result)
            }
        }
    }

    private func apply(_ result: SetupResult) {
        started = false
        switch result {
        case let .ready(streamID):
            paneView.begin(streamID: streamID)
            overlay.hide()
            window?.makeFirstResponder(paneView)
            paneView.refresh()
        case let .failure(failure):
            FileHandle.standardError.write(Data("daVinci: terminal setup failed: \(failure.title) — \(failure.detail)\n".utf8))
            overlay.show(
                title: failure.title,
                detail: failure.detail,
                actionTitle: failure.isRetryable ? "Try Again" : nil
            )
        }
    }

    private enum SetupResult: Sendable {
        case ready(streamID: UInt64)
        case failure(SetupFailure)
    }

    private enum SetupFailure: Sendable {
        case daemon(String)
        case versionMismatch(String)
        case unsupported(String)
        case invalidLayout(String)

        var title: String {
            switch self {
            case .daemon: return "The daemon is not available"
            case .versionMismatch: return "The daemon uses a different terminal engine"
            case .unsupported: return "The daemon cannot attach a terminal"
            case .invalidLayout: return "The daemon returned no terminal pane"
            }
        }

        var detail: String {
            switch self {
            case .daemon(let detail), .versionMismatch(let detail),
                 .unsupported(let detail), .invalidLayout(let detail):
                return detail
            }
        }

        var isRetryable: Bool {
            switch self {
            case .versionMismatch: return false
            default: return true
            }
        }
    }

    nonisolated private static func prepare(
        client: DavinciClient,
        socketPath: String,
        size: PaneViewSize
    ) -> SetupResult {
        do {
            try TerminalDaemonLocator.ensureDaemon(at: socketPath)
        } catch {
            return .failure(.daemon("daVinci could not start the local daemon."))
        }

        do {
            try client.connect(socketPath: socketPath)
        } catch let error as DavinciClientError {
            if case .status(DAVINCI_NOT_CONNECTED.rawValue) = error {
                // A retry reuses the client that is already connected.
            } else {
                return .failure(.daemon(describe(error)))
            }
        } catch {
            return .failure(.daemon("The local method could not connect to the daemon."))
        }

        let list: [String: Any]
        do {
            list = try client.request(method: "window.list")
        } catch let error as DavinciClientError {
            if case let .daemon(code, _) = error, code == "unsupported" {
                return .failure(.unsupported(describe(error)))
            }
            return .failure(.daemon(describe(error)))
        } catch {
            return .failure(.daemon("The daemon did not answer window.list."))
        }

        let deadline = Date().addingTimeInterval(3)
        var state = client.connectionState
        while state == 0, Date() < deadline {
            usleep(50_000)
            state = client.connectionState
        }
        if state == 2 {
            return .failure(.versionMismatch(
                "This app and the running daemon were built with different terminal engines. Quit the daemon or restart it with this build before attaching."
            ))
        }

        do {
            let paneID = try paneID(from: list, client: client)
            let stream = try client.attach(paneID: paneID, size: size)
            return .ready(streamID: stream)
        } catch let error as DavinciClientError {
            if case let .daemon(code, _) = error, code == "unsupported" {
                return .failure(.unsupported(describe(error)))
            }
            return .failure(.invalidLayout(describe(error)))
        } catch {
            return .failure(.invalidLayout("The first terminal pane could not be attached."))
        }
    }

    nonisolated private static func paneID(from list: [String: Any], client: DavinciClient) throws -> String {
        // The CLI already exports DAVINCI_PANE inside a pane and honours it
        // when a command names a pane. Reuse that contract so a caller can
        // open the app bound to a specific pane instead of the first one.
        if let named = ProcessInfo.processInfo.environment["DAVINCI_PANE"],
           named.count == 32 {
            return named
        }
        let windows = list["windows"] as? [[String: Any]] ?? []
        for window in windows {
            let tabs = window["tabs"] as? [[String: Any]] ?? []
            for tab in tabs {
                let panes = tab["panes"] as? [[String: Any]] ?? []
                for pane in panes where pane["kind"] as? String == "terminal" {
                    if let id = pane["pane_id"] as? String { return id }
                }
            }
        }

        if let windowID = windows.first?["window_id"] as? String {
            let created = try client.request(method: "pane.create", params: ["window_id": windowID])
            if let id = created["pane_id"] as? String { return id }
        }

        let created = try client.request(method: "window.create")
        guard let id = created["pane_id"] as? String else {
            throw DavinciClientError.invalidFrame
        }
        return id
    }

    nonisolated private static func describe(_ error: DavinciClientError) -> String {
        switch error {
        case .status(let code):
            return "The client library returned status \(code)."
        case let .daemon(code, message):
            return "\(message) (\(code))"
        case .invalidFrame:
            return "The daemon returned a response this app could not read."
        case .invalidPaneID:
            return "The daemon returned an invalid pane ID."
        case .responseTooLarge:
            return "The daemon response was larger than the control limit."
        }
    }
}
