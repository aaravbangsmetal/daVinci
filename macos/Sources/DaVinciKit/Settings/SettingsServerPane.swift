import AppKit
import CDavinci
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
    /// The daemon's release version. Daemons older than the field omit it; the
    /// About window then leaves the line out and the Server row reports a
    /// version mismatch.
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

    /// The release of the daemon bundled with this app. The client library and
    /// `davincid` are built from the same VERSION file.
    public nonisolated static let bundledVersion: String? =
        davinci_client_version().map { String(cString: $0) }

    /// The four states the Server row names. A status file that this build
    /// cannot parse, or that names another release or none, was written by a
    /// different daemon build. That reads as a version mismatch rather than an
    /// error. A socket without a snapshot yet is still starting.
    public var sidebarState: DaemonSidebarState {
        guard checkedAt != nil else { return .starting }
        guard socketExists else { return .notRunning }
        guard let status else { return statusExists ? .versionMismatch : .starting }
        guard status.version == Self.bundledVersion else { return .versionMismatch }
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

/// The Server page: the running daemon's live state, its socket, the installed
/// version and the two safe diagnostics actions. Stopping the daemon would end
/// the owner's sessions, so the page offers no stop or restart.
struct ServerPane: View {
    @ObservedObject var daemon: DaemonStatusModel

    @State private var starting = false
    @State private var startError: String?

    var body: some View {
        SettingsStaticForm {
            Section {
                ServerStatusRow(
                    daemon: daemon,
                    starting: starting,
                    start: start
                )
                if let startError {
                    Label(startError, systemImage: "exclamationmark.triangle.fill")
                        .font(Font(DesignTokens.Font.caption1))
                        .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
                }
            }

            Section {
                SettingsPathRow(
                    title: "Socket",
                    path: daemon.socketPath,
                    copyLabel: "Copy the server socket path"
                )
            }

            SettingsSection("Server Version") {
                ServerInstalledRow(
                    version: Self.versionText(status: daemon.status),
                    socketPath: daemon.socketPath,
                    pid: daemon.status?.pid
                )
                ServerCompatibilityRow(
                    compatible: daemon.sidebarState != .versionMismatch,
                    releases: Self.releasesURL
                )
            }

            SettingsSection("Diagnostics") {
                ServerDiagnosticRow(
                    title: "Log",
                    detail: daemon.logExists
                        ? displayPath(daemon.logURL.path)
                        : "No log file yet.",
                    actionTitle: "Open Log",
                    isEnabled: daemon.logExists
                ) {
                    NSWorkspace.shared.open(daemon.logURL)
                }
                ServerDiagnosticRow(
                    title: "Runtime folder",
                    detail: daemon.hasRuntimeFiles
                        ? displayPath(daemon.stateDirectory.path)
                        : "No server files yet.",
                    actionTitle: "Reveal in Finder",
                    isEnabled: daemon.socketExists
                ) {
                    NSWorkspace.shared.activateFileViewerSelecting([
                        URL(fileURLWithPath: daemon.socketPath)
                    ])
                }
            }
        }
        .task { daemon.refresh() }
    }

    private func start() {
        guard !starting else { return }
        starting = true
        startError = nil
        let path = daemon.socketPath
        Task {
            let started = await Task.detached(priority: .userInitiated) {
                (try? TerminalDaemonLocator.ensureDaemon(at: path)) != nil
            }.value
            starting = false
            daemon.refresh()
            if !started {
                startError = "The server did not start. Check that davincid is installed."
            }
        }
    }

    static func runningDuration(from start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    static func versionText(status: DaemonStatusFile?) -> String {
        if let version = status?.version { return version }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Development Build"
    }

    private static var releasesURL: URL? {
        AppLinks.repository?.appending(path: "releases")
    }

    private func displayPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

private struct ServerStatusRow: View {
    @ObservedObject var daemon: DaemonStatusModel
    let starting: Bool
    let start: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.Space.l) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(
                    width: DesignTokens.SettingsGeneral.appIcon,
                    height: DesignTokens.SettingsGeneral.appIcon
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text("daVinci Server")
                    .font(Font(DesignTokens.Font.headline))
                Text(subtitle)
                    .font(Font(DesignTokens.Font.caption1))
                    .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
            }
            Spacer(minLength: DesignTokens.Space.l)
            SettingsHelpButton(text: helpText)
            if !daemon.isRunning {
                if starting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Start Server", action: start)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.regular)
                }
            }
        }
        .settingsRowChrome(twoLine: true)
    }

    private var subtitle: String {
        guard daemon.checkedAt != nil else { return DaemonSidebarState.starting.label }
        guard daemon.isRunning else { return DaemonSidebarState.notRunning.label }
        guard let status = daemon.status else { return DaemonSidebarState.versionMismatch.label }
        return "Running for "
            + ServerPane.runningDuration(from: status.startedAt, now: Date())
    }

    private var helpText: String {
        var lines = ["Socket: \(daemon.socketPath)"]
        if let status = daemon.status {
            lines.append("PID: \(status.pid)")
            lines.append(
                "Started: \(status.startedAt.formatted(date: .abbreviated, time: .standard))"
            )
        }
        if !daemon.isRunning {
            lines.append("The server is not running.")
        }
        return lines.joined(separator: "\n")
    }
}


private struct ServerInstalledRow: View {
    let version: String
    let socketPath: String
    let pid: Int32?

    var body: some View {
        HStack(spacing: DesignTokens.Space.l) {
            SettingsRowLabel("Installed", detail: "Bundled with daVinci.")
            Spacer(minLength: DesignTokens.Space.l)
            Text(version)
                .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
            SettingsHelpButton(text: helpText)
        }
        .settingsRowChrome(twoLine: true)
    }

    private var helpText: String {
        var lines = ["The server ships inside this build and updates with the app."]
        lines.append("Socket: \(socketPath)")
        if let pid { lines.append("PID: \(pid)") }
        return lines.joined(separator: "\n")
    }
}

private struct ServerCompatibilityRow: View {
    let compatible: Bool
    let releases: URL?

    var body: some View {
        HStack(spacing: DesignTokens.Space.s) {
            Image(systemName: compatible ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: DesignTokens.SettingsGeneral.statusGlyph))
                .foregroundStyle(
                    Color(
                        nsColor: compatible
                            ? DesignTokens.Text.secondary
                            : DesignTokens.Color.settingsStatusConnecting
                    )
                )
                .accessibilityHidden(true)
            Text(
                compatible
                    ? "Fully compatible with this app version"
                    : "Restart daVinci to update the server."
            )
            Spacer(minLength: DesignTokens.Space.l)
            if let releases {
                Button("What's New") {
                    NSWorkspace.shared.open(releases)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
                .accessibilityHint("Opens the releases page")
            }
        }
        .settingsRowChrome()
    }
}

/// A diagnostic row: the name and its live path above a capsule action, the
/// same row shape the Configuration File card uses.
private struct ServerDiagnosticRow: View {
    let title: String
    let detail: String
    let actionTitle: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.Space.l) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(verbatim: detail)
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .disabled(!isEnabled)
        }
        .settingsRowChrome(twoLine: true)
    }
}
