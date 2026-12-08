import AppKit
import Foundation
import SwiftUI

/// Notifications: the real system permission and the finished-command alert
/// behaviour. macOS owns alert style, sounds and badges, so the pane shows
/// their state instead of inventing controls the app does not have.
struct NotificationsPane: View {
    @State private var permission: NotificationPermission?
    @State private var requesting = false

    private var thresholdText: String {
        let seconds = FinishedNoticePolicy.defaultThreshold
        return seconds == seconds.rounded()
            ? "\(Int(seconds))"
            : String(format: "%.1f", seconds)
    }

    var body: some View {
        Form {
            Section {
                SettingsControlRow(
                    title: "Command finished alerts",
                    detail: "An alert when a command runs longer than \(thresholdText) seconds in a pane you can't see."
                ) {
                    Text(permission?.settingsLabel ?? "Checking\u{2026}")
                        .foregroundStyle(.secondary)
                }
                SettingsControlRow(
                    title: "System permission",
                    detail: permissionDetail
                ) {
                    if permission == .notDetermined {
                        Button("Allow Notifications\u{2026}", action: request)
                            .disabled(requesting)
                    } else {
                        Button("Open System Settings\u{2026}", action: openSystemSettings)
                    }
                }
            } header: {
                Text("System Notifications")
            } footer: {
                SettingsFooterNote(
                    "macOS controls how alerts look and sound. daVinci never puts terminal text in an alert."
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

    private var permissionDetail: String {
        switch permission {
        case .allowed:
            "daVinci can post alerts in Notification Center."
        case .denied:
            "Alerts are turned off in System Settings."
        case .notDetermined:
            "macOS asks the first time daVinci needs to show an alert."
        case nil:
            "Checking\u{2026}"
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

    private func request() {
        guard !requesting, Bundle.main.bundleIdentifier != nil else { return }
        requesting = true
        Task {
            let result = await SystemNotificationPermission().requestPermission()
            permission = result
            requesting = false
        }
    }

    private func openSystemSettings() {
        var text = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let bundle = Bundle.main.bundleIdentifier,
           let escaped = bundle.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            text += "?id=\(escaped)"
        }
        guard let url = URL(string: text) else { return }
        NSWorkspace.shared.open(url)
    }
}

public extension NotificationPermission {
    /// The one-line state the Settings pane shows.
    var settingsLabel: String {
        switch self {
        case .allowed: "On"
        case .denied: "Off"
        case .notDetermined: "Needs permission"
        }
    }
}
