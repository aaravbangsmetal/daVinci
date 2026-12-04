import DaVinciKit
import Foundation

@MainActor
enum DaemonUpdateChecks {
    static func run(_ check: (String, Bool) -> Void) {
        versionChecks(check)
        engineChecks(check)
        currentChecks(check)
        startChecks(check)
        upgradeChecks(check)
        deferredChecks(check)
        choiceChecks(check)
        downgradeChecks(check)
        raceChecks(check)
        failureChecks(check)
        launchAgentGateChecks(check)
        launchAgentPathChecks(check)
    }

    private static func build(
        _ version: String,
        _ engine: String = "engine-1"
    ) -> DaemonBuild {
        DaemonBuild(version: version, engine: engine)
    }

    // MARK: - Versions

    private static func versionChecks(_ check: (String, Bool) -> Void) {
        let short = DaemonVersion("1.2")
        let long = DaemonVersion("1.2.0")
        let newer = DaemonVersion("1.10.0")
        check(
            "daemon update: dotted versions compare numerically",
            short == long && short! < newer!
        )
        check(
            "daemon update: a non-numeric version is not ordered",
            DaemonVersion("1.2-beta") == nil && DaemonVersion("") == nil
        )
        check(
            "daemon update: equal builds have no update",
            build("1.2.0").relation(to: build("1.2.0")) == .same
        )
        check(
            "daemon update: a newer bundled build is an upgrade",
            build("2.0.0").relation(to: build("1.0.0")) == .bundledNewer
        )
        check(
            "daemon update: an older bundled build is a downgrade",
            build("1.0.0").relation(to: build("2.0.0")) == .runningNewer
        )
        check(
            "daemon update: an engine change is still a different build",
            build("2.0.0", "new-engine").relation(to: build("2.0.0", "old-engine"))
                == .differing
        )
    }

    // MARK: - Engine change

    private static func engineChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(
            running: build("2.0.0", "old-engine"),
            bundled: build("2.0.0", "new-engine"),
            sessions: 2
        )
        let coordinator = DaemonUpdateCoordinator(host: host)
        coordinator.evaluate()
        check(
            "daemon update: an engine change with live sessions is deferred",
            coordinator.pendingUpdate?.relation == .differing
                && coordinator.pendingUpdate?.sessions == 2
                && host.replacements.isEmpty
        )
    }

    // MARK: - No change

    private static func currentChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(running: build("2.0.0"), bundled: build("2.0.0"))
        let coordinator = DaemonUpdateCoordinator(host: host)
        coordinator.evaluate()
        check(
            "daemon update: a matching build does nothing",
            coordinator.phase == .current && host.replacements.isEmpty
        )
    }

    // MARK: - Start

    private static func startChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(running: nil, bundled: build("2.0.0"))
        let coordinator = DaemonUpdateCoordinator(host: host)
        coordinator.evaluate()
        check(
            "daemon update: no running daemon starts the bundled one",
            coordinator.phase == .updated
                && host.replacements.count == 1
                && host.replacements.first?.endingSessions == false
        )
    }

    // MARK: - Upgrade, no sessions

    private static func upgradeChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(running: build("1.0.0"), bundled: build("2.0.0"))
        let coordinator = DaemonUpdateCoordinator(host: host)
        coordinator.evaluate()
        check(
            "daemon update: an idle old daemon is replaced without ending anything",
            coordinator.phase == .updated
                && host.replacements == [Replacement(endingSessions: false, sessions: 0)]
        )
    }

    // MARK: - Deferred

    private static func deferredChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0"),
            sessions: 3
        )
        let coordinator = DaemonUpdateCoordinator(host: host)
        var phases: [DaemonUpdatePhase] = []
        coordinator.onPhaseChange = { phases.append($0) }

        coordinator.evaluate()
        let prompt = coordinator.pendingUpdate
        check(
            "daemon update: live sessions keep the running daemon",
            coordinator.phase == .pending(prompt ?? emptyPrompt)
                && prompt?.relation == .bundledNewer
                && prompt?.sessions == 3
                && host.replacements.isEmpty
        )
        check(
            "daemon update: only one option ends sessions and it is named",
            prompt?.options.count == 3
                && prompt?.options.filter(\.isDestructive).count == 1
                && prompt?.options.first(where: \.isDestructive)?.choice
                    == .endSessionsNow
        )

        host.sessions = 1
        coordinator.sessionEnded()
        check(
            "daemon update: one remaining session still defers",
            coordinator.pendingUpdate?.sessions == 1
                && host.replacements.isEmpty
        )

        host.sessions = 0
        coordinator.sessionEnded()
        check(
            "daemon update: the bundled daemon starts after the last session ends",
            coordinator.phase == .updated
                && host.replacements == [Replacement(endingSessions: false, sessions: 0)]
                && phases.contains(.pending(prompt ?? emptyPrompt))
        )
    }

    // MARK: - Choices

    private static func choiceChecks(_ check: (String, Bool) -> Void) {
        let idle = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0"),
            sessions: 2
        )
        let idleCoordinator = DaemonUpdateCoordinator(host: idle)
        idleCoordinator.choose(.endSessionsNow)
        check(
            "daemon update: a choice before any prompt does nothing",
            idleCoordinator.phase == .idle && idle.replacements.isEmpty
        )

        let waiting = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0"),
            sessions: 2
        )
        let waitCoordinator = DaemonUpdateCoordinator(host: waiting)
        waitCoordinator.evaluate()
        waitCoordinator.choose(.waitForSessions)
        check(
            "daemon update: waiting keeps the prompt and starts nothing",
            waitCoordinator.pendingUpdate != nil && waiting.replacements.isEmpty
        )

        let keeping = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0"),
            sessions: 2
        )
        let keepCoordinator = DaemonUpdateCoordinator(host: keeping)
        keepCoordinator.evaluate()
        keepCoordinator.choose(.keepRunning)
        check(
            "daemon update: keeping the daemon ends no session",
            keepCoordinator.phase == .kept && keeping.replacements.isEmpty
        )

        let ending = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0"),
            sessions: 4
        )
        let endCoordinator = DaemonUpdateCoordinator(host: ending)
        endCoordinator.evaluate()
        endCoordinator.choose(.endSessionsNow)
        check(
            "daemon update: the destructive choice ends sessions explicitly",
            endCoordinator.phase == .updated
                && ending.replacements == [Replacement(endingSessions: true, sessions: 4)]
        )
    }

    // MARK: - Downgrade

    private static func downgradeChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(
            running: build("3.0.0"),
            bundled: build("1.0.0"),
            sessions: 1
        )
        let coordinator = DaemonUpdateCoordinator(host: host)
        coordinator.evaluate()
        check(
            "daemon update: an old app keeps a newer running daemon",
            coordinator.pendingUpdate?.relation == .runningNewer
                && host.replacements.isEmpty
        )

        host.sessions = 0
        coordinator.sessionEnded()
        check(
            "daemon update: the old app's daemon waits for an idle daemon",
            coordinator.phase == .updated
                && host.replacements == [Replacement(endingSessions: false, sessions: 0)]
        )

        let busy = ScriptedHost(
            running: build("3.0.0"),
            bundled: build("1.0.0"),
            sessions: 2
        )
        let busyCoordinator = DaemonUpdateCoordinator(host: busy)
        busyCoordinator.evaluate()
        check(
            "daemon update: a downgrade never ends a live session by default",
            busyCoordinator.pendingUpdate != nil && busy.replacements.isEmpty
        )
    }

    // MARK: - Race

    private static func raceChecks(_ check: (String, Bool) -> Void) {
        let host = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0"),
            sessions: 1
        )
        let coordinator = DaemonUpdateCoordinator(host: host)
        coordinator.evaluate()

        // The caller saw zero, but a new session arrived before the replace.
        host.sessions = 1
        coordinator.sessionsChanged(to: 0)
        check(
            "daemon update: a session that appears during replacement defers again",
            coordinator.pendingUpdate?.sessions == 1
                && host.replacements.isEmpty
                && !host.refusedUnsafeCall
        )
    }

    // MARK: - Failure

    private static func failureChecks(_ check: (String, Bool) -> Void) {
        let missing = ScriptedHost(running: build("1.0.0"), bundled: nil)
        let missingCoordinator = DaemonUpdateCoordinator(host: missing)
        missingCoordinator.evaluate()
        check(
            "daemon update: a missing bundled daemon is reported",
            missingCoordinator.phase == .failed(.bundledDaemonMissing)
                && missing.replacements.isEmpty
        )

        let failing = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0")
        )
        failing.replacementResults = [.failure(ScriptedError())]
        let failedCoordinator = DaemonUpdateCoordinator(host: failing)
        failedCoordinator.evaluate()
        check(
            "daemon update: a failed replacement is reported",
            failedCoordinator.phase == .failed(.replacementFailed)
                && failing.running == build("1.0.0")
        )

        let mismatched = ScriptedHost(
            running: build("1.0.0"),
            bundled: build("2.0.0")
        )
        mismatched.replacementResults = [.success(build("9.0.0"))]
        let mismatchCoordinator = DaemonUpdateCoordinator(host: mismatched)
        mismatchCoordinator.evaluate()
        check(
            "daemon update: a replacement with another build is rejected",
            mismatchCoordinator.phase == .failed(.replacementMismatch)
        )
    }

    // MARK: - Launch agent gate

    private static func launchAgentGateChecks(_ check: (String, Bool) -> Void) {
        do {
            let (bundle, root) = try temporaryBundle()
            defer { try? FileManager.default.removeItem(at: root) }
            let service = ScriptedService()
            let storage = MemoryStorage()
            let current = try bundle.fingerprint()
            let old = LaunchAgentFingerprint(
                path: current.path,
                device: current.device,
                inode: current.inode + 1,
                size: current.size,
                modifiedSeconds: current.modifiedSeconds,
                modifiedNanoseconds: current.modifiedNanoseconds
            )
            let stale = LaunchAgentRecord(
                bundlePath: bundle.bundleURL.path,
                fingerprint: old
            )
            try LaunchAgentRecordStore(storage: storage).save(stale)
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )

            check(
                "daemon update: a replaced daemon is noticed before repair",
                controller.replacementNeeded()
            )
            check(
                "daemon update: a deferred repair leaves the running job alone",
                controller.ensureRegistered(allowReplacement: false) == .registered
                    && service.calls.isEmpty
                    && ((try? LaunchAgentRecordStore(storage: storage).load()) ?? nil)
                        == stale
            )
            check(
                "daemon update: the repair happens when sessions allow it",
                controller.ensureRegistered(allowReplacement: true) == .registered
                    && service.calls == ["unregister", "register"]
                    && ((try? LaunchAgentRecordStore(storage: storage).load()) ?? nil)
                        != stale
            )
        } catch {
            check("daemon update: launch agent gate", false)
        }
    }

    private static func launchAgentPathChecks(_ check: (String, Bool) -> Void) {
        do {
            let (bundle, root) = try temporaryBundle()
            defer { try? FileManager.default.removeItem(at: root) }
            let service = ScriptedService()
            let storage = MemoryStorage()
            let moved = LaunchAgentRecord(
                bundlePath: bundle.bundleURL.path + "-moved",
                fingerprint: try bundle.fingerprint()
            )
            try LaunchAgentRecordStore(storage: storage).save(moved)
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )

            check(
                "daemon update: a moved bundle is noticed before repair",
                controller.replacementNeeded()
            )
            check(
                "daemon update: a live moved bundle is not unregistered",
                controller.ensureRegistered(allowReplacement: false) == .registered
                    && service.calls.isEmpty
            )
            check(
                "daemon update: a moved bundle repairs once sessions allow it",
                controller.ensureRegistered(allowReplacement: true) == .registered
                    && service.calls == ["unregister", "register"]
            )
        } catch {
            check("daemon update: moved bundle gate", false)
        }
    }

    // MARK: - Fixtures

    private struct Replacement: Equatable {
        let endingSessions: Bool
        let sessions: Int
    }

    private static let emptyPrompt = DaemonUpdatePrompt(
        running: DaemonBuild(version: "0", engine: "0"),
        bundled: DaemonBuild(version: "0", engine: "0"),
        relation: .same,
        sessions: 0
    )

    private struct ScriptedError: Error {}

    @MainActor
    private final class ScriptedHost: DaemonUpdateHost {
        var running: DaemonBuild?
        let bundled: DaemonBuild?
        var sessions: Int
        var replacementResults: [Result<DaemonBuild, Error>] = []
        private(set) var replacements: [Replacement] = []
        private(set) var refusedUnsafeCall = false

        init(running: DaemonBuild?, bundled: DaemonBuild?, sessions: Int = 0) {
            self.running = running
            self.bundled = bundled
            self.sessions = sessions
        }

        func runningDaemon() -> DaemonBuild? { running }

        func bundledDaemon() -> DaemonBuild? { bundled }

        func liveSessionCount() -> Int { sessions }

        func replaceRunningDaemon(endingSessions: Bool) throws -> DaemonBuild {
            replacements.append(Replacement(endingSessions: endingSessions, sessions: sessions))
            if !endingSessions && sessions > 0 {
                refusedUnsafeCall = true
                throw ScriptedError()
            }
            let installed: DaemonBuild
            if replacementResults.isEmpty {
                installed = bundled ?? DaemonBuild(version: "0", engine: "0")
            } else {
                installed = try replacementResults.removeFirst().get()
            }
            running = installed
            return installed
        }
    }

    private static var templateURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("LaunchAgents/agent.plist.in")
    }

    private static func temporaryBundle() throws -> (LaunchAgentBundle, URL) {
        let identifier = "com.example.davinci"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-update-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("daVinci.app", isDirectory: true)
        let program = app.appendingPathComponent("Contents/MacOS/davincid")
        try FileManager.default.createDirectory(
            at: program.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: program)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: program.path
        )

        let bundle = try LaunchAgentBundle(bundleURL: app, bundleIdentifier: identifier)
        try FileManager.default.createDirectory(
            at: bundle.plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let template = try String(contentsOf: templateURL, encoding: .utf8)
        let rendered = template.replacingOccurrences(of: "@BUNDLE_ID@", with: identifier)
        try Data(rendered.utf8).write(to: bundle.plistURL)
        return (bundle, root)
    }

    private final class ScriptedService: LaunchAgentService, @unchecked Sendable {
        private(set) var calls: [String] = []

        func status() -> LaunchAgentServiceStatus { .enabled }

        func register() throws {
            calls.append("register")
        }

        func unregister() throws {
            calls.append("unregister")
        }
    }

    private final class MemoryStorage: LaunchAgentRecordStorage, @unchecked Sendable {
        private var data: Data?

        func read() throws -> Data? { data }

        func write(_ data: Data) throws {
            self.data = data
        }

        func remove() throws {
            data = nil
        }
    }
}
