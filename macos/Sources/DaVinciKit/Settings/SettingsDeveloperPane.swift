import AppKit
import Combine
import Foundation
import SwiftUI

/// Developer: the real developer flag, the config file every setting writes,
/// and — while developer mode is on — the daemon files and a diagnostics
/// summary. There are no experimental flags in this build.
struct DeveloperPane: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var daemon = DaemonStatusModel()

    private let refresh = Timer.publish(
        every: DaemonStatusModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    var body: some View {
        SettingsForm(model: model) {
            Section {
                SettingsToggle(
                    model: model,
                    flag: .developerMode,
                    title: "Developer mode",
                    detail: "Show daemon files, diagnostics and connection details."
                )
            } header: {
                Text("Developer Mode")
            } footer: {
                SettingsFooterNote("This build has no experimental settings.")
            }

            Section("Configuration File") {
                LabeledContent("Location") {
                    Text(displayPath(model.fileURL.path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                SettingsControlRow(
                    title: "config.toml",
                    detail: "Hand edits apply live. A line that can't be used is reported in this window."
                ) {
                    HStack {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
                        }
                        Button("Open") {
                            NSWorkspace.shared.open(model.fileURL)
                        }
                    }
                }
            }

            if model.developerMode {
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
                        title: "Status file",
                        detail: daemon.statusExists
                            ? displayPath(daemon.statusURL.path)
                            : "No status file yet."
                    ) {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([daemon.statusURL])
                        }
                        .disabled(!daemon.statusExists)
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
                    Text("Daemon")
                } footer: {
                    SettingsFooterNote(
                        "The status file is the daemon's own snapshot. The log is a bounded event log with no terminal contents."
                    )
                }

                Section {
                    SettingsControlRow(
                        title: "Diagnostics",
                        detail: "Copy the app version, macOS version and local daemon state. No terminal contents or paths."
                    ) {
                        Button("Copy Summary") {
                            copyToPasteboard(diagnosticsSummary)
                        }
                    }
                    SettingsControlRow(
                        title: "Server files",
                        detail: daemon.hasRuntimeFiles
                            ? displayPath(daemon.stateDirectory.path)
                            : "No daemon files yet."
                    ) {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([daemon.stateDirectory])
                        }
                        .disabled(!daemon.hasRuntimeFiles)
                    }
                } header: {
                    Text("Diagnostics")
                }

                if let status = daemon.status, daemon.isRunning {
                    Section {
                        SettingsControlRow(title: "Phase", detail: "The daemon's current lifecycle phase.") {
                            Text(status.phaseLabel)
                                .foregroundStyle(.secondary)
                        }
                        SettingsControlRow(title: "Started", detail: "Instance \(status.shortID)") {
                            Text(status.startedAt.formatted(date: .abbreviated, time: .standard))
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Daemon State")
                    }
                }
            }
        }
        .task { daemon.refresh() }
        .onReceive(refresh) { _ in
            guard model.developerMode else { return }
            daemon.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            daemon.refresh()
        }
    }

    private var diagnosticsSummary: String {
        var lines = [
            "daVinci \(Self.appVersion)",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
        ]
        if daemon.isRunning {
            lines.append("Local daemon: running")
            if let status = daemon.status {
                lines.append("Phase: \(status.phaseLabel)")
                lines.append("PID: \(status.pid)")
                lines.append("Started: \(status.startedAt.formatted(.iso8601))")
                lines.append("Panes: \(status.panes), clients: \(status.clients)")
                lines.append("Crash recovered: \(status.crashRecovered ? "yes" : "no")")
            }
        } else {
            lines.append("Local daemon: not running")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static var appVersion: String {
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
