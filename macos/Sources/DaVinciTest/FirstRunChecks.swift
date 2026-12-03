import DaVinciKit
import Foundation

@MainActor
enum FirstRunChecks {
    static func run(_ check: (String, Bool) -> Void) {
        defaultGeometryChecks(check)
        defaultWindowChecks(check)
        existingWindowChecks(check)
        daemonChecks(check)
        failureChecks(check)
        mismatchChecks(check)
        repeatChecks(check)
    }

    private static func screen(
        _ id: String = "main",
        x: Double = 0,
        y: Double = 25,
        width: Double = 1440,
        height: Double = 875
    ) -> RestoreScreen {
        RestoreScreen(
            id: id,
            frame: RestoreRect(x: x, y: y, width: width, height: height),
            visibleFrame: RestoreRect(x: x, y: y, width: width, height: height)
        )
    }

    private static func pane(
        _ id: String,
        _ kind: FirstRunPaneKind = .terminal
    ) -> FirstRunPane {
        FirstRunPane(id: RestorePaneID(id), kind: kind)
    }

    private static func window(
        _ id: String,
        panes: [(String, FirstRunPaneKind)]
    ) -> FirstRunWindow {
        FirstRunWindow(
            id: RestoreWindowID(id),
            panes: panes.map { pane($0.0, $0.1) }
        )
    }

    private static func terminalWindow(
        _ id: String = "w1",
        pane: String = "p1"
    ) -> FirstRunWindow {
        window(id, panes: [(pane, .terminal)])
    }

    // MARK: - Default geometry

    private static func defaultGeometryChecks(_ check: (String, Bool) -> Void) {
        let main = screen()
        let frame = FirstRunDefaults.frame(screens: [main])
        check(
            "first run: the default window is centered on the main display",
            frame.width == FirstRunDefaults.windowWidth
                && frame.height == FirstRunDefaults.windowHeight
                && frame.x == (main.visibleFrame.width - frame.width) / 2
                && frame.y == main.visibleFrame.y + (main.visibleFrame.height - frame.height) / 2
        )

        let small = screen("small", x: 10, y: 20, width: 320, height: 200)
        let fitted = FirstRunDefaults.frame(screens: [small])
        check(
            "first run: a small display shrinks the default window to fit",
            fitted == RestoreRect(x: 10, y: 20, width: 320, height: 200)
        )

        let noScreens = FirstRunDefaults.frame(screens: [])
        check(
            "first run: no display still yields a finite default frame",
            noScreens == RestoreRect(x: 0, y: 0, width: 900, height: 560)
        )

        check(
            "first run: the default view is an ordinary shell size",
            FirstRunDefaults.viewSize
                == PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
        )
    }

    // MARK: - Cold launch

    private static func defaultWindowChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        daemon.createResult = .success(terminalWindow())

        let firstRun = FirstRunCoordinator(daemon: daemon, appEngine: "engine-1")
        var shown: RestoreWindow?
        var attached: [(RestorePaneID, PaneViewSize)] = []
        var choices = 0
        var failures = 0
        firstRun.onDefaultWindow = { shown = $0 }
        firstRun.restore.onAttachPane = { pane, size in
            attached.append((pane.id, size))
        }
        firstRun.restore.onVersionChoiceNeeded = { _ in choices += 1 }
        firstRun.onFailure = { _ in failures += 1 }

        let main = screen()
        firstRun.begin(screens: [main])

        check(
            "first run: an empty daemon creates exactly one default window",
            daemon.listCalls == 1 && daemon.createCalls == 1
        )
        check(
            "first run: the default window is a single shell pane",
            shown?.id == RestoreWindowID("w1")
                && shown?.panes.map(\.id) == [RestorePaneID("p1")]
                && shown?.frame == FirstRunDefaults.frame(screens: [main])
                && shown?.screenID == main.id
                && shown?.isFullScreen == false
        )
        check(
            "first run: the default shell is attached at the default view size",
            attached.count == 1
                && attached.first?.0 == RestorePaneID("p1")
                && attached.first?.1 == FirstRunDefaults.viewSize
        )
        check(
            "first run: the launch proceeds to attach without a choice",
            choices == 0 && failures == 0
                && firstRun.phase == .restoring
                && firstRun.restore.phase == .attaching
        )
    }

    // MARK: - Existing windows

    private static func existingWindowChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        let existing = window("w9", panes: [("p9", .terminal), ("p10", .browser)])
        daemon.windowsResult = .success([existing])

        let firstRun = FirstRunCoordinator(daemon: daemon, appEngine: "engine-1")
        var handed: [FirstRunWindow] = []
        var created = 0
        firstRun.onExistingWindows = { handed = $0 }
        firstRun.onDefaultWindow = { _ in created += 1 }
        firstRun.begin(screens: [screen()])

        check(
            "first run: existing windows are handed to the workspace",
            handed == [existing] && firstRun.phase == .existingWindows
        )
        check(
            "first run: existing windows never create a duplicate shell",
            daemon.createCalls == 0 && created == 0 && firstRun.restore.phase == .idle
        )
    }

    // MARK: - Daemon start

    private static func daemonChecks(_ check: (String, Bool) -> Void) {
        let down = ScriptedFirstRunDaemon(current: .notRunning)
        down.startResults = [.success(.running(engine: "engine-1"))]
        down.createResult = .success(terminalWindow())

        let started = FirstRunCoordinator(daemon: down, appEngine: "engine-1")
        var attached = 0
        started.restore.onAttachPane = { _, _ in attached += 1 }
        started.begin(screens: [screen()])

        check(
            "first run: a down daemon is started once before the shell",
            down.startCalls == 1 && down.createCalls == 1 && attached == 1
        )
        check(
            "first run: starting the daemon still reaches restore",
            started.phase == .restoring && started.restore.phase == .attaching
        )
    }

    // MARK: - Failures

    private static func failureChecks(_ check: (String, Bool) -> Void) {
        let startFails = ScriptedFirstRunDaemon(current: .notRunning)
        startFails.startResults = [.failure(StubError())]
        let startFailed = FirstRunCoordinator(daemon: startFails, appEngine: "engine-1")
        var startFailure: FirstRunFailure?
        startFailed.onFailure = { startFailure = $0 }
        startFailed.begin(screens: [screen()])
        check(
            "first run: a daemon that cannot start is reported",
            startFailed.phase == .failed(.daemonStartFailed)
                && startFailure == .daemonStartFailed
                && startFails.createCalls == 0
                && startFailed.restore.phase == .idle
        )

        let staysDown = ScriptedFirstRunDaemon(current: .notRunning)
        staysDown.startResults = [.success(.notRunning)]
        let unavailable = FirstRunCoordinator(daemon: staysDown, appEngine: "engine-1")
        unavailable.begin(screens: [screen()])
        check(
            "first run: a daemon that stays down fails the launch",
            unavailable.phase == .failed(.daemonUnavailable)
                && staysDown.createCalls == 0
                && unavailable.restore.phase == .idle
        )

        let listFails = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        listFails.windowsResult = .failure(StubError())
        let listed = FirstRunCoordinator(daemon: listFails, appEngine: "engine-1")
        listed.begin(screens: [screen()])
        check(
            "first run: a failed window list is reported without creating",
            listed.phase == .failed(.listFailed)
                && listFails.createCalls == 0
                && listed.restore.phase == .idle
        )

        let createFails = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        createFails.createResult = .failure(StubError())
        let createFailed = FirstRunCoordinator(daemon: createFails, appEngine: "engine-1")
        createFailed.begin(screens: [screen()])
        check(
            "first run: a failed default window is reported",
            createFailed.phase == .failed(.createFailed)
                && createFails.createCalls == 1
                && createFailed.restore.phase == .idle
        )

        let browserOnly = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        browserOnly.createResult = .success(
            window("w1", panes: [("b1", .browser)])
        )
        let noShell = FirstRunCoordinator(daemon: browserOnly, appEngine: "engine-1")
        noShell.begin(screens: [screen()])
        check(
            "first run: a window without a terminal pane is not a usable prompt",
            noShell.phase == .failed(.noShellPane)
                && noShell.restore.phase == .idle
        )

        let emptyID = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        emptyID.createResult = .success(
            FirstRunWindow(id: RestoreWindowID(""), panes: [pane("p1")])
        )
        let invalid = FirstRunCoordinator(daemon: emptyID, appEngine: "engine-1")
        invalid.begin(screens: [screen()])
        check(
            "first run: an empty window ID is rejected",
            invalid.phase == .failed(.invalidWindow)
                && invalid.restore.phase == .idle
        )

        let duplicate = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        duplicate.createResult = .success(
            window("w1", panes: [("p1", .terminal), ("p1", .terminal)])
        )
        let duplicates = FirstRunCoordinator(daemon: duplicate, appEngine: "engine-1")
        duplicates.begin(screens: [screen()])
        check(
            "first run: duplicate pane IDs are rejected",
            duplicates.phase == .failed(.invalidWindow)
                && duplicates.restore.phase == .idle
        )
    }

    // MARK: - Engine mismatch

    private static func mismatchChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedFirstRunDaemon(current: .running(engine: "old-engine"))
        daemon.windowsResult = .success([])
        daemon.createResult = .success(terminalWindow())

        let firstRun = FirstRunCoordinator(daemon: daemon, appEngine: "new-engine")
        var presented = 0
        firstRun.restore.onVersionChoiceNeeded = { _ in presented += 1 }
        firstRun.begin(screens: [screen()])

        check(
            "first run: an engine mismatch defers to the P7.4 update choice",
            firstRun.phase == .deferredToRestore
                && firstRun.restore.phase == .awaitingVersionChoice
                && presented == 1
        )
        check(
            "first run: nothing is created before the update choice",
            daemon.listCalls == 0 && daemon.createCalls == 0
        )

        let explicit = ScriptedFirstRunDaemon(current: .engineMismatch(daemonEngine: "old-engine"))
        let explicitRun = FirstRunCoordinator(daemon: explicit, appEngine: "new-engine")
        explicitRun.begin(screens: [screen()])
        check(
            "first run: an explicit engine mismatch also defers",
            explicitRun.phase == .deferredToRestore
                && explicitRun.restore.phase == .awaitingVersionChoice
                && explicit.createCalls == 0
        )
    }

    // MARK: - Idempotence

    private static func repeatChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedFirstRunDaemon(current: .running(engine: "engine-1"))
        daemon.createResult = .success(terminalWindow())
        let firstRun = FirstRunCoordinator(daemon: daemon, appEngine: "engine-1")

        firstRun.begin(screens: [screen()])
        firstRun.begin(screens: [screen()])
        check(
            "first run: beginning twice does not create a second shell",
            daemon.createCalls == 1 && daemon.listCalls == 1
        )
    }
}

@MainActor
private final class ScriptedFirstRunDaemon: FirstRunDaemon {
    var current: DaemonStatus
    var startResults: [Result<DaemonStatus, Error>] = []
    var restartResults: [Result<DaemonStatus, Error>] = []
    var windowsResult: Result<[FirstRunWindow], Error> = .success([])
    var createResult: Result<FirstRunWindow, Error> = .failure(StubError())

    private(set) var statusCalls = 0
    private(set) var startCalls = 0
    private(set) var restartCalls = 0
    private(set) var listCalls = 0
    private(set) var createCalls = 0

    init(current: DaemonStatus) {
        self.current = current
    }

    func status() -> DaemonStatus {
        statusCalls += 1
        return current
    }

    func start() throws -> DaemonStatus {
        startCalls += 1
        guard !startResults.isEmpty else { return current }
        current = try startResults.removeFirst().get()
        return current
    }

    func restart() throws -> DaemonStatus {
        restartCalls += 1
        guard !restartResults.isEmpty else { return current }
        current = try restartResults.removeFirst().get()
        return current
    }

    func windows() throws -> [FirstRunWindow] {
        listCalls += 1
        return try windowsResult.get()
    }

    func createDefaultWindow() throws -> FirstRunWindow {
        createCalls += 1
        return try createResult.get()
    }
}

private struct StubError: Error {}
