import Foundation

/// One pane the daemon reports for a window. First run only needs to know
/// whether the daemon already has a shell and which pane to attach.
public enum FirstRunPaneKind: Equatable, Sendable {
    case terminal
    case browser
}

public struct FirstRunPane: Equatable, Sendable {
    public let id: RestorePaneID
    public let kind: FirstRunPaneKind

    public init(id: RestorePaneID, kind: FirstRunPaneKind) {
        self.id = id
        self.kind = kind
    }
}

/// A shallow window summary from `window.list`. The daemon owns the real split
/// tree; first run only needs the IDs and pane kinds to decide whether it must
/// create a default shell.
public struct FirstRunWindow: Equatable, Sendable {
    public let id: RestoreWindowID
    public let panes: [FirstRunPane]

    public init(id: RestoreWindowID, panes: [FirstRunPane]) {
        self.id = id
        self.panes = panes
    }
}

/// The app's only first-run daemon operations. The concrete adapter sends
/// `window.list` and `window.create`; tests supply a scripted daemon.
@MainActor
public protocol FirstRunDaemon: DaemonControl {
    /// Lists the daemon's current windows in model order. Empty means this is
    /// a first run and the app must create a shell before attaching.
    func windows() throws -> [FirstRunWindow]

    /// Creates one window with one terminal pane and returns its IDs. This is
    /// the documented `window.create` default: no title, no cwd and no user
    /// decision. The daemon chooses the shell and its startup directory.
    func createDefaultWindow() throws -> FirstRunWindow
}

/// Default geometry for the shell created on a cold launch. The view size is
/// deliberately ordinary so a fresh shell is usable before the real workspace
/// measures its first frame.
public enum FirstRunDefaults {
    public static let columns = 80
    public static let rows = 24
    public static let cellWidth = 8
    public static let cellHeight = 16
    public static let windowWidth: Double = 900
    public static let windowHeight: Double = 560

    public static var viewSize: PaneViewSize {
        PaneViewSize(
            cols: columns,
            rows: rows,
            cellWidth: cellWidth,
            cellHeight: cellHeight
        )
    }

    /// A centered window on the main display, shrunk to fit when the display
    /// is smaller than the default. No saved frame exists on a first run.
    public static func frame(screens: [RestoreScreen]) -> RestoreRect {
        guard let visible = screens.first?.visibleFrame, !visible.isEmpty else {
            return RestoreRect(x: 0, y: 0, width: windowWidth, height: windowHeight)
        }
        let width = min(windowWidth, visible.width)
        let height = min(windowHeight, visible.height)
        return RestoreRect(
            x: visible.x + (visible.width - width) / 2,
            y: visible.y + (visible.height - height) / 2,
            width: width,
            height: height
        )
    }
}

public enum FirstRunFailure: Equatable, Sendable {
    case daemonUnavailable
    case daemonStartFailed
    case listFailed
    case createFailed
    case noShellPane
    case invalidWindow
}

public enum FirstRunPhase: Equatable, Sendable {
    case idle
    case checkingDaemon
    case creatingDefaultWindow
    /// A default shell was handed to the P7.4 restore path.
    case restoring
    /// The daemon already has windows; the normal workspace restore owns them.
    case existingWindows
    /// The daemon engine differs, so P7.4 owns the update choice. Nothing was
    /// created or attached before the user decides.
    case deferredToRestore
    case failed(FirstRunFailure)
}

/// Guarantees that a cold launch reaches a shell without a wizard or any other
/// decision. It only intervenes when the daemon has no windows: it starts a
/// down daemon once, creates one default terminal window, and hands it to the
/// existing restore coordinator. When windows already exist, it does nothing
/// and leaves them to the workspace.
///
/// It owns no socket and no view. The app adapter implements `FirstRunDaemon`
/// and the P7.1 view draws from the restore coordinator's callbacks.
@MainActor
public final class FirstRunCoordinator {
    public let restore: RestoreCoordinator

    public private(set) var phase: FirstRunPhase = .idle

    public var onPhaseChange: ((FirstRunPhase) -> Void)?
    /// Called with the default window before restore attaches it, so the app
    /// can show a terminal surface immediately.
    public var onDefaultWindow: ((RestoreWindow) -> Void)?
    /// Called when the daemon already has windows. The workspace restores
    /// them through P10.1; first run must not create a duplicate.
    public var onExistingWindows: (([FirstRunWindow]) -> Void)?
    public var onFailure: ((FirstRunFailure) -> Void)?

    private let daemon: FirstRunDaemon
    private let appEngine: String
    private let viewSize: PaneViewSize
    private var screens: [RestoreScreen] = []

    public init(
        daemon: FirstRunDaemon,
        appEngine: String,
        viewSize: PaneViewSize = FirstRunDefaults.viewSize
    ) {
        self.daemon = daemon
        self.appEngine = appEngine
        self.viewSize = viewSize
        self.restore = RestoreCoordinator(daemon: daemon, appEngine: appEngine)
    }

    public func begin(screens: [RestoreScreen] = []) {
        guard phase == .idle else { return }
        self.screens = screens
        setPhase(.checkingDaemon)

        switch daemon.status() {
        case .notRunning:
            do {
                begin(with: try daemon.start())
            } catch {
                fail(.daemonStartFailed)
            }
        case let status:
            begin(with: status)
        }
    }

    private func begin(with status: DaemonStatus) {
        switch status {
        case .notRunning:
            fail(.daemonUnavailable)
        case .engineMismatch:
            deferToRestore()
        case .running(let engine) where engine != appEngine:
            deferToRestore()
        case .running:
            loadOrCreate()
        }
    }

    private func deferToRestore() {
        // P7.4 owns the update choice. Do not create a window before the user
        // has decided whether the old daemon's sessions may end.
        setPhase(.deferredToRestore)
        restore.begin(windows: [])
    }

    private func loadOrCreate() {
        let windows: [FirstRunWindow]
        do {
            windows = try daemon.windows()
        } catch {
            fail(.listFailed)
            return
        }

        guard windows.isEmpty else {
            setPhase(.existingWindows)
            onExistingWindows?(windows)
            return
        }

        setPhase(.creatingDefaultWindow)
        let created: FirstRunWindow
        do {
            created = try daemon.createDefaultWindow()
        } catch {
            fail(.createFailed)
            return
        }

        let window: RestoreWindow
        do {
            window = try makeRestoreWindow(created)
        } catch WindowError.noShell {
            fail(.noShellPane)
            return
        } catch {
            fail(.invalidWindow)
            return
        }

        setPhase(.restoring)
        onDefaultWindow?(window)
        restore.begin(windows: [window])
    }

    private func makeRestoreWindow(_ window: FirstRunWindow) throws -> RestoreWindow {
        guard !window.id.rawValue.isEmpty else { throw WindowError.invalid }

        var seen = Set<RestorePaneID>()
        var panes: [RestorePane] = []
        for pane in window.panes where pane.kind == .terminal {
            guard !pane.id.rawValue.isEmpty, seen.insert(pane.id).inserted else {
                throw WindowError.invalid
            }
            panes.append(RestorePane(id: pane.id, viewSize: viewSize))
        }
        guard !panes.isEmpty else { throw WindowError.noShell }

        return RestoreWindow(
            id: window.id,
            frame: FirstRunDefaults.frame(screens: screens),
            screenID: screens.first?.id ?? "",
            isFullScreen: false,
            panes: panes
        )
    }

    private func fail(_ failure: FirstRunFailure) {
        setPhase(.failed(failure))
        onFailure?(failure)
    }

    private func setPhase(_ next: FirstRunPhase) {
        guard phase != next else { return }
        phase = next
        onPhaseChange?(next)
    }
}

private enum WindowError: Error {
    case noShell
    case invalid
}
