import Foundation

/// Columns, rows and cell pixels for one view. The daemon applies the size
/// before it takes the snapshot, so this must be the real size of the window
/// that was just shown.
public struct PaneViewSize: Equatable, Sendable {
    public var cols: Int
    public var rows: Int
    public var cellWidth: Int
    public var cellHeight: Int

    public init(cols: Int, rows: Int, cellWidth: Int = 0, cellHeight: Int = 0) {
        self.cols = cols
        self.rows = rows
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }
}

public struct RestorePane: Equatable, Sendable {
    public let id: RestorePaneID
    public let viewSize: PaneViewSize

    public init(id: RestorePaneID, viewSize: PaneViewSize) {
        self.id = id
        self.viewSize = viewSize
    }
}

public struct RestoreWindow: Equatable, Sendable {
    public let id: RestoreWindowID
    public let frame: RestoreRect
    public let screenID: String
    public let isFullScreen: Bool
    public let panes: [RestorePane]

    public init(
        id: RestoreWindowID,
        frame: RestoreRect,
        screenID: String,
        isFullScreen: Bool = false,
        panes: [RestorePane]
    ) {
        self.id = id
        self.frame = frame
        self.screenID = screenID
        self.isFullScreen = isFullScreen
        self.panes = panes
    }
}

public enum DaemonStatus: Equatable, Sendable {
    case running(engine: String)
    case notRunning
    case engineMismatch(daemonEngine: String)
}

/// The app's only daemon operations for launch. The concrete adapter starts
/// the bundled daemon; tests supply a scripted one.
@MainActor
public protocol DaemonControl: AnyObject {
    func status() -> DaemonStatus
    func start() throws -> DaemonStatus
    func restart() throws -> DaemonStatus
}

public enum VersionChoice: Equatable, Sendable, CaseIterable {
    case restartDaemon
    case keepDaemon
    case cancel

    public var title: String {
        switch self {
        case .restartDaemon: "Restart daemon and attach"
        case .keepDaemon: "Manage sessions without attaching"
        case .cancel: "Cancel"
        }
    }

    public var detail: String {
        switch self {
        case .restartDaemon:
            "Ends the sessions the old daemon is running, then restores this window."
        case .keepDaemon:
            "Keeps the old daemon running. Terminal screens are not restored."
        case .cancel:
            "Leaves the old daemon untouched and opens no window."
        }
    }

    public var isDestructive: Bool {
        self == .restartDaemon
    }
}

public struct VersionChoiceOption: Equatable, Sendable {
    public let choice: VersionChoice
    public let title: String
    public let detail: String
    public let isDestructive: Bool

    public init(choice: VersionChoice) {
        self.choice = choice
        self.title = choice.title
        self.detail = choice.detail
        self.isDestructive = choice.isDestructive
    }
}

/// The mismatch is a choice, not an error: the daemon may be from an older or
/// newer app and its live sessions must not be ended silently.
public struct VersionMismatch: Equatable, Sendable {
    public let daemonEngine: String
    public let appEngine: String

    public init(daemonEngine: String, appEngine: String) {
        self.daemonEngine = daemonEngine
        self.appEngine = appEngine
    }

    public var title: String {
        "The running daemon uses a different terminal engine"
    }

    public var message: String {
        "daVinci will not attach a snapshot across engine builds. Choose how to continue."
    }

    public var options: [VersionChoiceOption] {
        VersionChoice.allCases.map(VersionChoiceOption.init(choice:))
    }
}

public enum ReattachReason: Equatable, Sendable {
    case resizeDuringHistory
    case sequenceGap
    case resync
    case historyBeforeReady
}

public enum RestoreFailure: Equatable, Sendable {
    case daemonUnavailable
    case daemonStartFailed
    case attachFailed(RestorePaneID)
    case cancelled
}

public enum RestorePhase: Equatable, Sendable {
    case idle
    case checkingDaemon
    case awaitingVersionChoice
    case showingWindows
    case attaching
    /// Every pane has drawn its snapshot READY. History may still be arriving
    /// behind the live screen; that never delays the first frame.
    case live
    case plainTextOnly
    case failed(RestoreFailure)
    case cancelled
}

/// Per-pane launch progress. READY is the renderable snapshot point; history
/// pages are appended behind it. A resize before history finishes invalidates
/// the restore and asks for a fresh snapshot, because history would be lost.
public struct PaneRestoreState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case attaching
        case ready(sequence: UInt64)
        case live(sequence: UInt64)
        case reattaching(ReattachReason)
    }

    public private(set) var phase: Phase = .attaching
    public private(set) var historyPages: Int = 0
    public private(set) var historyComplete: Bool = false
    public private(set) var scrollPinnedToLive: Bool = true

    public init() {}

    public var hasDrawnReady: Bool {
        switch phase {
        case .ready, .live: true
        case .attaching, .reattaching: false
        }
    }

    public var readySequence: UInt64? {
        switch phase {
        case .ready(let sequence), .live(let sequence): sequence
        case .attaching, .reattaching: nil
        }
    }

    mutating func beginReattach(_ reason: ReattachReason) {
        phase = .reattaching(reason)
        historyPages = 0
        historyComplete = false
    }

    mutating func receiveReady(_ sequence: UInt64) {
        phase = .ready(sequence: sequence)
        historyPages = 0
        historyComplete = false
    }

    mutating func receiveHistory(last: Bool) -> Bool {
        guard hasDrawnReady else { return false }
        historyPages += 1
        if last { historyComplete = true }
        return true
    }

    mutating func receiveLive(_ sequence: UInt64) -> Bool {
        switch phase {
        case .ready, .live:
            phase = .live(sequence: sequence)
            return true
        case .attaching, .reattaching:
            return false
        }
    }

    mutating func scrollToLive() {
        scrollPinnedToLive = true
    }

    mutating func scrollAway() {
        scrollPinnedToLive = false
    }
}

/// Runs the launch path in the only order that is safe:
///
/// show the saved window frame, tell the client to attach with that view's
/// size, draw the snapshot at READY, then fill history behind the live screen.
///
/// It owns no terminal or socket. The client adapter calls it with client
/// events; the P7.1 view draws from the callbacks.
@MainActor
public final class RestoreCoordinator {
    public private(set) var phase: RestorePhase = .idle
    public private(set) var mismatch: VersionMismatch?
    public private(set) var windowFrames: [RestoreWindow] = []

    public var onPhaseChange: ((RestorePhase) -> Void)?
    public var onShowWindows: (([RestoreWindow]) -> Void)?
    public var onAttachPane: ((RestorePane, PaneViewSize) -> Void)?
    public var onReattachPane: ((RestorePane, ReattachReason) -> Void)?
    public var onVersionChoiceNeeded: ((VersionMismatch) -> Void)?
    public var onPaneReady: ((RestorePaneID, UInt64) -> Void)?
    public var onPaneHistory: ((RestorePaneID, Bool) -> Void)?
    public var onPaneLive: ((RestorePaneID, UInt64) -> Void)?
    public var onFailure: ((RestoreFailure) -> Void)?

    private let daemon: DaemonControl
    private let appEngine: String
    private var pendingWindows: [RestoreWindow] = []
    private var panes: [RestorePaneID: PaneRestoreState] = [:]
    private var paneDefinitions: [RestorePaneID: RestorePane] = [:]

    public init(daemon: DaemonControl, appEngine: String) {
        self.daemon = daemon
        self.appEngine = appEngine
    }

    public func paneState(_ id: RestorePaneID) -> PaneRestoreState? {
        panes[id]
    }

    public func begin(windows: [RestoreWindow]) {
        guard phase == .idle else { return }
        pendingWindows = windows
        setPhase(.checkingDaemon)
        apply(daemon.status(), didStart: false)
    }

    /// Continue after the user answered a version mismatch. Nothing attaches
    /// before this call.
    public func resolveVersionChoice(_ choice: VersionChoice) {
        guard phase == .awaitingVersionChoice, mismatch != nil else { return }
        mismatch = nil

        switch choice {
        case .cancel:
            setPhase(.cancelled)
        case .keepDaemon:
            showWindowsOnly()
        case .restartDaemon:
            do {
                apply(try daemon.restart(), didStart: true)
            } catch {
                fail(.daemonStartFailed)
            }
        }
    }

    public func paneReady(_ id: RestorePaneID, sequence: UInt64) {
        guard var state = panes[id] else { return }
        switch state.phase {
        case .attaching, .reattaching:
            state.receiveReady(sequence)
            panes[id] = state
            onPaneReady?(id, sequence)
            updatePhase()
        case .ready(let current), .live(let current):
            // A repeated READY with a new sequence means the client rebuilt the
            // mirror without telling us; treat it as a fresh restore.
            if current != sequence {
                reattach(id, reason: .sequenceGap)
            }
        }
    }

    public func paneHistory(_ id: RestorePaneID, last: Bool) {
        guard var state = panes[id] else { return }
        guard state.receiveHistory(last: last) else {
            reattach(id, reason: .historyBeforeReady)
            return
        }
        panes[id] = state
        onPaneHistory?(id, last)
        updatePhase()
    }

    public func paneLive(_ id: RestorePaneID, sequence: UInt64) {
        guard var state = panes[id] else { return }
        guard state.receiveLive(sequence) else {
            reattach(id, reason: .sequenceGap)
            return
        }
        panes[id] = state
        onPaneLive?(id, sequence)
        updatePhase()
    }

    /// A resize after READY but before history finishes loses history, so ask
    /// for a fresh attach. Once history is complete a resize is ordinary.
    public func paneResized(_ id: RestorePaneID) {
        guard let state = panes[id] else { return }
        switch state.phase {
        case .ready, .live:
            if !state.historyComplete {
                reattach(id, reason: .resizeDuringHistory)
            }
        case .attaching, .reattaching:
            break
        }
    }

    public func paneGap(_ id: RestorePaneID) {
        reattach(id, reason: .sequenceGap)
    }

    public func paneResync(_ id: RestorePaneID) {
        reattach(id, reason: .resync)
    }

    public func paneAttachFailed(_ id: RestorePaneID) {
        fail(.attachFailed(id))
    }

    public func scrollToLive(_ id: RestorePaneID) {
        if var state = panes[id] {
            state.scrollToLive()
            panes[id] = state
        }
    }

    public func noteUserScrolled(_ id: RestorePaneID) {
        if var state = panes[id] {
            state.scrollAway()
            panes[id] = state
        }
    }

    private func apply(_ status: DaemonStatus, didStart: Bool) {
        switch status {
        case .running(let engine) where engine == appEngine:
            showAndAttach(pendingWindows)
        case .running(let engine):
            presentMismatch(daemonEngine: engine)
        case .engineMismatch(let daemonEngine):
            presentMismatch(daemonEngine: daemonEngine)
        case .notRunning:
            guard !didStart else {
                fail(.daemonUnavailable)
                return
            }
            do {
                apply(try daemon.start(), didStart: true)
            } catch {
                fail(.daemonStartFailed)
            }
        }
    }

    private func presentMismatch(daemonEngine: String) {
        let value = VersionMismatch(daemonEngine: daemonEngine, appEngine: appEngine)
        mismatch = value
        setPhase(.awaitingVersionChoice)
        onVersionChoiceNeeded?(value)
    }

    private func showWindowsOnly() {
        windowFrames = pendingWindows
        setPhase(.showingWindows)
        onShowWindows?(pendingWindows)
        setPhase(.plainTextOnly)
    }

    private func showAndAttach(_ windows: [RestoreWindow]) {
        windowFrames = windows
        panes.removeAll(keepingCapacity: true)
        paneDefinitions.removeAll(keepingCapacity: true)

        setPhase(.showingWindows)
        onShowWindows?(windows)
        setPhase(.attaching)

        for window in windows {
            for pane in window.panes {
                panes[pane.id] = PaneRestoreState()
                paneDefinitions[pane.id] = pane
            }
        }

        guard !panes.isEmpty else {
            setPhase(.live)
            return
        }

        for window in windows {
            for pane in window.panes {
                onAttachPane?(pane, pane.viewSize)
            }
        }
    }

    private func reattach(_ id: RestorePaneID, reason: ReattachReason) {
        guard var state = panes[id], let pane = paneDefinitions[id] else { return }
        if case .reattaching = state.phase { return }
        state.beginReattach(reason)
        panes[id] = state
        setPhase(.attaching)
        onReattachPane?(pane, reason)
    }

    private func updatePhase() {
        guard phase == .attaching || phase == .live else { return }
        guard !panes.isEmpty else {
            setPhase(.live)
            return
        }
        setPhase(panes.values.allSatisfy(\.hasDrawnReady) ? .live : .attaching)
    }

    private func fail(_ failure: RestoreFailure) {
        setPhase(.failed(failure))
        onFailure?(failure)
    }

    private func setPhase(_ next: RestorePhase) {
        guard phase != next else { return }
        phase = next
        onPhaseChange?(next)
    }
}
