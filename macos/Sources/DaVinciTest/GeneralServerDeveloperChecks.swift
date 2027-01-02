@testable import DaVinciKit
import Foundation

/// Checks for the General, Server and Developer settings pages: the live
/// update strings, the login item state machine, the server's duration text
/// and the developer socket URL.
@MainActor
enum GeneralServerDeveloperChecks {
    static func run(_ check: (String, Bool) -> Void) {
        updateChecks(check)
        sharedUpdateChecks(check)
        loginItemChecks(check)
        serverChecks(check)
        developerChecks(check)
        reloadChecks(check)
    }

    private static func updateChecks(_ check: (String, Bool) -> Void) {
        let version = "1.2.3"
        check(
            "settings general: the update titles follow the live state",
            UpdateStatusModel.title(for: .idle, version: version) == "daVinci 1.2.3"
                && UpdateStatusModel.title(for: .checking, version: version)
                    == "Checking for updates\u{2026}"
                && UpdateStatusModel.title(for: .upToDate, version: version)
                    == "daVinci is up to date"
                && UpdateStatusModel.title(for: .failed("x"), version: version)
                    == "Update check failed"
        )
        let manifest = UpdateFeed.Manifest(
            bundleIdentifier: "com.example.davinci",
            channel: "stable",
            version: UpdateVersion("2.0.0")!,
            build: 200,
            artifact: UpdateFeed.Artifact(
                url: URL(string: "https://example.com/daVinci.zip")!,
                sha256: String(repeating: "0", count: 64),
                size: 1
            ),
            notes: ""
        )
        check(
            "settings general: an available release names its version",
            UpdateStatusModel.title(for: .available(manifest), version: version)
                == "daVinci 2.0.0 is available"
        )
        let checked = Date(timeIntervalSince1970: 1_700_000_000)
        let subtitle = UpdateStatusModel.subtitle(
            for: .upToDate,
            isConfigured: true,
            lastCheckedAt: checked,
            now: checked.addingTimeInterval(7_200)
        )
        check(
            "settings general: last checked is relative and live",
            subtitle.hasPrefix("Last checked ")
                && subtitle != UpdateStatusModel.lastCheckedText(nil)
                && UpdateStatusModel.lastCheckedText(nil) == "Not checked yet"
        )
        check(
            "settings general: an unconfigured build says so",
            UpdateStatusModel.subtitle(
                for: .idle,
                isConfigured: false,
                lastCheckedAt: nil,
                now: checked
            ) == "This build has no signed update feed."
        )
        check(
            "settings general: the badge follows the update state",
            UpdateStatusModel.badge(for: .upToDate) == .upToDate
                && UpdateStatusModel.badge(for: .checking) == .checking
                && UpdateStatusModel.badge(for: .available(manifest)) == .available
                && UpdateStatusModel.badge(for: .idle) == .none
        )

        let suite = "davinci.tests.update.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suite) {
            defaults.set(checked, forKey: UpdateStatusModel.lastCheckedKey)
            let model = UpdateStatusModel(defaults: defaults, bundle: .main)
            check(
                "settings general: the last check date persists",
                model.lastCheckedAt == checked
            )
            defaults.removePersistentDomain(forName: suite)
        } else {
            check("settings general: the last check date persists", false)
        }
    }

    private struct OfflineUpdateTransport: UpdateTransport {
        func fetchFeed(from url: URL) async throws -> Data {
            throw URLError(.notConnectedToInternet)
        }

        func downloadArtifact(
            from url: URL,
            expectedSize: Int,
            into directory: URL
        ) async throws -> URL {
            throw URLError(.notConnectedToInternet)
        }
    }

    private static func sharedUpdateChecks(_ check: (String, Bool) -> Void) {
        let suite = "davinci.tests.update.menu.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            check("settings general: a menu check updates the pane state", false)
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = UpdateStatusModel(
            defaults: defaults,
            version: "1.2.3",
            configuration: UpdateConfiguration(
                feedURL: URL(string: "https://example.com/feed.json")!,
                publicKey: Data(repeating: 0, count: 32)
            ),
            identity: UpdateBundleIdentity(
                bundleIdentifier: "com.example.davinci",
                version: UpdateVersion("1.2.3")!,
                build: 1,
                executableName: "daVinci"
            ),
            bundleURL: URL(fileURLWithPath: "/tmp/daVinci.app"),
            transport: OfflineUpdateTransport()
        )
        var presented: [UpdateController.State] = []
        model.check(presenting: { presented.append($0) })
        waitUntil { model.lastCheckedAt != nil }
        check(
            "settings general: a menu check updates the pane state",
            model.badge == .failed && presented.last == model.state
        )
        check(
            "settings general: a menu check persists the date",
            defaults.object(forKey: UpdateStatusModel.lastCheckedKey) as? Date
                == model.lastCheckedAt && model.lastCheckedAt != nil
        )
    }

    private static func loginItemChecks(_ check: (String, Bool) -> Void) {
        let service = ScriptedLoginItemService(.notRegistered)
        let model = GeneralLoginItemModel(service: service)
        model.refresh()
        waitUntil { model.status == .notRegistered }
        check(
            "settings general: the login item reads the system state",
            model.status == .notRegistered
                && model.isOn == false
                && model.statusText.contains("does not open")
        )

        model.setEnabled(true)
        waitUntil { !model.isApplying }
        check(
            "settings general: turning it on registers the login item",
            service.calls == ["register"]
                && model.status == .enabled
                && model.isOn
                && !model.needsApproval
        )

        model.setEnabled(false)
        waitUntil { !model.isApplying }
        check(
            "settings general: turning it off removes the login item",
            service.calls == ["register", "unregister"]
                && model.status == .notRegistered
                && !model.isOn
        )

        let approval = ScriptedLoginItemService(.requiresApproval)
        let approvalModel = GeneralLoginItemModel(service: approval)
        approvalModel.refresh()
        waitUntil { approvalModel.status == .requiresApproval }
        check(
            "settings general: approval still reads as on and offers help",
            approvalModel.isOn && approvalModel.needsApproval
        )

        let failing = ScriptedLoginItemService(.notRegistered)
        failing.fails = true
        let failingModel = GeneralLoginItemModel(service: failing)
        failingModel.setEnabled(true)
        waitUntil { !failingModel.isApplying }
        check(
            "settings general: a failed change reports an error",
            failingModel.status == .notRegistered
                && failingModel.error != nil
                && failingModel.statusText == failingModel.error
        )
    }

    private static func serverChecks(_ check: (String, Bool) -> Void) {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        check(
            "settings server: the running duration is live and abbreviated",
            ServerPane.runningDuration(
                from: start,
                now: start.addingTimeInterval(86_400 + 7 * 3_600 + 59 * 60)
            ) == "1d 7h"
                && ServerPane.runningDuration(
                    from: start,
                    now: start.addingTimeInterval(3 * 3_600 + 5 * 60)
                ) == "3h 5m"
                && ServerPane.runningDuration(from: start, now: start.addingTimeInterval(300))
                    == "5m"
        )
        let json = """
        {"daemon_id":"5f0c1a94b3d24e6fa871c2d09e13b5d7","pid":5150,\
        "started_wall_ms":1700000000000,"phase":"running","clients":1,\
        "panes":3,"crash_recovered":false,"version":"9.9.9"}
        """
        let status = DaemonStatusFile.parse(Data(json.utf8))
        check(
            "settings server: the installed version is live",
            status != nil && ServerPane.versionText(status: status) == "9.9.9"
                && !ServerPane.versionText(status: nil).isEmpty
        )
    }

    private static func developerChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings developer: the local socket is a percent-encoded URL",
            DeveloperPane.unixSocketURL(for: "/Users/a b/da vinci.sock")
                == "unix:///Users/a%20b/da%20vinci.sock"
                && DeveloperPane.unixSocketURL(for: "/tmp/davincid.sock")
                    == "unix:///tmp/davincid.sock"
        )
    }

    private static func reloadChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-reload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let url = directory.appendingPathComponent("config.toml")
            try Data("window.showOnLaunch = false\n".utf8).write(to: url)
            let model = SettingsModel(url: url, config: .default)
            model.reloadFromDisk()
            waitUntil { model.showWindowOnLaunch == false }
            check(
                "settings developer: reload applies a hand edit",
                model.showWindowOnLaunch == false
                    && model.externalError == nil
                    && model.saveError == nil
            )

            try Data("not a setting\n".utf8).write(to: url)
            model.reloadFromDisk()
            waitUntil { model.externalError != nil }
            check(
                "settings developer: reload reports a parse error",
                model.externalError != nil
                    && model.showWindowOnLaunch == false
            )
        } catch {
            check("settings developer: reload applies a hand edit", false)
            check("settings developer: reload reports a parse error", false)
        }
    }

    private static func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
}

private final class ScriptedLoginItemService: GeneralLoginItemService, @unchecked Sendable {
    private let lock = NSLock()
    private var current: GeneralLoginItemStatus
    private var recorded: [String] = []
    private var shouldFail = false

    init(_ status: GeneralLoginItemStatus) {
        current = status
    }

    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var fails: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return shouldFail
        }
        set {
            lock.lock()
            shouldFail = newValue
            lock.unlock()
        }
    }

    func status() -> GeneralLoginItemStatus {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func register() throws {
        lock.lock()
        defer { lock.unlock() }
        recorded.append("register")
        if shouldFail { throw ScriptedError.failed }
        current = .enabled
    }

    func unregister() throws {
        lock.lock()
        defer { lock.unlock() }
        recorded.append("unregister")
        if shouldFail { throw ScriptedError.failed }
        current = .notRegistered
    }

    private enum ScriptedError: Error {
        case failed
    }
}
