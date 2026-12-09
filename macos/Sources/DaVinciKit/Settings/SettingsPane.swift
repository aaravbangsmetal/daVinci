import AppKit
import SwiftUI

/// The settings sections in sidebar order. Each pane lists only controls the
/// app actually reads, so search terms come from those controls.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case server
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
        case .server: "Server"
        case .general: "General"
        case .interface: "Interface"
        case .themes: "Themes"
        case .terminal: "Terminal"
        case .shortcuts: "Shortcuts"
        case .notifications: "Notifications"
        case .machines: "Remote Hosts"
        case .developer: "Developer"
        }
    }

    /// A standard SF Symbol. The sidebar shows it in the accent colour at the
    /// system size, so it stays monochrome and matches the other list rows.
    var symbol: String {
        switch self {
        case .server: "server.rack"
        case .general: "gearshape"
        case .interface: "macwindow"
        case .themes: "paintpalette"
        case .terminal: "terminal"
        case .shortcuts: "command"
        case .notifications: "bell"
        case .machines: "network"
        case .developer: "hammer"
        }
    }

    /// The category tint of the row's symbol tile. These are the only tinted
    /// chrome colours in the app, so the appearance and Increase Contrast
    /// resolve in the system colour.
    var tileColor: NSColor {
        switch self {
        case .server: DesignTokens.Color.settingsTileIndigo
        case .general: DesignTokens.Color.settingsTileBlue
        case .interface: DesignTokens.Color.settingsTileTeal
        case .themes: DesignTokens.Color.settingsTilePurple
        case .terminal: DesignTokens.Color.settingsTileGreen
        case .shortcuts: DesignTokens.Color.settingsTileOrange
        case .notifications: DesignTokens.Color.settingsTileRed
        case .machines: DesignTokens.Color.settingsTileIndigo
        case .developer: DesignTokens.Color.settingsTileBlue
        }
    }

    /// The controls the pane presents. Checks use this to keep a setting in
    /// one pane, and the search terms are derived from the same list.
    var controls: Set<SettingsControl> {
        switch self {
        case .server: []
        case .general: [.showWindowOnLaunch]
        case .interface: [
            .restoreWindowFrames, .dimInactivePanes, .paneMaterial,
            .paneHeaderControls,
        ]
        case .themes: [.appearance]
        case .terminal: [
            .fontFamily, .fontSize, .copyOnSelect, .saveHistory,
            .cursorColor, .cursorBlink, .hidePointerWhileTyping,
        ]
        case .shortcuts, .notifications, .machines: []
        case .developer: [.developerMode]
        }
    }

    /// The first sidebar row. It is drawn as a two-line status row rather than
    /// one of the group rows, so Server appears once and leads the list.
    static let statusPane: SettingsPane = .server

    /// Sidebar groups, separated by a gap as in System Settings. Server is not
    /// here; the status row above the groups owns it.
    static let groups: [[SettingsPane]] = [
        [.general, .machines, .interface, .themes, .terminal],
        [.shortcuts, .notifications],
        [.developer],
    ]

    private var sectionKeywords: [String] {
        switch self {
        case .server: ["daemon", "server", "local", "status", "socket", "log", "version", "pid", "running"]
        case .general: ["version", "update", "check", "launch", "window", "start"]
        case .interface: ["window", "restore", "position", "size"]
        case .themes: ["theme", "palette", "colors", "colours", "light", "dark"]
        case .terminal: ["family", "size", "monospaced", "text", "selection", "history", "scrollback"]
        case .shortcuts:
            ["keyboard", "keys", "binding", "chord", "record"]
                + ShortcutAction.allCases.map(\.title)
        case .notifications: ["alerts", "finished", "permission", "sound", "system"]
        case .machines: ["ssh", "remote", "machines", "host", "identity", "key", "connect", "agent"]
        case .developer: ["config", "toml", "file", "finder", "socket", "diagnostics", "debug", "log"]
        }
    }

    private var keywords: [String] {
        sectionKeywords + controls.flatMap(\.keywords)
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([title] + keywords).contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// One editable setting. The raw name is the search term and the check label;
/// the view presents it with a system control.
enum SettingsControl: String, CaseIterable, Sendable {
    case appearance
    case restoreWindowFrames
    case dimInactivePanes
    case paneMaterial
    case paneHeaderControls
    case fontFamily
    case fontSize
    case copyOnSelect
    case saveHistory
    case cursorColor
    case cursorBlink
    case hidePointerWhileTyping
    case showWindowOnLaunch
    case developerMode

    var keywords: [String] {
        switch self {
        case .appearance: ["appearance", "light", "dark", "system", "mode"]
        case .restoreWindowFrames: ["remember", "restore", "position", "size"]
        case .dimInactivePanes: ["dim", "inactive", "focus", "unfocused", "panes"]
        case .paneMaterial: ["material", "glass", "paper", "translucent", "transparent", "panes"]
        case .paneHeaderControls: ["header", "controls", "hover", "focused", "always", "panes"]
        case .fontFamily: ["font", "family", "face", "monospaced"]
        case .fontSize: ["font", "size", "points", "text"]
        case .copyOnSelect: ["copy", "selection", "clipboard"]
        case .saveHistory: ["save", "history", "scrollback", "restore"]
        case .cursorColor: ["cursor", "colour", "color", "accent", "text"]
        case .cursorBlink: ["cursor", "blink", "animation"]
        case .hidePointerWhileTyping: ["pointer", "mouse", "cursor", "typing", "hide"]
        case .showWindowOnLaunch: ["launch", "startup", "window", "show"]
        case .developerMode: ["developer", "debug", "diagnostics"]
        }
    }
}

extension AppearanceMode {
    var settingsTitle: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
