import DaVinciKit
import Foundation

@MainActor
enum RestoreChecks {
    static func run(_ check: (String, Bool) -> Void) {
        framePlacementChecks(check)
        frameStoreChecks(check)
        launchOrderChecks(check)
        daemonChecks(check)
        versionMismatchChecks(check)
        historyChecks(check)
        scrollChecks(check)
    }

    private static func screen(
        _ id: String,
        x: Double = 0,
        y: Double = 0,
        width: Double = 1440,
        height: Double = 900
    ) -> RestoreScreen {
        RestoreScreen(
            id: id,
            frame: RestoreRect(x: x, y: y, width: width, height: height),
            visibleFrame: RestoreRect(x: x, y: y + 25, width: width, height: height - 25)
        )
    }

    private static func saved(
        _ x: Double,
        _ y: Double,
        _ width: Double,
        _ height: Double,
        id: String = "w1",
        screen: String = "main",
        fullScreen: Bool = false
    ) -> SavedWindowFrame {
        SavedWindowFrame(
            windowID: RestoreWindowID(id),
            frame: RestoreRect(x: x, y: y, width: width, height: height),
            screenID: screen,
            isFullScreen: fullScreen
        )
    }

    private static func viewSize(_ cols: Int = 100, _ rows: Int = 30) -> PaneViewSize {
        PaneViewSize(cols: cols, rows: rows, cellWidth: 8, cellHeight: 16)
    }

    private static func window(
        _ id: String,
        panes: [(String, PaneViewSize)],
        frame: RestoreRect = RestoreRect(x: 100, y: 100, width: 800, height: 600),
        screenID: String = "main"
    ) -> RestoreWindow {
        RestoreWindow(
            id: RestoreWindowID(id),
            frame: frame,
            screenID: screenID,
            panes: panes.map { RestorePane(id: RestorePaneID($0.0), viewSize: $0.1) }
        )
    }

    private func approx(_ lhs: Double, _ rhs: Double, _ epsilon: Double = 1e-9) -> Bool {
        abs(lhs - rhs) < epsilon
    }

    // MARK: - Window frames

    private static func framePlacementChecks(_ check: (String, Bool) -> Void) {
        let main = screen("main")
        let exact = saved(100, 100, 800, 600)

        let placed = WindowFrameRestorer.place(exact, screens: [main])
        check(
            "frames: a visible frame is preserved exactly",
            placed.frame == exact.frame && placed.screenID == "main" && !placed.isFullScreen
        )

        let gone = WindowFrameRestorer.place(
            saved(5_000, 5_000, 800, 600, screen: "gone"),
            screens: [main]
        )
        check(
            "frames: a missing display falls back to an available screen",
            gone.screenID == "main"
                && gone.frame.minX >= main.visibleFrame.minX
                && gone.frame.minY >= main.visibleFrame.minY
                && gone.frame.maxX <= main.visibleFrame.maxX
                && gone.frame.maxY <= main.visibleFrame.maxY
        )

        let mostlyOff = WindowFrameRestorer.place(
            saved(1_400, 100, 800, 600),
            screens: [main]
        )
        check(
            "frames: an off-screen window keeps a grabbable edge visible",
            mostlyOff.frame.minX == 1_360
                && mostlyOff.frame.width == 800
        )

        let oversized = WindowFrameRestorer.place(
            saved(0, 0, 2_000, 1_500),
            screens: [main]
        )
        check(
            "frames: a frame larger than the display shrinks to fit",
            oversized.frame.width == 1_440 && oversized.frame.height == 875
        )

        let full = WindowFrameRestorer.place(
            saved(100, 100, 800, 600, fullScreen: true),
            screens: [main]
        )
        check(
            "frames: full screen restores on its display",
            full.isFullScreen && full.frame == main.frame
        )

        let fullGone = WindowFrameRestorer.place(
            saved(100, 100, 800, 600, screen: "gone", fullScreen: true),
            screens: [main]
        )
        check(
            "frames: full screen without its display becomes a normal window",
            !fullGone.isFullScreen && fullGone.screenID == "main"
        )

        let secondary = screen("second", x: -1_920)
        let onSecond = WindowFrameRestorer.place(
            saved(-1_800, 100, 800, 600, screen: "second"),
            screens: [main, secondary]
        )
        check(
            "frames: a window on a second display keeps its position",
            onSecond.screenID == "second" && onSecond.frame == RestoreRect(
                x: -1_800, y: 100, width: 800, height: 600
            )
        )

        let first = saved(100, 100, 800, 600)
        let second = saved(100, 100, 800, 600)
        let cascade = WindowFrameRestorer.placeAll([first, second], screens: [main])
        check(
            "frames: identical saved frames cascade instead of overlapping",
            cascade.count == 2
                && cascade[0].frame == first.frame
                && cascade[1].frame.x == first.frame.x + WindowFrameRestorer.cascadeStep
                && cascade[1].frame.y == first.frame.y - WindowFrameRestorer.cascadeStep
        )
    }

    private static func frameStoreChecks(_ check: (String, Bool) -> Void) {
        let storage = MemoryFrameStorage()
        let store = WindowFrameStore(storage: storage)

        let empty = (try? store.load()) ?? [saved(0, 0, 1, 1)]
        check("frames: a missing file is an empty restore", empty.isEmpty)

        let frames = [
            saved(10, 20, 300, 400, id: "a", screen: "main"),
            saved(-500, 50, 640, 480, id: "b", screen: "second", fullScreen: true),
        ]
        do {
            try store.save(frames)
            let loaded = try store.load()
            check("frames: save and load round-trip in order", loaded == frames)
        } catch {
            check("frames: save and load round-trip in order", false)
        }

        storage.data = Data("not json".utf8)
        check(
            "frames: corrupt data is reported",
            storeError(store) == .corrupt
        )

        storage.data = Data(#"{"version":99,"windows":[]}"#.utf8)
        check(
            "frames: an unsupported version is reported",
            storeError(store) == .unsupportedVersion(99)
        )

        storage.data = Data(repeating: 0, count: WindowFrameStore.maxBytes + 1)
        check(
            "frames: oversized data is rejected before decoding",
            storeError(store) == .tooLarge(limit: WindowFrameStore.maxBytes)
        )

        let tooMany = (0...WindowFrameStore.maxWindows).map {
            saved(0, 0, 100, 100, id: "w\($0)")
        }
        storage.data = nil
        do {
            try store.save(tooMany)
            check("frames: more windows than the limit are rejected", false)
        } catch let error as FrameStoreError {
            check(
                "frames: more windows than the limit are rejected",
                error == .tooManyWindows(limit: WindowFrameStore.maxWindows)
            )
        } catch {
            check("frames: more windows than the limit are rejected", false)
        }

        let duplicate = [
            saved(0, 0, 100, 100, id: "same"),
            saved(10, 10, 100, 100, id: "same"),
        ]
        do {
            try store.save(duplicate)
            check("frames: duplicate window IDs are rejected", false)
        } catch let error as FrameStoreError {
            check(
                "frames: duplicate window IDs are rejected",
                error == .invalidFrame(RestoreWindowID("same"))
            )
        } catch {
            check("frames: duplicate window IDs are rejected", false)
        }

        let notFinite = SavedWindowFrame(
            windowID: RestoreWindowID("nan"),
            frame: RestoreRect(x: .nan, y: 0, width: 100, height: 100),
            screenID: "main",
            isFullScreen: false
        )
        do {
            try store.save([notFinite])
            check("frames: non-finite geometry is rejected", false)
        } catch let error as FrameStoreError {
            check(
                "frames: non-finite geometry is rejected",
                error == .invalidFrame(RestoreWindowID("nan"))
            )
        } catch {
            check("frames: non-finite geometry is rejected", false)
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-frame-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileStore = WindowFrameStore(
            storage: FileFrameStorage(url: directory.appendingPathComponent("window-frames.json"))
        )
        do {
            try fileStore.save(frames)
            check("frames: the file store round-trips", try fileStore.load() == frames)
            let attributes = try FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent("window-frames.json").path
            )
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check("frames: the file is private", mode == 0o600)
        } catch {
            check("frames: the file store round-trips", false)
            check("frames: the file is private", false)
        }
    }

    private static func storeError(_ store: WindowFrameStore) -> FrameStoreError? {
        do {
            _ = try store.load()
            return nil
        } catch let error as FrameStoreError {
            return error
        } catch {
            return nil
        }
    }

    // MARK: - Launch order

    private static func launchOrderChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedDaemon(current: .running(engine: "engine-1"))
        let coordinator = RestoreCoordinator(daemon: daemon, appEngine: "engine-1")
        var events: [String] = []

        coordinator.onShowWindows = { _ in events.append("frame") }
        coordinator.onAttachPane = { pane, size in
            events.append("attach:\(pane.id.rawValue):\(size.cols)x\(size.rows)")
        }
        coordinator.onPaneReady = { id, _ in events.append("ready:\(id.rawValue)") }
        coordinator.onPaneHistory = { id, last in
            events.append("history:\(id.rawValue):\(last)")
        }
        coordinator.onPaneLive = { id, _ in events.append("live:\(id.rawValue)") }

        coordinator.begin(windows: [window("w1", panes: [("p1", viewSize())])])

        check(
            "launch: the window frame is shown before attach",
            events == ["frame", "attach:p1:100x30"] && coordinator.phase == .attaching
        )

        coordinator.paneReady(RestorePaneID("p1"), sequence: 10)
        check(
            "launch: READY draws before any history",
            events == ["frame", "attach:p1:100x30", "ready:p1"] && coordinator.phase == .live
        )

        coordinator.paneHistory(RestorePaneID("p1"), last: false)
        check(
            "launch: history fills behind the drawn screen",
            events.last == "history:p1:false"
                && coordinator.paneState(RestorePaneID("p1"))?.historyPages == 1
                && coordinator.phase == .live
        )

        coordinator.paneLive(RestorePaneID("p1"), sequence: 11)
        check("launch: live events follow READY", events.last == "live:p1")

        let twoPanes = ScriptedDaemon(current: .running(engine: "engine-1"))
        let two = RestoreCoordinator(daemon: twoPanes, appEngine: "engine-1")
        two.begin(windows: [window("w", panes: [("a", viewSize()), ("b", viewSize())])])
        two.paneReady(RestorePaneID("a"), sequence: 1)
        let afterFirst = two.phase
        two.paneReady(RestorePaneID("b"), sequence: 1)
        check(
            "launch: the launch is live after every pane drew READY",
            afterFirst == .attaching && two.phase == .live
        )

        let emptyDaemon = ScriptedDaemon(current: .running(engine: "engine-1"))
        let empty = RestoreCoordinator(daemon: emptyDaemon, appEngine: "engine-1")
        empty.begin(windows: [window("empty", panes: [])])
        check("launch: a window without panes still completes", empty.phase == .live)
    }

    // MARK: - Daemon

    private static func daemonChecks(_ check: (String, Bool) -> Void) {
        let down = ScriptedDaemon(current: .notRunning)
        down.startResults = [.success(.running(engine: "engine-1"))]
        let started = RestoreCoordinator(daemon: down, appEngine: "engine-1")
        var attached = 0
        started.onAttachPane = { _, _ in attached += 1 }
        started.begin(windows: [window("w", panes: [("p", viewSize())])])
        check(
            "daemon: a down daemon is started once before attach",
            down.startCalls == 1 && attached == 1 && started.phase == .attaching
        )

        let fails = ScriptedDaemon(current: .notRunning)
        fails.startResults = [.failure(StubError())]
        let failed = RestoreCoordinator(daemon: fails, appEngine: "engine-1")
        var failure: RestoreFailure?
        failed.onFailure = { failure = $0 }
        failed.begin(windows: [window("w", panes: [("p", viewSize())])])
        check(
            "daemon: a start failure is reported without attaching",
            failed.phase == .failed(.daemonStartFailed) && failure == .daemonStartFailed
        )

        let stillDown = ScriptedDaemon(current: .notRunning)
        stillDown.startResults = [.success(.notRunning)]
        let unavailable = RestoreCoordinator(daemon: stillDown, appEngine: "engine-1")
        unavailable.begin(windows: [window("w", panes: [("p", viewSize())])])
        check(
            "daemon: a daemon that stays down fails the launch",
            unavailable.phase == .failed(.daemonUnavailable)
        )

        let attachFails = ScriptedDaemon(current: .running(engine: "engine-1"))
        let attach = RestoreCoordinator(daemon: attachFails, appEngine: "engine-1")
        attach.begin(windows: [window("w", panes: [("p", viewSize())])])
        attach.paneAttachFailed(RestorePaneID("p"))
        check(
            "daemon: an attach failure names the pane",
            attach.phase == .failed(.attachFailed(RestorePaneID("p")))
        )
    }

    // MARK: - Version mismatch

    private static func versionMismatchChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedDaemon(current: .engineMismatch(daemonEngine: "old-engine"))
        let coordinator = RestoreCoordinator(daemon: daemon, appEngine: "new-engine")
        var presented: VersionMismatch?
        var showed = 0
        var attached = 0
        coordinator.onVersionChoiceNeeded = { presented = $0 }
        coordinator.onShowWindows = { _ in showed += 1 }
        coordinator.onAttachPane = { _, _ in attached += 1 }

        coordinator.begin(windows: [window("w", panes: [("p", viewSize())])])
        check(
            "version: a mismatch blocks attach until the user chooses",
            coordinator.phase == .awaitingVersionChoice
                && presented?.daemonEngine == "old-engine"
                && presented?.options.count == 3
                && showed == 0 && attached == 0
        )
        check(
            "version: options describe the session-ending choice",
            VersionChoice.restartDaemon.isDestructive
                && !VersionChoice.keepDaemon.isDestructive
                && !VersionChoice.cancel.isDestructive
                && !VersionChoice.restartDaemon.title.isEmpty
        )

        coordinator.resolveVersionChoice(.cancel)
        check(
            "version: cancel leaves the daemon and opens nothing",
            coordinator.phase == .cancelled && showed == 0 && attached == 0
        )

        let keepDaemon = ScriptedDaemon(current: .engineMismatch(daemonEngine: "old-engine"))
        let keep = RestoreCoordinator(daemon: keepDaemon, appEngine: "new-engine")
        var keepAttached = 0
        var keepShowed = 0
        keep.onShowWindows = { _ in keepShowed += 1 }
        keep.onAttachPane = { _, _ in keepAttached += 1 }
        keep.begin(windows: [window("w", panes: [("p", viewSize())])])
        keep.resolveVersionChoice(.keepDaemon)
        check(
            "version: keeping the daemon shows windows without attaching",
            keep.phase == .plainTextOnly && keepShowed == 1 && keepAttached == 0
        )

        let restart = ScriptedDaemon(current: .engineMismatch(daemonEngine: "old-engine"))
        restart.restartResults = [.success(.running(engine: "new-engine"))]
        let restarted = RestoreCoordinator(daemon: restart, appEngine: "new-engine")
        var restartAttached = 0
        restarted.onAttachPane = { _, _ in restartAttached += 1 }
        restarted.begin(windows: [window("w", panes: [("p", viewSize())])])
        restarted.resolveVersionChoice(.restartDaemon)
        check(
            "version: restarting the daemon attaches the restore",
            restart.restartCalls == 1 && restartAttached == 1 && restarted.phase == .attaching
        )

        let restartFails = ScriptedDaemon(current: .engineMismatch(daemonEngine: "old-engine"))
        restartFails.restartResults = [.failure(StubError())]
        let restartFailed = RestoreCoordinator(daemon: restartFails, appEngine: "new-engine")
        restartFailed.begin(windows: [window("w", panes: [("p", viewSize())])])
        restartFailed.resolveVersionChoice(.restartDaemon)
        check(
            "version: a failed restart is reported",
            restartFailed.phase == .failed(.daemonStartFailed)
        )

        let runningMismatch = ScriptedDaemon(current: .running(engine: "other-engine"))
        let running = RestoreCoordinator(daemon: runningMismatch, appEngine: "new-engine")
        running.begin(windows: [window("w", panes: [("p", viewSize())])])
        check(
            "version: a running daemon with another engine is a mismatch",
            running.phase == .awaitingVersionChoice
        )
    }

    // MARK: - History and reattach

    private static func historyChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedDaemon(current: .running(engine: "engine-1"))
        let coordinator = RestoreCoordinator(daemon: daemon, appEngine: "engine-1")
        var reattaches: [(RestorePaneID, ReattachReason)] = []
        var histories = 0
        coordinator.onReattachPane = { reattaches.append(($0.id, $1)) }
        coordinator.onPaneHistory = { _, _ in histories += 1 }
        coordinator.begin(windows: [window("w", panes: [("p", viewSize())])])

        coordinator.paneHistory(RestorePaneID("p"), last: false)
        check(
            "history: history before READY requests a fresh attach",
            reattaches.count == 1
                && reattaches.first?.1 == .historyBeforeReady
                && histories == 0
                && coordinator.phase == .attaching
        )

        coordinator.paneReady(RestorePaneID("p"), sequence: 20)
        coordinator.paneHistory(RestorePaneID("p"), last: false)
        coordinator.paneResized(RestorePaneID("p"))
        check(
            "history: a resize before history finishes reattaches",
            reattaches.count == 2
                && reattaches.last?.1 == .resizeDuringHistory
                && coordinator.paneState(RestorePaneID("p"))?.historyPages == 0
                && coordinator.phase == .attaching
        )

        coordinator.paneResized(RestorePaneID("p"))
        check(
            "history: a resize storm asks for one attach at a time",
            reattaches.count == 2
        )

        coordinator.paneReady(RestorePaneID("p"), sequence: 30)
        coordinator.paneHistory(RestorePaneID("p"), last: true)
        coordinator.paneResized(RestorePaneID("p"))
        check(
            "history: a resize after complete history is ordinary",
            reattaches.count == 2
                && coordinator.paneState(RestorePaneID("p"))?.historyComplete == true
                && coordinator.phase == .live
        )

        coordinator.paneGap(RestorePaneID("p"))
        check(
            "history: a sequence gap reattaches",
            reattaches.last?.1 == .sequenceGap
                && coordinator.paneState(RestorePaneID("p"))?.hasDrawnReady == false
        )

        coordinator.paneResync(RestorePaneID("p"))
        check(
            "history: a resync does not double-request while reattaching",
            reattaches.count == 3
        )
    }

    // MARK: - Scroll

    private static func scrollChecks(_ check: (String, Bool) -> Void) {
        let daemon = ScriptedDaemon(current: .running(engine: "engine-1"))
        let coordinator = RestoreCoordinator(daemon: daemon, appEngine: "engine-1")
        coordinator.begin(windows: [window("w", panes: [("p", viewSize())])])
        coordinator.paneReady(RestorePaneID("p"), sequence: 1)

        check(
            "scroll: restore opens at live",
            coordinator.paneState(RestorePaneID("p"))?.scrollPinnedToLive == true
        )

        coordinator.noteUserScrolled(RestorePaneID("p"))
        coordinator.paneHistory(RestorePaneID("p"), last: false)
        check(
            "scroll: filling history does not drag a scrolled-back view",
            coordinator.paneState(RestorePaneID("p"))?.scrollPinnedToLive == false
        )

        coordinator.scrollToLive(RestorePaneID("p"))
        check(
            "scroll: jumping to live re-pins the view",
            coordinator.paneState(RestorePaneID("p"))?.scrollPinnedToLive == true
        )
    }
}

@MainActor
private final class ScriptedDaemon: DaemonControl {
    var current: DaemonStatus
    var startResults: [Result<DaemonStatus, Error>] = []
    var restartResults: [Result<DaemonStatus, Error>] = []
    private(set) var startCalls = 0
    private(set) var restartCalls = 0

    init(current: DaemonStatus) {
        self.current = current
    }

    func status() -> DaemonStatus {
        current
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
}

private struct StubError: Error {}

private final class MemoryFrameStorage: FrameStorage {
    var data: Data?

    func read() throws -> Data? {
        data
    }

    func write(_ data: Data) throws {
        self.data = data
    }
}
