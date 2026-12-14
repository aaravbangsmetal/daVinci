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

/// Where `ssh` finds keys. `system` keeps the socket launchd handed the app,
/// `none` removes the agent so only key files are used, and `custom` uses one
/// socket path. The choice becomes `SSH_AUTH_SOCK` for every ssh process the
/// app starts.
public enum SSHAgentChoice: String, CaseIterable, Sendable {
    case system
    case none
    case custom

    public var settingsTitle: String {
        switch self {
        case .system: "System"
        case .none: "None"
        case .custom: "Custom"
        }
    }
}

/// How wide the one gap around and between pane cards is. `comfortable` is the
/// shipped token; `compact` keeps the same single-gap rule at a smaller step.
public enum PaneSpacing: String, CaseIterable, Sendable {
    case comfortable
    case compact

    /// The one gap the card edges and dividers share.
    public var gap: CGFloat {
        switch self {
        case .comfortable: DesignTokens.Space.paneGap
        case .compact: DesignTokens.Space.paneGapCompact
        }
    }
}

/// Which signed release feed Check for Updates reads. `stable` accepts only
/// stable releases; `beta` opts in to pre-release beta builds when a beta feed
/// or beta manifest is present.
public enum UpdateChannel: String, CaseIterable, Sendable {
    case stable
    case beta

    public var settingsTitle: String {
        switch self {
        case .stable: "Stable"
        case .beta: "Beta"
        }
    }

    /// Whether a signed manifest for `feedChannel` satisfies this choice.
    /// Stable never installs a beta release; beta accepts both beta and newer
    /// stable releases.
    public func accepts(_ feedChannel: String) -> Bool {
        switch self {
        case .stable: feedChannel == "stable"
        case .beta: feedChannel == "beta" || feedChannel == "stable"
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
    public var terminalFontWeight: TerminalFontWeight
    /// The face within the family, by PostScript name or font-panel label.
    /// Empty lets `terminalFontWeight` pick it.
    public var terminalFontStyle: String
    /// A percentage adjustment to the face's own line, −20 through +100.
    public var terminalFontLineHeight: Double
    /// A percentage adjustment to the face's own advance, −10 through +30.
    public var terminalFontCellWidth: Double
    /// Whether CoreText shapes programming ligatures in the terminal grid.
    public var terminalFontLigatures: Bool
    /// Preferred fixed-pitch fallback family for clusters missing from the
    /// primary face. Empty uses the automatic fallback order.
    public var terminalFontFallback: String
    /// The theme that paints the light appearance. A custom theme name is
    /// resolved against the themes directory; a missing name falls back to
    /// the shipped Daylight palette.
    public var themeLight: String
    /// The theme that paints the dark appearance. The fallback is Midnight.
    public var themeDark: String
    public var historySave: Bool
    public var showWindowOnLaunch: Bool
    public var copyOnSelect: Bool
    public var paneDimInactive: Bool
    /// How far an inactive pane recedes, from 0 through 0.6.
    public var paneDimAmount: Double
    public var paneMaterial: PaneMaterial
    public var paneHeaderControls: PaneHeaderControls
    public var paneSpacing: PaneSpacing
    /// Tint the chrome with the active terminal theme's background. Off uses
    /// the neutral system surfaces instead.
    public var tintWithTheme: Bool
    public var cursorColor: CursorColorMode
    public var cursorStyle: TerminalCursorStyle
    public var cursorBlinkSpeed: TerminalCursorBlinkSpeed
    public var cursorForceStyle: Bool
    public var minimumTextContrast: Bool
    public var displayP3: Bool
    public var extendedPaletteMode: ExtendedPaletteMode
    public var hideMouseWhileTyping: Bool
    public var sshAgent: SSHAgentChoice
    public var sshAgentSocket: String
    public var updateChannel: UpdateChannel
    public var developerMode: Bool
    /// Toast position, the activity channel switches and their sound volume.
    public var notifications: NotificationPreferences
    public var shortcuts: ShortcutRegistry

    /// The old boolean spelling of `terminal.cursor.blink`: true is Normal
    /// and false is Off. Settings and the loader use the speed.
    public var cursorBlink: Bool {
        get { cursorBlinkSpeed != .off }
        set { cursorBlinkSpeed = newValue ? .normal : .off }
    }

    /// The pre-v2 `pane.translucent` spelling: Glass is the translucent
    /// material. Existing call sites read this while they move to
    /// `paneMaterial`.
    public var paneTranslucent: Bool { paneMaterial == .glass }

    /// The accepted `pane.dimAmount` range: no veil through a strong one, kept
    /// below half so inactive text never loses its contrast.
    public static let paneDimAmountRange: ClosedRange<Double> = 0...0.6

    public static let `default` = AppConfig(
        appearance: .system,
        restoreWindowFrames: true,
        terminalFontFamily: TerminalFont.defaultFamily,
        terminalFontSize: Double(DesignTokens.Font.monoSize),
        terminalFontWeight: .automatic,
        terminalFontStyle: "",
        terminalFontLineHeight: 0,
        terminalFontCellWidth: 0,
        terminalFontLigatures: true,
        terminalFontFallback: "",
        themeLight: BuiltInThemes.defaultLightName,
        themeDark: BuiltInThemes.defaultDarkName,
        historySave: true,
        showWindowOnLaunch: true,
        copyOnSelect: false,
        paneDimInactive: true,
        paneDimAmount: Double(DesignTokens.Focus.inactiveDim),
        paneMaterial: .glass,
        paneHeaderControls: .focused,
        paneSpacing: .comfortable,
        tintWithTheme: true,
        cursorColor: .text,
        cursorStyle: .block,
        cursorBlinkSpeed: .normal,
        cursorForceStyle: false,
        minimumTextContrast: false,
        displayP3: false,
        extendedPaletteMode: .standard,
        hideMouseWhileTyping: true,
        sshAgent: .system,
        sshAgentSocket: "",
        updateChannel: .stable,
        developerMode: false,
        notifications: .default,
        shortcuts: .defaults
    )

    public init(
        appearance: AppearanceMode = .system,
        restoreWindowFrames: Bool = true,
        terminalFontFamily: String = TerminalFont.defaultFamily,
        terminalFontSize: Double = Double(DesignTokens.Font.monoSize),
        terminalFontWeight: TerminalFontWeight = .automatic,
        terminalFontStyle: String = "",
        terminalFontLineHeight: Double = 0,
        terminalFontCellWidth: Double = 0,
        terminalFontLigatures: Bool = true,
        terminalFontFallback: String = "",
        themeLight: String = BuiltInThemes.defaultLightName,
        themeDark: String = BuiltInThemes.defaultDarkName,
        historySave: Bool = true,
        showWindowOnLaunch: Bool = true,
        copyOnSelect: Bool = false,
        paneDimInactive: Bool = true,
        paneDimAmount: Double = Double(DesignTokens.Focus.inactiveDim),
        paneMaterial: PaneMaterial = .glass,
        paneHeaderControls: PaneHeaderControls = .focused,
        paneSpacing: PaneSpacing = .comfortable,
        tintWithTheme: Bool = true,
        cursorColor: CursorColorMode = .text,
        cursorStyle: TerminalCursorStyle = .block,
        cursorBlinkSpeed: TerminalCursorBlinkSpeed = .normal,
        cursorForceStyle: Bool = false,
        minimumTextContrast: Bool = false,
        displayP3: Bool = false,
        extendedPaletteMode: ExtendedPaletteMode = .standard,
        hideMouseWhileTyping: Bool = true,
        sshAgent: SSHAgentChoice = .system,
        sshAgentSocket: String = "",
        updateChannel: UpdateChannel = .stable,
        developerMode: Bool = false,
        notifications: NotificationPreferences = .default,
        shortcuts: ShortcutRegistry = .defaults
    ) {
        self.appearance = appearance
        self.restoreWindowFrames = restoreWindowFrames
        self.terminalFontFamily = terminalFontFamily
        self.terminalFontSize = terminalFontSize
        self.terminalFontWeight = terminalFontWeight
        self.terminalFontStyle = terminalFontStyle
        self.terminalFontLineHeight = terminalFontLineHeight
        self.terminalFontCellWidth = terminalFontCellWidth
        self.terminalFontLigatures = terminalFontLigatures
        self.terminalFontFallback = terminalFontFallback
        self.themeLight = themeLight
        self.themeDark = themeDark
        self.historySave = historySave
        self.showWindowOnLaunch = showWindowOnLaunch
        self.copyOnSelect = copyOnSelect
        self.paneDimInactive = paneDimInactive
        self.paneDimAmount = paneDimAmount
        self.paneMaterial = paneMaterial
        self.paneHeaderControls = paneHeaderControls
        self.paneSpacing = paneSpacing
        self.tintWithTheme = tintWithTheme
        self.cursorColor = cursorColor
        self.cursorStyle = cursorStyle
        self.cursorBlinkSpeed = cursorBlinkSpeed
        self.cursorForceStyle = cursorForceStyle
        self.minimumTextContrast = minimumTextContrast
        self.displayP3 = displayP3
        self.extendedPaletteMode = extendedPaletteMode
        self.hideMouseWhileTyping = hideMouseWhileTyping
        self.sshAgent = sshAgent
        self.sshAgentSocket = sshAgentSocket
        self.updateChannel = updateChannel
        self.developerMode = developerMode
        self.notifications = notifications
        self.shortcuts = shortcuts
    }
}
