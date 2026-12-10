import AppKit
import TerminalView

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

/// How the terminal cursor is filled. `text` uses the terminal foreground;
/// `accent` uses the system accent colour.
public enum CursorColorMode: String, Sendable {
    case text
    case accent
}

/// How a pane's paper is drawn. Glass lets the window material through;
/// Paper is opaque. Reduce Transparency always falls back to paper.
public enum PaneMaterial: String, CaseIterable, Sendable {
    case glass
    case paper
}

/// When a pane shows its header controls. `focused` shows them on the focused
/// pane and while the pointer is over any pane; `always` shows them on every
/// pane.
public enum PaneHeaderControls: String, CaseIterable, Sendable {
    case focused
    case always
}

/// The app-owned preferences in `config.toml`. Every property is optional on
/// disk; `default` is what an absent file means.
public struct AppConfig: Equatable, Sendable {
    public var appearance: AppearanceMode
    public var restoreWindowFrames: Bool
    public var terminalFontFamily: String
    public var terminalFontSize: Double
    public var terminalFontWeight: TerminalFontWeight
    public var historySave: Bool
    public var showWindowOnLaunch: Bool
    public var copyOnSelect: Bool
    public var paneDimInactive: Bool
    public var paneMaterial: PaneMaterial
    public var paneHeaderControls: PaneHeaderControls
    public var cursorColor: CursorColorMode
    public var cursorBlink: Bool
    public var hideMouseWhileTyping: Bool
    public var developerMode: Bool
    public var shortcuts: ShortcutRegistry

    /// The pre-v2 `pane.translucent` spelling: Glass is the translucent
    /// material. Existing call sites read this while they move to
    /// `paneMaterial`.
    public var paneTranslucent: Bool { paneMaterial == .glass }

    public static let `default` = AppConfig(
        appearance: .system,
        restoreWindowFrames: true,
        terminalFontFamily: "Menlo",
        terminalFontSize: Double(DesignTokens.Font.monoSize),
        terminalFontWeight: .regular,
        historySave: true,
        showWindowOnLaunch: true,
        copyOnSelect: false,
        paneDimInactive: true,
        paneMaterial: .glass,
        paneHeaderControls: .focused,
        cursorColor: .text,
        cursorBlink: true,
        hideMouseWhileTyping: true,
        developerMode: false,
        shortcuts: .defaults
    )

    public init(
        appearance: AppearanceMode = .system,
        restoreWindowFrames: Bool = true,
        terminalFontFamily: String = "Menlo",
        terminalFontSize: Double = Double(DesignTokens.Font.monoSize),
        terminalFontWeight: TerminalFontWeight = .regular,
        historySave: Bool = true,
        showWindowOnLaunch: Bool = true,
        copyOnSelect: Bool = false,
        paneDimInactive: Bool = true,
        paneMaterial: PaneMaterial = .glass,
        paneHeaderControls: PaneHeaderControls = .focused,
        cursorColor: CursorColorMode = .text,
        cursorBlink: Bool = true,
        hideMouseWhileTyping: Bool = true,
        developerMode: Bool = false,
        shortcuts: ShortcutRegistry = .defaults
    ) {
        self.appearance = appearance
        self.restoreWindowFrames = restoreWindowFrames
        self.terminalFontFamily = terminalFontFamily
        self.terminalFontSize = terminalFontSize
        self.terminalFontWeight = terminalFontWeight
        self.historySave = historySave
        self.showWindowOnLaunch = showWindowOnLaunch
        self.copyOnSelect = copyOnSelect
        self.paneDimInactive = paneDimInactive
        self.paneMaterial = paneMaterial
        self.paneHeaderControls = paneHeaderControls
        self.cursorColor = cursorColor
        self.cursorBlink = cursorBlink
        self.hideMouseWhileTyping = hideMouseWhileTyping
        self.developerMode = developerMode
        self.shortcuts = shortcuts
    }
}
