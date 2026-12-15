import CryptoKit
@testable import DaVinciKit
import Foundation

/// Checks for the General, Server and Developer settings pages: the live
/// update strings, the login item state machine, the server's duration text
/// and the developer socket URL.
@MainActor
enum GeneralServerDeveloperChecks {
    static func run(_ check: (String, Bool) -> Void) {
        updateChecks(check)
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

        check(
            "settings general: update channels filter signed feed manifests",
            UpdateChannel.stable.accepts("stable")
                && !UpdateChannel.stable.accepts("beta")
                && UpdateChannel.beta.accepts("beta")
                && UpdateChannel.beta.accepts("stable")
        )
        let betaConfig = UpdateConfiguration.current(
            for: .beta,
            environment: [
                UpdateConfiguration.feedEnvironment: "https://example.com/stable.json",
                UpdateConfiguration.betaFeedEnvironment: "https://example.com/beta.json",
                UpdateConfiguration.publicKeyEnvironment: Data(repeating: 1, count: 32).base64EncodedString(),
            ]
        )
        let stableConfig = UpdateConfiguration.current(
            for: .stable,
            environment: [
                UpdateConfiguration.feedEnvironment: "https://example.com/stable.json",
                UpdateConfiguration.betaFeedEnvironment: "https://example.com/beta.json",
                UpdateConfiguration.publicKeyEnvironment: Data(repeating: 1, count: 32).base64EncodedString(),
            ]
        )
        check(
            "settings general: beta channel resolves its signed feed URL",
            betaConfig?.feedURL.absoluteString == "https://example.com/beta.json"
                && stableConfig?.feedURL.absoluteString == "https://example.com/stable.json"
        )
        let betaKeyOnly = UpdateConfiguration.current(
            for: .beta,
            environment: [
                UpdateConfiguration.feedEnvironment: "https://example.com/stable.json",
                UpdateConfiguration.publicKeyEnvironment: Data(repeating: 1, count: 32).base64EncodedString(),
                UpdateConfiguration.betaPublicKeyEnvironment: Data(repeating: 2, count: 32).base64EncodedString(),
            ]
        )
        check(
            "settings general: beta public key without beta feed URL is rejected",
            betaKeyOnly == nil
        )

        channelControllerChecks(check)
    }

    private static func channelControllerChecks(_ check: (String, Bool) -> Void) {
        let key = Curve25519.Signing.PrivateKey()
        let sha = String(repeating: "a", count: 64)
        let payloadObject: [String: Any] = [
            "bundle": "com.davinci.app",
            "channel": "beta",
            "version": "2.0.0",
            "build": 200,
            "artifact": [
                "url": "https://example.com/daVinci-2.0.0.zip",
                "sha256": sha,
                "size": 1234,
            ],
            "notes": "",
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payloadObject),
              let signature = try? key.signature(for: payloadData),
              let feedData = try? JSONSerialization.data(withJSONObject: [
                  "format": 1,
                  "payload": payloadData.base64EncodedString(),
                  "signature": signature.base64EncodedString(),
              ]),
              let feedURL = URL(string: "https://example.com/feed.json")
        else {
            check("settings general: signed beta feed fixture encodes", false)
            return
        }

        let config = UpdateConfiguration(
            feedURL: feedURL,
            publicKey: key.publicKey.rawRepresentation
        )
        let identity = UpdateBundleIdentity(
            bundleIdentifier: "com.davinci.app",
            teamIdentifier: "TESTTEAM",
            version: UpdateVersion("1.0.0")!,
            build: 1
        )
        let bundleURL = URL(fileURLWithPath: "/Applications/daVinci.app")

        let stableController = UpdateController(
            configuration: config,
            currentBundleURL: bundleURL,
            current: identity,
            channel: .stable,
            transport: StaticChannelTransport(feedData: feedData)
        )
        stableController.checkForUpdates()
        waitUntil { !stableController.isBusy }
        let expectedError = UpdateFeed.VerifyError.channelMismatch(
            expected: "stable",
            actual: "beta"
        ).description
        check(
            "settings general: stable controller rejects signed beta manifest",
            stableController.state == .failed(expectedError)
        )

        let betaController = UpdateController(
            configuration: config,
            currentBundleURL: bundleURL,
            current: identity,
            channel: .beta,
            transport: StaticChannelTransport(feedData: feedData)
        )
        betaController.checkForUpdates()
        waitUntil { !betaController.isBusy }
        if case let .available(manifest) = betaController.state {
            check(
                "settings general: beta controller accepts signed beta manifest",
                manifest.channel == "beta" && manifest.build == 200
            )
        } else {
            check("settings general: beta controller accepts signed beta manifest", false)
        }

        let suite = "davinci.tests.channel-busy.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suite) {
            defer { defaults.removePersistentDomain(forName: suite) }
            let delayedTransport = DelayedChannelTransport(feedData: feedData)
            var builtChannels: [UpdateChannel] = []
            let makeController: (UpdateChannel) -> UpdateController = { next in
                builtChannels.append(next)
                return UpdateController(
                    configuration: config,
                    currentBundleURL: bundleURL,
                    current: identity,
                    channel: next,
                    transport: delayedTransport
                )
            }
            let model = UpdateStatusModel(
                defaults: defaults,
                currentVersion: "1.0.0",
                channel: .stable,
                controller: makeController(.stable),
                controllerFactory: makeController
            )
            model.check()
            waitUntil { model.isBusy }
            model.setChannel(.beta)
            check(
                "settings general: channel change while busy stays queued until check finishes",
                model.isBusy && model.channel == .stable
            )
            waitUntil { !model.isBusy }
            check(
                "settings general: queued channel reconfigures controller on completion",
                model.channel == .beta
                    && model.state == .idle
                    && builtChannels == [.stable, .beta]
            )
        } else {
            check("settings general: channel change while busy stays queued until check finishes", false)
        }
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

private struct StaticChannelTransport: UpdateTransport {
    let feedData: Data

    func fetchFeed(from url: URL) async throws -> Data {
        feedData
    }

    func downloadArtifact(from url: URL, expectedSize: Int, into directory: URL) async throws -> URL {
        throw UpdateTransportError.badResponse
    }
}

private struct DelayedChannelTransport: UpdateTransport {
    let feedData: Data

    func fetchFeed(from url: URL) async throws -> Data {
        try await Task.sleep(for: .milliseconds(80))
        return feedData
    }

    func downloadArtifact(from url: URL, expectedSize: Int, into directory: URL) async throws -> URL {
        throw UpdateTransportError.badResponse
    }
}
