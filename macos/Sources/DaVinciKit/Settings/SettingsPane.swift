import SwiftUI

/// The settings sections in sidebar order. Each pane lists only controls the
/// app actually reads, so search terms come from those controls.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case machines
    case interface
    case themes
    case terminal
    case shortcuts
    case notifications
    case developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .machines: "Remote Hosts"
        case .interface: "Interface"
        case .themes: "Themes"
        case .terminal: "Terminal"
        case .shortcuts: "Shortcuts"
        case .notifications: "Notifications"
        case .developer: "Developer"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .machines: "globe"
        case .interface: "macwindow"
        case .themes: "paintpalette.fill"
        case .terminal: "apple.terminal.fill"
        case .shortcuts: "command"
        case .notifications: "bell.badge.fill"
        case .developer: "hammer.fill"
        }
    }

    /// The tile colour behind the symbol, from the system palette so it
    /// adapts to light, dark and Increase Contrast.
    var tint: Color {
        switch self {
        case .general: .gray
        case .machines: .purple
        case .interface: .indigo
        case .themes: .pink
        case .terminal: .green
        case .shortcuts: .gray
        case .notifications: .red
        case .developer: .blue
        }
    }

    /// Sidebar groups, separated by a gap as in System Settings.
    static let groups: [[SettingsPane]] = [
        [.general, .machines],
        [.interface, .themes],
        [.terminal, .shortcuts, .notifications],
        [.developer],
    ]

    private var keywords: [String] {
        switch self {
        case .general: ["version", "update", "check", "launch", "window", "start"]
        case .machines: ["ssh", "remote", "machines", "server", "host", "identity", "key"]
        case .interface: ["appearance", "light", "dark", "system", "mode", "window", "restore", "position", "size"]
        case .themes: ["theme", "palette", "colors", "colours", "light", "dark"]
        case .terminal: ["font", "family", "size", "monospaced", "text", "copy", "selection", "history", "scrollback"]
        case .shortcuts:
            ["keyboard", "keys", "binding", "chord", "record"]
                + ShortcutAction.allCases.map(\.title)
        case .notifications: ["alerts", "finished", "permission", "sound"]
        case .developer: ["config", "toml", "file", "finder", "socket", "diagnostics", "debug"]
        }
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([title] + keywords).contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// The sidebar icon: a white symbol on a rounded tile of the pane's system
/// colour, the convention of the macOS Settings sidebar.
struct SettingsSidebarIcon: View {
    let pane: SettingsPane

    var body: some View {
        Image(systemName: pane.symbol)
            .font(.system(size: DesignTokens.Icon.settingsGlyph, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: DesignTokens.Icon.settingsTile, height: DesignTokens.Icon.settingsTile)
            .background(
                pane.tint.gradient,
                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.settingsTile, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}
