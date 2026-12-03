import Foundation

/// What a browser pane shows when its web content process is not running.
///
/// WebKit runs page content out of process. When that process dies, the view
/// can keep its place in the pane and offer a reload without disturbing any
/// other terminal or browser pane.
public enum BrowserPaneFailure: Equatable, Sendable {
    case none
    case crashed

    public var isVisible: Bool {
        self != .none
    }

    public var title: String {
        switch self {
        case .none:
            return ""
        case .crashed:
            return "Page process stopped"
        }
    }

    public var detail: String {
        switch self {
        case .none:
            return ""
        case .crashed:
            return "The page's web process ended. Reload it here; other panes are not affected."
        }
    }

    public var actionTitle: String? {
        switch self {
        case .none:
            return nil
        case .crashed:
            return "Reload"
        }
    }

    public var accessibilityHelp: String {
        switch self {
        case .none:
            return ""
        case .crashed:
            return "Press Return to reload the page in this pane."
        }
    }
}
