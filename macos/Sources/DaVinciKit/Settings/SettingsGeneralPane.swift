import AppKit
import SwiftUI

/// General: the app summary with the real update check, and the launch
/// preference. Every control reads a config key the app applies at launch.
struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    private let updatesAvailable = UpdateConfiguration.current() != nil

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .general)
    }

    private var showsSummary: Bool {
        filter.showsRow(["version", "update", "check", "summary", "about"])
    }

    private var showsLaunch: Bool {
        filter.shows(.showWindowOnLaunch)
    }

    var body: some View {
        SettingsForm(model: model) {
            if showsSummary {
                Section {
                    LabeledContent {
                        Button("Check Now") {
                            UpdateMenuController.shared.checkForUpdates(nil)
                        }
                        .disabled(!updatesAvailable)
                    } label: {
                        HStack(spacing: DesignTokens.Space.l) {
                            Image(nsImage: NSApp.applicationIconImage)
                                .resizable()
                                .frame(
                                    width: DesignTokens.Icon.appIcon,
                                    height: DesignTokens.Icon.appIcon
                                )
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                                Text("daVinci \(Self.version)")
                                    .font(.headline)
                                Text(
                                    updatesAvailable
                                        ? "Updates are signed and checked before they install."
                                        : "This build does not check for updates."
                                )
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if showsLaunch {
                Section("Startup") {
                    SettingsToggle(
                        model: model,
                        flag: .showWindowOnLaunch,
                        title: "Show window on launch",
                        detail: "When off, sessions keep running and the Dock icon opens a window."
                    )
                }
            }

            if filter.filtersControls, !showsSummary, !showsLaunch {
                SettingsNoMatches(query: query)
            }
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Development Build"
    }
}
