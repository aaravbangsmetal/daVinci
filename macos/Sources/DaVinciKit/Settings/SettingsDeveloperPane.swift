import AppKit
import SwiftUI

/// Developer: the real developer flag, the config file and, when developer
/// mode is on, the daemon's control socket.
struct DeveloperPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            Section("Developer") {
                SettingsToggle(
                    model: model,
                    flag: .developerMode,
                    title: "Developer mode",
                    detail: "Show connection details for debugging."
                )
            }

            Section("Configuration File") {
                LabeledContent("Location") {
                    Text(displayPath(model.fileURL.path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                LabeledContent {
                    HStack {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
                        }
                        Button("Open") {
                            NSWorkspace.shared.open(model.fileURL)
                        }
                    }
                } label: {
                    SettingsRowLabel(
                        "config.toml",
                        detail: "Hand edits apply live. A line that can't be used is reported here."
                    )
                }
            }

            if model.developerMode {
                Section("Daemon") {
                    LabeledContent {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(
                                TerminalDaemonLocator.selectedSocketPath(),
                                forType: .string
                            )
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("Copy the socket path")
                        .accessibilityLabel("Copy the socket path")
                    } label: {
                        SettingsRowLabel(
                            "Control socket",
                            detail: displayPath(TerminalDaemonLocator.selectedSocketPath())
                        )
                    }
                }
            }
        }
    }

    private func displayPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}
