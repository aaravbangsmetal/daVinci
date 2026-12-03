import Foundation

/// How a pane's program ended, mirroring the daemon's `EXIT` payload.
public enum PaneExitStatus: Equatable, Sendable {
    case exited(code: Int32)
    case signaled(signal: Int32)

    /// Short status line shown beside the final output.
    public var text: String {
        switch self {
        case .exited(let code):
            return "Program exited with code \(code)."
        case .signaled(let signal):
            return "Program ended by signal \(signal)."
        }
    }
}

/// The one action a failure state offers.
public enum PaneFailureAction: Equatable, Sendable {
    case restart
    case restoreLayout

    public var title: String {
        switch self {
        case .restart:
            return "Return to restart"
        case .restoreLayout:
            return "Restore Layout"
        }
    }

    public var accessibilityHelp: String {
        switch self {
        case .restart:
            return "Restarts the program in this pane."
        case .restoreLayout:
            return "Starts new sessions from the last saved layout."
        }
    }
}

/// How much of the pane a failure state takes over.
///
/// An exited program keeps its final output under a bottom banner. A lost
/// daemon has no live screen to keep, so it fills the pane with an
/// explanation instead of leaving it blank.
public enum PaneFailurePresentation: Equatable, Sendable {
    case none
    case banner
    case fullPane

    public var isVisible: Bool {
        self != .none
    }

    public var keepsFinalOutputVisible: Bool {
        self == .banner
    }
}

/// What a terminal pane shows when it is not simply running.
public enum PaneFailureState: Equatable, Sendable {
    case running
    case exited(PaneExitStatus)
    case daemonLost

    public var presentation: PaneFailurePresentation {
        switch self {
        case .running:
            return .none
        case .exited:
            return .banner
        case .daemonLost:
            return .fullPane
        }
    }

    public var title: String {
        switch self {
        case .running:
            return ""
        case .exited:
            return "Program exited"
        case .daemonLost:
            return "Sessions ended"
        }
    }

    public var detail: String {
        switch self {
        case .running:
            return ""
        case .exited(let status):
            return status.text
        case .daemonLost:
            return "The daemon stopped, so its programs are no longer running. Restore the saved layout to start new sessions."
        }
    }

    public var action: PaneFailureAction? {
        switch self {
        case .running:
            return nil
        case .exited:
            return .restart
        case .daemonLost:
            return .restoreLayout
        }
    }

    public var actionTitle: String? {
        action?.title
    }

    /// Text that must be present so a failure never renders as a blank pane.
    public var visibleText: String {
        [title, detail].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public var accessibilityLabel: String {
        title
    }

    public var accessibilityValue: String {
        detail
    }

    public var accessibilityHelp: String {
        switch self {
        case .running:
            return ""
        case .exited:
            return "Press Return to restart the program."
        case .daemonLost:
            return "Restore Layout starts new sessions from the last saved layout."
        }
    }
}

/// Deterministic entry points for the app test runner and for UI automation.
/// Each failure state is reachable without a dying daemon or child.
public enum PaneFailureTestHook: Sendable {
    case forceExited(code: Int32)
    case forceSignaled(signal: Int32)
    case forceDaemonLost
    case reset
}

extension PaneFailureState {
    public static func testHook(_ hook: PaneFailureTestHook) -> PaneFailureState {
        switch hook {
        case .forceExited(let code):
            return .exited(.exited(code: code))
        case .forceSignaled(let signal):
            return .exited(.signaled(signal: signal))
        case .forceDaemonLost:
            return .daemonLost
        case .reset:
            return .running
        }
    }
}
