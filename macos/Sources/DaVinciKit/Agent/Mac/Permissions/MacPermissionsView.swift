import AppKit
import SwiftUI

/// Settings › Ask › Permissions: one row per permission with a one-line
/// reason, its live state and a button that opens the right System Settings
/// pane. It requests nothing until Whole Mac is turned on.
public struct MacPermissionsView: View {
    @StateObject private var model: MacPermissionsModel

    public init(model: MacPermissionsModel? = nil) {
        _model = StateObject(wrappedValue: model ?? MacPermissionsModel())
    }

    public var body: some View {
        SettingsSection(
            "Permissions",
            subtitle: "Asked only after you turn Whole Mac on",
            content: {
                ForEach(MacPermissionKind.allCases) { kind in
                    SettingsControlRow(title: kind.title, detail: kind.reason) {
                        HStack(spacing: DesignTokens.Space.s) {
                            Text(model.state(for: kind).label)
                                .font(.body)
                                .foregroundStyle(.secondary)
                            Button("Open System Settings\u{2026}") {
                                model.openSystemSettings(for: kind)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.regular)
                            .accessibilityLabel("Open System Settings for \(kind.title)")
                        }
                    }
                }
            },
            footer: {
                Text("daVinci asks for each permission only when Whole Mac is turned on. You can change any of them in System Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        )
        .task { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}
