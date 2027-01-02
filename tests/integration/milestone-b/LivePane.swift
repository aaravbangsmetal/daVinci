import Foundation
import TerminalView

/// The app bridge copies the visible rows and releases the immutable C frame.
/// The ABI has no history or active-screen flag. Prime the primary screen with
/// known scrollback before starting either program, then check the daemon's
/// active history: it disappears when Vim enters its alternate screen.
final class LivePane {
    enum Failure: Error {
        case missingDaemon, missingPane, missingHistory, wrongScreen, frameTimeout(String)
    }

    private let client: DavinciClient
    private let socket: String
    private let paneID: String
    private let scenario: Scenario
    private let size = PaneViewSize(cols: 120, rows: 40, cellWidth: 8, cellHeight: 16)
    private let stream: UInt64
    private var step: Int
    private(set) var frame = TerminalFrame(columns: 0, rows: 0)

    init(scenario: Scenario, seed: Int) throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let path = directory.appendingPathComponent("run/davincid.sock").path
        guard ProcessInfo.processInfo.environment["DAVINCI_SOCKET"] == path else {
            throw Failure.missingDaemon
        }
        socket = path
        client = try DavinciClient(onWake: {})
        self.scenario = scenario
        step = seed
        try client.connect(socketPath: path)
        let created = try client.request(method: "window.create", params: ["pane": ["cwd": directory.path]])
        guard let id = created["pane_id"] as? String else { throw Failure.missingPane }
        paneID = id
        stream = try client.attach(paneID: id, size: size)
        // The runner creates this private directory with a fixed mktemp template.
        let fixture = directory.appendingPathComponent("exercise").path
        try send("exec /bin/sh '\(fixture)' \(scenario.rawValue)")
        _ = try waitFor("primary-ready", on: client, streamID: stream)
        guard try history().contains("scrollback-start") else { throw Failure.missingHistory }
        try send("start")
        _ = try waitFor(scenario == .build ? "build-ready" : "editor-ready", on: client, streamID: stream)
        try advance()
    }

    private func send(_ text: String) throws {
        _ = try client.request(method: "pane.send", params: ["pane_id": paneID, "text": text + "\r"])
    }

    /// Retire each fixture before the next iteration. The private daemon
    /// also cleans up unfinished panes if an iteration fails during setup.
    func finish() {
        try? send(scenario == .build ? "stop" : ":qa!")
    }

    private func history() throws -> String {
        let result = try client.request(method: "pane.read", params: ["pane_id": paneID, "source": "history"])
        guard let text = result["text"] as? String else { throw Failure.missingHistory }
        return text
    }

    private var marker: String { "\(scenario.rawValue)-\(step)-done" }

    func advance() throws {
        step += 1
        try send(scenario == .build ? "\(step)" : ":silent call setline(1, '\(marker)') | redraw!")
        frame = try snapshot(client, stream)
    }

    /// A new client must reconstruct the same rows as the streaming observer.
    func reattach() throws -> TerminalFrame {
        let fresh = try DavinciClient(onWake: {})
        try fresh.connect(socketPath: socket)
        return try snapshot(fresh, fresh.attach(paneID: paneID, size: size))
    }

    private func snapshot(_ reader: DavinciClient, _ streamID: UInt64) throws -> TerminalFrame {
        var frame = try waitFor(marker, on: reader, streamID: streamID)
        let scrollback = try history()
        let expectedHistory = scenario == .build ? scrollback.contains("scrollback-start") : scrollback.isEmpty
        guard expectedHistory else {
            throw Failure.wrongScreen
        }
        frame.screen = scrollback.isEmpty ? .alternate : .primary
        frame.history = scrollback.split(separator: "\n").map { TerminalRow(text: String($0)) }
        return frame
    }

    private func waitFor(
        _ marker: String,
        on reader: DavinciClient,
        streamID: UInt64
    ) throws -> TerminalFrame {
        let deadline = now() + 5_000_000_000
        while now() < deadline {
            if let value = reader.acquireTerminalFrame(streamID: streamID)?.0,
               value.resolve().textRows.contains(where: { $0.trimmingCharacters(in: .whitespaces) == marker }) {
                return value
            }
            usleep(5_000)
        }
        throw Failure.frameTimeout(marker)
    }
}
