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
        case .shortcuts: "Shortcuts"
        case .notifications: "Notifications"
        case .machines: "Machines"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "circle.lefthalf.filled"
        case .terminal: "apple.terminal.fill"
        case .shortcuts: "command"
        case .notifications: "bell.badge.fill"
        case .machines: "network"
        case .advanced: "slider.horizontal.3"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .appearance: .blue
        case .terminal: .green
        case .shortcuts: .indigo
        case .notifications: .red
        case .machines: .teal
        case .advanced: .orange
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
        case .shortcuts: ["keyboard", "keys", "binding", "chord"] + ShortcutAction.allCases.map(\.title)
        case .notifications: ["alerts", "finished", "permission"]
        case .machines: ["ssh", "remote", "host", "server", "identity", "key"]
        case .advanced: ["config", "toml", "file", "finder", "errors"]
        }
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([title] + keywords).contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// A coloured continuous-corner tile behind a white SF Symbol, the sidebar
/// icon treatment System Settings uses.
struct SettingsIconTile: View {
    let pane: SettingsPane
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(pane.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: pane.symbol)
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}
