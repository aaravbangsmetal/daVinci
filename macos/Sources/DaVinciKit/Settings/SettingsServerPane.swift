import AppKit
import Combine
import Foundation
import SwiftUI

/// The `davincid.status.json` fields the app displays. The daemon writes the
/// file for diagnostics only, so an unreadable or older file means the pane
/// shows less, never an error.
public struct DaemonStatusFile: Equatable, Sendable {
    public let daemonID: String
    public let pid: Int32
    public let startedAt: Date
    public let phase: String
    public let clients: Int
    public let panes: Int
    public let crashRecovered: Bool
    /// The daemon's release version, when it writes one. Current daemons may
    /// omit it; the About window then leaves the line out.
    public let version: String?

    public static func parse(_ data: Data) -> DaemonStatusFile? {
        guard let value = try? JSONSerialization.jsonObject(with: data),
              let object = value as? [String: Any],
              let daemonID = object["daemon_id"] as? String,
              let pid = object["pid"] as? NSNumber,
              let started = object["started_wall_ms"] as? NSNumber,
              let phase = object["phase"] as? String
        else { return nil }
        return DaemonStatusFile(
            daemonID: daemonID,
            pid: pid.int32Value,
            startedAt: Date(timeIntervalSince1970: started.doubleValue / 1000),
            phase: phase,
            clients: (object["clients"] as? NSNumber)?.intValue ?? 0,
            panes: (object["panes"] as? NSNumber)?.intValue ?? 0,
            crashRecovered: object["crash_recovered"] as? Bool ?? false,
            version: (object["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// The daemon's phase in the words the pane uses.
    public var phaseLabel: String {
        switch phase {
        case "running": "Running"
        case "saving_layout": "Saving layout"
        case "saving_history": "Saving history"
        case "terminating": "Stopping"
        case "flushing": "Finishing"
        case "done": "Stopped"
        default: phase.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public var shortID: String {
        String(daemonID.prefix(8))
    }
}

/// The live state the sidebar's Server row shows. It is derived from the same
/// socket and status file the Server pane reads, never from a fixed string.
public enum DaemonSidebarState: Equatable {
    case running
    case starting
    case notRunning
    case versionMismatch

    public var label: String {
        switch self {
        case .running: "Running"
        case .starting: "Starting\u{2026}"
        case .notRunning: "Not running"
        case .versionMismatch: "Version mismatch"
        }
    }
}

/// Reads the local daemon's status file and socket off the main actor. The
/// socket's presence is what "running" means: the daemon unlinks it on a clean
/// stop, while the status file may remain as the last snapshot.
@MainActor
public final class DaemonStatusModel: ObservableObject {
    /// How often the Server and Developer panes re-read the daemon files
    /// while they are visible. The files are tiny and separate reads can never
    /// block the main actor.
    public static let refreshInterval: TimeInterval = 2

    @Published public private(set) var status: DaemonStatusFile?
    @Published public private(set) var socketExists = false
    @Published public private(set) var statusExists = false
    @Published public private(set) var logExists = false
    @Published public private(set) var checkedAt: Date?

    /// The daemon writes its status file, log and socket into one runtime
    /// directory. That directory is the socket's parent; it is not the
    /// directory that holds `config.toml`.
    public let stateDirectory: URL
    public let socketPath: String

    public var statusURL: URL {
        stateDirectory.appendingPathComponent("davincid.status.json")
    }

    public var logURL: URL {
        stateDirectory.appendingPathComponent("davincid.log")
    }

    public var isRunning: Bool { socketExists }

    /// The four states the Server row names. A status file this build cannot
    /// parse was written by a different daemon build, which reads as a version
    /// mismatch rather than an error. A socket without a snapshot yet is still
    /// starting.
    public var sidebarState: DaemonSidebarState {
        guard checkedAt != nil else { return .starting }
        guard socketExists else { return .notRunning }
        guard let status else { return statusExists ? .versionMismatch : .starting }
        return status.phase == "running" ? .running : .starting
    }

    /// True when the runtime directory holds any of the daemon's files, so a
    /// Finder reveal has something to show.
    public var hasRuntimeFiles: Bool { socketExists || statusExists || logExists }

    private let queue = DispatchQueue(label: "davinci.settings.daemon")

    public init(
        stateDirectory: URL? = nil,
        socketPath: String = TerminalDaemonLocator.selectedSocketPath()
    ) {
        self.socketPath = socketPath
        self.stateDirectory = stateDirectory
            ?? URL(fileURLWithPath: socketPath).deletingLastPathComponent()
    }

    public func refresh() {
        let statusURL = self.statusURL
        let logURL = self.logURL
        let socketPath = self.socketPath
        queue.async { [weak self] in
            let data = try? Data(contentsOf: statusURL, options: .mappedIfSafe)
            let parsed = data.flatMap(DaemonStatusFile.parse)
            let socket = FileManager.default.fileExists(atPath: socketPath)
            let statusFile = FileManager.default.fileExists(atPath: statusURL.path)
            let log = FileManager.default.fileExists(atPath: logURL.path)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.status = parsed
                self.socketExists = socket
                self.statusExists = statusFile
                self.logExists = log
                self.checkedAt = Date()
            }
        }
    }
}

/// Server: the local daemon that owns this Mac's sessions. It shows the real
/// status file and socket, and only the actions that are safe from here. The
/// window owns the model, so the sidebar's status row observes the same state.
struct ServerPane: View {
    @ObservedObject var daemon: DaemonStatusModel

    var body: some View {
        Form {
            Section {
                SettingsControlRow(
                    title: "Status",
                    detail: statusDetail
                ) {
                    Text(statusText)
                        .foregroundStyle(.secondary)
                }

                if daemon.isRunning, let status = daemon.status {
                    SettingsControlRow(
                        title: "Started",
                        detail: "The daemon keeps running when daVinci quits."
                    ) {
                        Text(status.startedAt.formatted(date: .abbreviated, time: .standard))
                            .foregroundStyle(.secondary)
                    }
                    SettingsControlRow(
                        title: "Process",
                        detail: "Instance \(status.shortID)"
                    ) {
                        Text(verbatim: "PID \(status.pid)")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    SettingsControlRow(
                        title: "Sessions",
                        detail: "Panes and clients attached to this daemon."
                    ) {
                        Text(verbatim: sessionsText(status))
                            .foregroundStyle(.secondary)
                    }
                }

                SettingsControlRow(
                    title: "Version",
                    detail: "The daemon ships inside this build."
                ) {
                    Text(Self.version)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Local Daemon")
            } footer: {
                SettingsFooterNote(
                    "daVinci runs one daemon for this Mac. It starts with the first terminal and owns every session."
                )
            }

            Section {
                SettingsControlRow(
                    title: "Control socket",
                    detail: displayPath(daemon.socketPath)
                ) {
                    Button("Copy") {
                        copyToPasteboard(daemon.socketPath)
                    }
                    .help("Copy the socket path")
                    .accessibilityLabel("Copy the daemon socket path")
                }

                SettingsControlRow(
                    title: "Log",
                    detail: daemon.logExists
                        ? displayPath(daemon.logURL.path)
                        : "No log file yet."
                ) {
                    Button("Open Log") {
                        NSWorkspace.shared.open(daemon.logURL)
                    }
                    .disabled(!daemon.logExists)
                }
            } header: {
                Text("Connection")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var statusText: String {
        guard daemon.isRunning else { return "Not running" }
        return daemon.status?.phaseLabel ?? "Running"
    }

    private func sessionsText(_ status: DaemonStatusFile) -> String {
        let panes = "\(status.panes) " + (status.panes == 1 ? "pane" : "panes")
        let clients = "\(status.clients) " + (status.clients == 1 ? "client" : "clients")
        return "\(panes), \(clients)"
    }

    private var statusDetail: String {
        if daemon.isRunning {
            return "The local daemon is accepting connections."
        }
        if daemon.status != nil {
            return "The daemon is not running. A new terminal starts it again."
        }
        return "The daemon starts automatically when a terminal opens."
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Development Build"
    }

    private func displayPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
