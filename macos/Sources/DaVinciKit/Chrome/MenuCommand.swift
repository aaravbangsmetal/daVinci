import AppKit
import Foundation

/// One app-chrome command. Menu items carry the raw value in
/// `representedObject`, so one action can route every custom item and the
/// validator can decide its enabled and checked state without a responder.
public enum MenuCommand: String, CaseIterable, Sendable {
    case about
    case settings
    case checkForUpdates
    case newSession
    case newWindow
    case newTab
    case closeTab
    case nextTab
    case previousTab
    case closeSession
    case renameSession
    case goToDirectory
    case addRemoteHost
    case closeWindow
    case reopen
    case undo
    case redo
    case copy
    case paste
    case selectAll
    case find
    case finder
    case splitRight
    case splitDown
    case closePane
    case focusLeft
    case focusRight
    case focusUp
    case focusDown
    case zoomPane
    case equalizePanes
    case toggleFullScreen
    case appearanceSystem
    case appearanceLight
    case appearanceDark
    case increaseFont
    case decreaseFont
    case resetFont
    case help
    case keyboardShortcuts
}

/// Everything menu validation needs. It is a value, so a menu update cannot
/// observe a half-changed window.
public struct MenuContext: Equatable, Sendable {
    public var hasWindow: Bool
    public var hasPane: Bool
    public var canPaste: Bool
    public var hasSelection: Bool
    public var canReopen: Bool
    public var isZoomed: Bool
    public var isFullScreen: Bool
    public var appearance: AppearanceMode
    public var fontSize: Double
    public var hasUpdates: Bool

    public init(
        hasWindow: Bool = false,
        hasPane: Bool = false,
        canPaste: Bool = false,
        hasSelection: Bool = false,
        canReopen: Bool = false,
        isZoomed: Bool = false,
        isFullScreen: Bool = false,
        appearance: AppearanceMode = .system,
        fontSize: Double = 13,
        hasUpdates: Bool = false
    ) {
        self.hasWindow = hasWindow
        self.hasPane = hasPane
        self.canPaste = canPaste
        self.hasSelection = hasSelection
        self.canReopen = canReopen
        self.isZoomed = isZoomed
        self.isFullScreen = isFullScreen
        self.appearance = appearance
        self.fontSize = fontSize
        self.hasUpdates = hasUpdates
    }

    public static let empty = MenuContext()
}

/// The single source of truth for menu enabled and checked states. Tests drive
/// this directly, so a disabled menu item can never be a side effect of a
/// missing window during a unit run.
public enum MenuValidation {
    public static let minimumFontSize: Double = 8
    public static let maximumFontSize: Double = 72
    public static let defaultFontSize: Double = 13

    public static func isEnabled(_ command: MenuCommand, in context: MenuContext) -> Bool {
        switch command {
        case .about, .settings, .help, .keyboardShortcuts:
            return true

        case .checkForUpdates:
            return context.hasUpdates

        case .newWindow, .goToDirectory, .addRemoteHost:
            return true

        case .newSession, .newTab, .closeTab, .nextTab, .previousTab,
             .closeSession, .renameSession, .closeWindow,
             .splitRight, .splitDown, .closePane,
             .focusLeft, .focusRight, .focusUp, .focusDown,
             .zoomPane, .equalizePanes, .find:
            return context.hasWindow && context.hasPane

        case .reopen:
            return context.canReopen

        case .undo, .redo:
            return context.hasWindow && context.hasPane

        case .copy:
            return context.hasPane && context.hasSelection

        case .paste:
            return context.hasPane && context.canPaste

        case .selectAll:
            return context.hasPane

        case .finder:
            return true

        case .toggleFullScreen:
            return context.hasWindow

        case .appearanceSystem, .appearanceLight, .appearanceDark:
            return true

        case .increaseFont:
            return context.fontSize < maximumFontSize - 0.001

        case .decreaseFont:
            return context.fontSize > minimumFontSize + 0.001

        case .resetFont:
            return abs(context.fontSize - defaultFontSize) > 0.001
        }
    }

    public static func isChecked(_ command: MenuCommand, in context: MenuContext) -> Bool {
        switch command {
        case .appearanceSystem:
            return context.appearance == .system
        case .appearanceLight:
            return context.appearance == .light
        case .appearanceDark:
            return context.appearance == .dark
        case .zoomPane:
            return context.isZoomed
        case .toggleFullScreen:
            return context.isFullScreen
        default:
            return false
        }
    }

    /// The next font size for the increase and decrease commands, already
    /// clamped. A toolbar and a menu share this, so they cannot disagree.
    public static func adjustedFontSize(_ current: Double, increasing: Bool) -> Double {
        let step = 1.0
        let next = increasing ? current + step : current - step
        return min(maximumFontSize, max(minimumFontSize, next))
    }
}

/// Routes pane commands that have no `MenuCommand` case. They post the same
/// notification the shortcut dispatcher uses, so a menu click and a key chord
/// cannot diverge.
@MainActor
public final class WorkspaceCommandTarget: NSObject {
    public static let shared = WorkspaceCommandTarget()

    public override init() {
        super.init()
    }

    @objc public func performWorkspaceCommand(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let action = ShortcutAction(rawValue: raw)
        else { return }
        NotificationCenter.default.post(name: .davinciShortcutAction, object: action)
    }
}

public extension Notification.Name {
    /// Chrome commands that need workspace code post this instead of reaching
    /// into a pane. The workspace owner performs the command.
    static let davinciMenuCommand = Notification.Name("davinci.menu.command")

    /// A menu command asks the focused pane to open its find bar.
    static let davinciShowFind = Notification.Name("davinci.show.find")

    /// A menu command asks the workspace to restore the last closed item.
    static let davinciReopenClosed = Notification.Name("davinci.reopen.closed")
}
