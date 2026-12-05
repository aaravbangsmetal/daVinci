import Foundation

/// The failure surfaces the first window can show. Each one names the actual
/// cause, never a blank pane, and every retryable case exposes one action the
/// overlay can bind to a fresh connection attempt.
public enum TerminalFailure: Equatable, Sendable {
    case daemonDown
    case daemonStartFailed
    case versionMismatch(detail: String)
    case remoteUnreachable(detail: String)
    case unsupported(detail: String)
    case invalidLayout(detail: String)
    case interrupted(detail: String)

    public var title: String {
        switch self {
        case .daemonDown:
            "The daemon is not available"
        case .daemonStartFailed:
            "The daemon could not start"
        case .versionMismatch:
            "The daemon uses a different terminal engine"
        case .remoteUnreachable:
            "The remote machine cannot be reached"
        case .unsupported:
            "The daemon cannot attach a terminal"
        case .invalidLayout:
            "The daemon returned no terminal pane"
        case .interrupted:
            "The terminal connection was interrupted"
        }
    }

    public var detail: String {
        switch self {
        case .daemonDown:
            "Start daVinci's background daemon, or run `davinci` once in a terminal, then retry."
        case .daemonStartFailed:
            "The bundled daemon did not open its socket in time. Its log is beside the socket in Application Support."
        case .versionMismatch(let detail), .remoteUnreachable(let detail),
             .unsupported(let detail), .invalidLayout(let detail),
             .interrupted(let detail):
            detail
        }
    }

    /// Every case offers Retry. A version mismatch keeps the old daemon and
    /// its sessions running; retrying only rechecks the connection.
    public var actionTitle: String {
        switch self {
        case .interrupted:
            "Reconnect"
        default:
            "Retry"
        }
    }

    public var isRetryable: Bool { true }

    /// VoiceOver hears the same cause and action as the screen.
    public var accessibilityHelp: String {
        "\(actionTitle) connects this window to the daemon again."
    }
}
