import AppKit
import SwiftUI

/// Agents: the MCP server status and a Set Up button for each installed
/// harness. Set Up opens a visible pane running `davinci setup <name> --apply`.
struct AgentsPane: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var status = SetupStatusModel()

    private let refresh = Timer.publish(
        every: SetupStatusModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    private var commands: [String: String] { model.config.agentCommands }

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection("MCP Server") {
                SettingsRowLabel("App endpoint", detail: status.status.endpointDetail)
                SettingsPathRow(
                    title: "Socket",
                    path: status.status.socketPath,
                    copyLabel: "Copy the app endpoint socket path"
                )
            } footer: {
                SettingsFooterNote(
                    "davinci mcp speaks MCP over stdio and talks only to this Mac's daemon and app endpoint."
                )
            }

            SettingsSection("Harnesses") {
                ForEach(status.status.harnesses) { harness in
                    SettingsControlRow(title: harness.title, detail: harness.detail) {
                        if harness.installed {
                            Button("Set Up") {
                                runSetup(for: harness)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.regular)
                            .accessibilityLabel("Set up \(harness.title)")
                        }
                    }
                }
            } footer: {
                SettingsFooterNote(
                    "Set Up opens a new pane and runs davinci setup for that harness there, so you can watch each change."
                )
            }

            SettingsSection("Preview") {
                SettingsRowLabel("Agents", detail: "Preview")
            }
        }
        .task { status.refresh(commands: commands) }
        .onReceive(refresh) { _ in status.refresh(commands: commands) }
    }

    /// The CLI inside this app bundle, so setup works in a fresh pane even
    /// before the pane's PATH is read, or `davinci` when there is no bundle.
    private func cliCommand() -> String {
        let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("bin/davinci")
            .path
        let path: String
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled) {
            path = bundled
        } else if let override = ProcessInfo.processInfo.environment["DAVINCI_CLI"],
                  !override.isEmpty,
                  FileManager.default.isExecutableFile(atPath: override) {
            path = override
        } else {
            path = "davinci"
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runSetup(for harness: HarnessStatus) {
        let name = "'" + harness.name.replacingOccurrences(of: "'", with: "'\\''") + "'"
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.runInNewPane("\(cliCommand()) setup \(name) --apply")
    }
}
