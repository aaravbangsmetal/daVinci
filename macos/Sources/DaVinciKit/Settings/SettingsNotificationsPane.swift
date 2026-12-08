import AppKit
import SwiftUI

/// Notifications: only the real system-notification permission and the
/// finished-command alert. macOS owns the alert style, sounds and badges.
struct NotificationsPane: View {
    @State private var permission: NotificationPermission?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(statusText).foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(
                        "Command finished alerts",
                        detail: "An alert when a long command finishes in a pane you can't see."
                    )
                }
                if permission == .notDetermined {
                    LabeledContent("Permission") {
                        Button("Allow Notifications\u{2026}") {
                            Task { permission = await SystemNotificationPermission().requestPermission() }
                        }
                    }
                } else {
                    LabeledContent("Alert style, sounds and badges") {
                        Button("Open System Settings\u{2026}") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } header: {
                Text("System Notifications")
            } footer: {
                SettingsFooterNote(
                    "macOS decides how alerts look and sound. daVinci never shows terminal text in an alert."
                )
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    /// The notification center needs an app bundle; an unbundled test run
    /// shows the undecided state instead of asking.
    private func refresh() async {
        guard Bundle.main.bundleIdentifier != nil else {
            permission = .notDetermined
            return
        }
        permission = await SystemNotificationPermission().permission()
    }

    private var statusText: String {
        switch permission {
        case .allowed: "On"
        case .denied: "Off in System Settings"
        case .notDetermined: "Not set up"
        case nil: ""
        }
    }
}
