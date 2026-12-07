import AppKit

/// How daVinci's own windows and menus follow the system appearance. Terminal
/// palettes and color-scheme reporting are a separate theme concern (P13.2).
public enum AppearanceMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    /// `nil` asks AppKit to follow the system, which is the only correct
    /// default for an app that has no required configuration.
    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// The app-owned preferences in `config.toml`. Every property is optional on
/// disk; `default` is what an absent file means.
public struct AppConfig: Equatable, Sendable {
    public var appearance: AppearanceMode
    public var restoreWindowFrames: Bool
    public var terminalFontFamily: String
    public var terminalFontSize: Double
    public var historySave: Bool
    public var showWindowOnLaunch: Bool
    public var copyOnSelect: Bool
    public var developerMode: Bool
    public var shortcuts: ShortcutRegistry

    public static let `default` = AppConfig(
        appearance: .system,
        restoreWindowFrames: true,
        terminalFontFamily: "",
        terminalFontSize: 13,
        historySave: true,
        showWindowOnLaunch: true,
        copyOnSelect: false,
        developerMode: false,
        shortcuts: .defaults
    )

    public init(
        appearance: AppearanceMode = .system,
        restoreWindowFrames: Bool = true,
        terminalFontFamily: String = "",
        terminalFontSize: Double = 13,
        historySave: Bool = true,
        showWindowOnLaunch: Bool = true,
        copyOnSelect: Bool = false,
        developerMode: Bool = false,
        shortcuts: ShortcutRegistry = .defaults
    ) {
        self.appearance = appearance
        self.restoreWindowFrames = restoreWindowFrames
        self.terminalFontFamily = terminalFontFamily
        self.terminalFontSize = terminalFontSize
        self.historySave = historySave
        self.showWindowOnLaunch = showWindowOnLaunch
        self.copyOnSelect = copyOnSelect
        self.developerMode = developerMode
        self.shortcuts = shortcuts
    }
}
