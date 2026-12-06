import SwiftUI

/// The settings sections in sidebar order. Each pane lists only controls the
/// app actually reads, so search terms come from those controls.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case appearance
    case terminal
    case shortcuts
    case notifications
    case machines
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .terminal: "Terminal"
        case .shortcuts: "Keys"
        case .notifications: "Notifications"
        case .machines: "Hosts"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .terminal: "apple.terminal"
        case .shortcuts: "keyboard"
        case .notifications: "bell.badge"
        case .machines: "server.rack"
        case .advanced: "slider.horizontal.3"
        }
    }

    /// Sidebar groups, separated by a gap as in System Settings.
    static let groups: [[SettingsPane]] = [
        [.general, .appearance],
        [.terminal, .shortcuts, .notifications],
        [.machines, .advanced],
    ]

    private var keywords: [String] {
        switch self {
        case .general: ["window", "restore", "position", "size", "history", "save", "scrollback"]
        case .appearance: ["theme", "light", "dark", "system", "mode", "colors"]
        case .terminal: ["font", "family", "size", "monospaced", "text"]
        case .shortcuts: ["keyboard", "keys", "shortcuts", "binding", "chord", "record"] + ShortcutAction.allCases.map(\.title)
        case .notifications: ["alerts", "finished", "permission"]
        case .machines: ["ssh", "remote", "machines", "server", "identity", "key"]
        case .advanced: ["config", "toml", "file", "finder", "errors"]
        }
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([title] + keywords).contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// The sidebar icon: a monochrome symbol in the secondary label colour.
struct SettingsSidebarIcon: View {
    let pane: SettingsPane

    var body: some View {
        Image(systemName: pane.symbol)
            .font(.system(size: DesignTokens.Icon.sidebar))
            .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
            .accessibilityHidden(true)
    }
}
