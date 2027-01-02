import AppKit
import CryptoKit
@testable import DaVinciKit
import Foundation

@MainActor
enum UpdatesChecks {
    static func run(_ check: (String, Bool) -> Void) async {
        versionChecks(check)
        menuChecks(check)
        await sharedUpdateChecks(check)
        feedChecks(check)
        configurationChecks(check)
        artifactChecks(check)
        bundleChecks(check)
        installerChecks(check)
    }

    // MARK: - Versions

    private static func versionChecks(_ check: (String, Bool) -> Void) {
        check(
            "updates: versions order numerically, not as text",
            UpdateVersion("1.10.0")! > UpdateVersion("1.9.9")!
        )
        check(
            "updates: a prerelease sorts before its release",
            UpdateVersion("2.0.0-beta.2")! < UpdateVersion("2.0.0")!
        )
        check(
            "updates: prerelease identifiers follow SemVer",
            UpdateVersion("1.0.0-alpha")! < UpdateVersion("1.0.0-alpha.1")!
                && UpdateVersion("1.0.0-alpha.1")! < UpdateVersion("1.0.0-alpha.beta")!
        )
        check("updates: leading zero components are rejected", UpdateVersion("1.02.3") == nil)
        check("updates: incomplete versions are rejected", UpdateVersion("1.2") == nil)
        check(
            "updates: oversized versions are rejected",
            UpdateVersion(String(repeating: "1", count: 80)) == nil
        )
        check(
            "updates: wide numeric prerelease identifiers order by width",
            UpdateVersion("1.0.0-99999999999999999999")! > UpdateVersion("1.0.0-2")!
                && UpdateVersion("1.0.0-100000000000000000000")!
                    > UpdateVersion("1.0.0-99999999999999999999")!
        )
    }

    // MARK: - Menu

    private static func menuChecks(_ check: (String, Bool) -> Void) {
        let appMenu = MainMenuBuilder.make(appName: "daVinci").item(at: 0)?.submenu
        let item = appMenu?.items.first { $0.title == "Check for Updates…" }
        check(
            "updates: the app menu offers a user-started update check",
            item?.action == #selector(UpdateMenuController.checkForUpdates(_:))
                && item?.target === UpdateMenuController.shared
        )
    }

    private static func sharedUpdateChecks(_ check: (String, Bool) -> Void) async {
        let suite = "davinci.tests.shared-update.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite),
              let fixture = try? installerFixture()
        else {
            check("updates: shared check fixture", false)
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: fixture.root)
        }

        let key = Curve25519.Signing.PrivateKey()
        let sha = String(repeating: "a", count: 64)
        guard let current = try? signed(payload(sha: sha, version: "1.0.0", build: 1), key: key),
              let newer = try? signed(payload(sha: sha, version: "1.1.0", build: 2), key: key),
              let feedURL = URL(string: "https://example.com/feed.json")
        else {
            check("updates: shared check signed feeds", false)
            return
        }
        let transport = SharedCheckTransport(feeds: [current, newer])
        let controller = UpdateController(
            configuration: UpdateConfiguration(feedURL: feedURL, publicKey: key.publicKey.rawRepresentation),
            currentBundleURL: fixture.current,
            current: fixture.identity,
            transport: transport
        )
        let model = UpdateStatusModel(defaults: defaults, currentVersion: "1.0.0", controller: controller)
        var menuResults: [UpdateController.State] = []
        let menu = UpdateMenuController(model: model) { menuResults.append($0) }
        let item = NSMenuItem()

        menu.checkForUpdates(nil)
        check("updates: menu check is visible in General immediately", model.state == .checking)
        check("updates: menu and General share the busy gate",
              !menu.validateMenuItem(item) && !model.canUseAction)
        model.check()
        await waitForSharedCheck(model)
        let firstDate = model.lastCheckedAt
        let firstCount = await transport.fetchCount
        check("updates: menu completion updates General and persists the date",
              model.state == .upToDate && firstDate != nil
                  && defaults.object(forKey: UpdateStatusModel.lastCheckedKey) as? Date == firstDate)
        check("updates: a busy check does not start another fetch",
              firstCount == 1 && menuResults == [.upToDate])

        model.check()
        menu.checkForUpdates(nil)
        await waitForSharedCheck(model)
        let secondDate = model.lastCheckedAt
        let secondCount = await transport.fetchCount
        if case let .available(manifest) = model.state {
            check("updates: General check updates the shared release state", manifest.build == 2)
        } else {
            check("updates: General check updates the shared release state", false)
        }
        check("updates: General completion persists its date without a menu alert",
              secondDate != nil && (secondDate ?? .distantPast) >= (firstDate ?? .distantFuture)
                  && defaults.object(forKey: UpdateStatusModel.lastCheckedKey) as? Date == secondDate
                  && secondCount == 2 && menuResults == [.upToDate])
        model.install()
        await waitForSharedCheck(model)
        check("updates: install failure does not rewrite the last check date",
              model.lastCheckedAt == secondDate && menuResults == [.upToDate])
    }

    private static func waitForSharedCheck(_ model: UpdateStatusModel) async {
        for _ in 0..<200 {
            if !model.isBusy { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Feed

    private static func feedChecks(_ check: (String, Bool) -> Void) {
        let key = Curve25519.Signing.PrivateKey()
        let other = Curve25519.Signing.PrivateKey()
        let sha = String(repeating: "a", count: 64)
        let payload = self.payload(sha: sha, version: "1.2.0", build: 4)
        guard let feed = try? signed(payload, key: key) else {
            check("updates: a signed feed encodes", false)
            return
        }

        do {
            let manifest = try UpdateFeed.verify(
                feed,
                publicKey: key.publicKey.rawRepresentation
            )
            check(
                "updates: a signed feed verifies and decodes",
                manifest.bundleIdentifier == "com.davinci.app"
                    && manifest.channel == "stable"
                    && manifest.version == UpdateVersion("1.2.0")
                    && manifest.build == 4
                    && manifest.artifact.url.absoluteString == "https://example.com/daVinci.zip"
                    && manifest.artifact.sha256 == sha
                    && manifest.artifact.size == 1234
                    && manifest.notes == "A release."
            )
        } catch {
            check("updates: a signed feed verifies and decodes", false)
        }

        check(
            "updates: a signature from another key is rejected",
            throwsError(
                { try UpdateFeed.verify(feed, publicKey: other.publicKey.rawRepresentation) },
                UpdateFeed.VerifyError.signatureMismatch
            )
        )
        check(
            "updates: a public key of the wrong length is rejected",
            throwsError(
                { try UpdateFeed.verify(feed, publicKey: Data(repeating: 0, count: 31)) },
                UpdateFeed.VerifyError.invalidPublicKey
            )
        )
        check(
            "updates: an oversized envelope is rejected before parsing",
            throwsError(
                { try UpdateFeed.verify(Data(repeating: 0x20, count: 300_000), publicKey: key.publicKey.rawRepresentation) },
                UpdateFeed.VerifyError.envelopeTooLarge
            )
        )

        if var envelope = try? JSONSerialization.jsonObject(with: feed) as? [String: Any],
           let encoded = envelope["payload"] as? String,
           var payloadData = Data(base64Encoded: encoded)
        {
            payloadData.append(0x20)
            envelope["payload"] = payloadData.base64EncodedString()
            if let tampered = try? JSONSerialization.data(withJSONObject: envelope) {
                check(
                    "updates: a tampered payload is rejected",
                    throwsError(
                        { try UpdateFeed.verify(tampered, publicKey: key.publicKey.rawRepresentation) },
                        UpdateFeed.VerifyError.signatureMismatch
                    )
                )
            } else {
                check("updates: a tampered payload is rejected", false)
            }
        } else {
            check("updates: a tampered payload is rejected", false)
        }

        if var envelope = try? JSONSerialization.jsonObject(with: feed) as? [String: Any] {
            envelope["signature"] = Data([1, 2, 3]).base64EncodedString()
            if let shortSignature = try? JSONSerialization.data(withJSONObject: envelope) {
                check(
                    "updates: a short signature is rejected",
                    throwsError(
                        { try UpdateFeed.verify(shortSignature, publicKey: key.publicKey.rawRepresentation) },
                        UpdateFeed.VerifyError.malformedSignature
                    )
                )
            } else {
                check("updates: a short signature is rejected", false)
            }
        } else {
            check("updates: a short signature is rejected", false)
        }

        let insecure = self.payload(
            sha: sha,
            version: "1.2.0",
            build: 4,
            url: "http://example.com/daVinci.zip"
        )
        if let insecureFeed = try? signed(insecure, key: key) {
            check(
                "updates: a non-https artifact URL is rejected",
                throwsError(
                    { try UpdateFeed.verify(insecureFeed, publicKey: key.publicKey.rawRepresentation) },
                    UpdateFeed.VerifyError.unsupportedURL
                )
            )
        } else {
            check("updates: a non-https artifact URL is rejected", false)
        }

        var unknown = payload
        unknown["extra"] = true
        if let unknownFeed = try? signed(unknown, key: key) {
            check(
                "updates: an unknown signed field is rejected",
                throwsError(
                    { try UpdateFeed.verify(unknownFeed, publicKey: key.publicKey.rawRepresentation) },
                    UpdateFeed.VerifyError.unknownField("extra")
                )
            )
        } else {
            check("updates: an unknown signed field is rejected", false)
        }

        let manifest = try? UpdateFeed.verify(feed, publicKey: key.publicKey.rawRepresentation)
        check(
            "updates: a newer manifest is selected and a downgrade is not",
            manifest?.isNewer(thanVersion: UpdateVersion("1.1.0")!, build: 9) == true
                && manifest?.isNewer(thanVersion: UpdateVersion("1.2.0")!, build: 4) == false
                && manifest?.isNewer(thanVersion: UpdateVersion("1.2.0")!, build: 5) == false
                && manifest?.isNewer(thanVersion: UpdateVersion("1.3.0")!, build: 1) == false
        )
    }

    // MARK: - Configuration

    private static func configurationChecks(_ check: (String, Bool) -> Void) {
        let key = Curve25519.Signing.PrivateKey()
        let environment = [
            UpdateConfiguration.feedEnvironment: "https://example.com/feed.json",
            UpdateConfiguration.publicKeyEnvironment: key.publicKey.rawRepresentation
                .base64EncodedString(),
        ]
        check(
            "updates: a feed URL and key enable updates",
            UpdateConfiguration.current(bundle: .main, environment: environment) != nil
        )
        check(
            "updates: a missing key leaves updates disabled",
            UpdateConfiguration.current(
                bundle: .main,
                environment: [UpdateConfiguration.feedEnvironment: "https://example.com/feed.json"]
            ) == nil
        )
        check(
            "updates: a plain-http feed is refused",
            UpdateConfiguration.current(
                bundle: .main,
                environment: [
                    UpdateConfiguration.feedEnvironment: "http://example.com/feed.json",
                    UpdateConfiguration.publicKeyEnvironment: key.publicKey.rawRepresentation
                        .base64EncodedString(),
                ]
            ) == nil
        )
    }

    // MARK: - Artifact

    private static func artifactChecks(_ check: (String, Bool) -> Void) {
        guard let root = try? temporaryDirectory() else {
            check("updates: a temporary directory is available", false)
            return
        }
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = root.appendingPathComponent("update.zip")
        let bytes = Data("hello update".utf8)
        guard (try? bytes.write(to: archive)) != nil,
              let sha = try? UpdateArtifact.sha256(fileAt: archive)
        else {
            check("updates: an archive can be hashed", false)
            return
        }

        let manifest = try? makeManifest(
            version: "1.1.0",
            build: 2,
            size: bytes.count,
            sha: sha
        )
        check(
            "updates: the artifact digest and size match",
            manifest != nil && (try? UpdateArtifact.verify(fileAt: archive, matches: manifest!)) != nil
        )
        let wrongDigest = try? makeManifest(
            version: "1.1.0",
            build: 2,
            size: bytes.count,
            sha: String(repeating: "b", count: 64)
        )
        check(
            "updates: a wrong artifact digest is rejected",
            throwsError(
                { try UpdateArtifact.verify(fileAt: archive, matches: wrongDigest!) },
                UpdateArtifact.VerifyError.wrongDigest
            )
        )
        let wrongSize = try? makeManifest(
            version: "1.1.0",
            build: 2,
            size: bytes.count + 1,
            sha: sha
        )
        check(
            "updates: a wrong artifact size is rejected",
            throwsError(
                { try UpdateArtifact.verify(fileAt: archive, matches: wrongSize!) },
                UpdateArtifact.VerifyError.wrongSize
            )
        )
    }

    // MARK: - Bundles

    private static func bundleChecks(_ check: (String, Bool) -> Void) {
        guard let root = try? temporaryDirectory() else {
            check("updates: a temporary directory is available", false)
            return
        }
        defer { try? FileManager.default.removeItem(at: root) }

        let app = root.appendingPathComponent("daVinci.app")
        guard (try? makeApp(at: app, identifier: "com.davinci.app", version: "1.0.0", build: 1)) != nil,
              let identity = try? UpdateBundleIdentity.read(from: app)
        else {
            check("updates: an app bundle reports its identity", false)
            return
        }
        check(
            "updates: an app bundle reports its identity",
            identity.bundleIdentifier == "com.davinci.app"
                && identity.version == UpdateVersion("1.0.0")
                && identity.build == 1
                && identity.executableName == "daVinci"
        )

        let missing = root.appendingPathComponent("Missing.app")
        check(
            "updates: a directory without Info.plist is not an app bundle",
            throwsError(
                { try UpdateBundleIdentity.read(from: missing) },
                UpdateBundleError.missingInfo
            )
        )
    }

    // MARK: - Installer

    private static func installerChecks(_ check: (String, Bool) -> Void) {
        installerSuccessChecks(check)
        installerFailureChecks(check)
        installerSurvivesRunningBuild(check)
    }

    private static func installerSuccessChecks(_ check: (String, Bool) -> Void) {
        guard let fixture = try? installerFixture() else {
            check("updates: installer fixture is available", false)
            return
        }
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        do {
            let installed = try fixture.installer.install(
                archiveAt: fixture.archive,
                manifest: fixture.manifest,
                currentBundleURL: fixture.current,
                current: fixture.identity
            )
            let identity = try UpdateBundleIdentity.read(from: installed)
            check(
                "updates: the installer atomically replaces the app bundle",
                identity.version == UpdateVersion("1.1.0")
                    && identity.build == 2
            )
            check(
                "updates: the previous bundle is removed after a successful install",
                (try? FileManager.default.contentsOfDirectory(
                    atPath: fixture.current.deletingLastPathComponent().path
                ))?.allSatisfy { !$0.hasPrefix(".daVinci-previous-") } == true
            )
        } catch {
            check("updates: the installer atomically replaces the app bundle", false)
            check("updates: the previous bundle is removed after a successful install", false)
        }
    }

    private static func installerFailureChecks(_ check: (String, Bool) -> Void) {
        guard let fixture = try? installerFixture() else {
            check("updates: installer fixture is available", false)
            return
        }
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let wrongIdentifier = try? makeManifest(
            identifier: "com.example.other",
            version: "1.1.0",
            build: 2,
            size: fixture.archiveSize,
            sha: fixture.archiveSHA
        )
        check(
            "updates: an update for another app is rejected",
            throwsError(
                {
                    try fixture.installer.install(
                        archiveAt: fixture.archive,
                        manifest: wrongIdentifier!,
                        currentBundleURL: fixture.current,
                        current: fixture.identity
                    )
                },
                UpdateInstallError.wrongBundleIdentifier
            )
        )

        let sameVersion = try? makeManifest(
            version: "1.0.0",
            build: 1,
            size: fixture.archiveSize,
            sha: fixture.archiveSHA
        )
        check(
            "updates: a downgrade is rejected",
            throwsError(
                {
                    try fixture.installer.install(
                        archiveAt: fixture.archive,
                        manifest: sameVersion!,
                        currentBundleURL: fixture.current,
                        current: fixture.identity
                    )
                },
                UpdateInstallError.notNewer
            )
        )

        let rejecting = UpdateInstaller(
            extractor: fixture.extractor,
            signature: RejectingSignatureChecker()
        )
        check(
            "updates: a rejected code signature leaves the app alone",
            throwsError(
                {
                    try rejecting.install(
                        archiveAt: fixture.archive,
                        manifest: fixture.manifest,
                        currentBundleURL: fixture.current,
                        current: fixture.identity
                    )
                },
                UpdateBundleError.signatureInvalid
            )
        )
        check(
            "updates: a failed install keeps the current version",
            (try? UpdateBundleIdentity.read(from: fixture.current))?.version
                == UpdateVersion("1.0.0")
        )

        let unsigned = UpdateInstaller(
            extractor: fixture.extractor,
            signature: UnsignedSignatureChecker()
        )
        check(
            "updates: an unsigned current app cannot update itself",
            throwsError(
                {
                    try unsigned.install(
                        archiveAt: fixture.archive,
                        manifest: fixture.manifest,
                        currentBundleURL: fixture.current,
                        current: fixture.identity
                    )
                },
                UpdateInstallError.currentUnsigned
            )
        )

        let escapingSource = fixture.root.appendingPathComponent("escaping-source/daVinci.app")
        let escaping: Void? = try? makeApp(
            at: escapingSource,
            identifier: "com.davinci.app",
            version: "1.1.0",
            build: 2
        ) { bundle in
            let resources = bundle.appendingPathComponent("Contents/Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: resources.appendingPathComponent("escape"),
                withDestinationURL: URL(fileURLWithPath: "/etc/passwd")
            )
        }
        let escapingInstaller = UpdateInstaller(
            extractor: StaticExtractor(source: escapingSource),
            signature: AcceptingSignatureChecker()
        )
        check(
            "updates: an extracted symlink that escapes the bundle is rejected",
            escaping != nil
                && throwsError(
                    {
                        try escapingInstaller.install(
                            archiveAt: fixture.archive,
                            manifest: fixture.manifest,
                            currentBundleURL: fixture.current,
                            current: fixture.identity
                        )
                    },
                    UpdateInstallError.symlinkEscapesBundle
                )
        )

        let externalApp = fixture.root.appendingPathComponent("external/daVinci.app")
        let external: Void? = try? makeApp(
            at: externalApp,
            identifier: "com.davinci.app",
            version: "1.1.0",
            build: 2
        )
        let symlinkInstaller = UpdateInstaller(
            extractor: SymlinkExtractor(destination: externalApp),
            signature: AcceptingSignatureChecker()
        )
        check(
            "updates: an extracted app that is only a symlink is rejected",
            external != nil
                && throwsError(
                    {
                        try symlinkInstaller.install(
                            archiveAt: fixture.archive,
                            manifest: fixture.manifest,
                            currentBundleURL: fixture.current,
                            current: fixture.identity
                        )
                    },
                    UpdateInstallError.symlinkEscapesBundle
                )
        )

        let failingExtractor = UpdateInstaller(
            extractor: FailingExtractor(),
            signature: AcceptingSignatureChecker()
        )
        check(
            "updates: a failed extraction leaves the app alone",
            throwsError(
                {
                    try failingExtractor.install(
                        archiveAt: fixture.archive,
                        manifest: fixture.manifest,
                        currentBundleURL: fixture.current,
                        current: fixture.identity
                    )
                },
                UpdateInstallError.extractionFailed
            )
        )
    }

    private static func installerSurvivesRunningBuild(_ check: (String, Bool) -> Void) {
        guard let fixture = try? installerFixture() else {
            check("updates: installer fixture is available", false)
            return
        }
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let marker = fixture.root.appendingPathComponent("build-output")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            #"while true; do printf x >> "$1"; sleep 0.02; done"#,
            "build",
            marker.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            check("updates: a running build can be started", false)
            return
        }
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        guard waitForOutput(at: marker) else {
            check("updates: a running build can be started", false)
            return
        }
        let before = (try? Data(contentsOf: marker).count) ?? 0

        do {
            try fixture.installer.install(
                archiveAt: fixture.archive,
                manifest: fixture.manifest,
                currentBundleURL: fixture.current,
                current: fixture.identity
            )
        } catch {
            check("updates: updating mid-build leaves the build running", false)
            return
        }

        Thread.sleep(forTimeInterval: 0.15)
        let after = (try? Data(contentsOf: marker).count) ?? 0
        check(
            "updates: updating mid-build leaves the build running",
            process.isRunning && after > before
        )
    }

    // MARK: - Fixtures

    private struct Fixture {
        let root: URL
        let current: URL
        let archive: URL
        let archiveSHA: String
        let archiveSize: Int
        let manifest: UpdateFeed.Manifest
        let identity: UpdateBundleIdentity
        let extractor: StaticExtractor
        let installer: UpdateInstaller
    }

    private static func installerFixture() throws -> Fixture {
        let root = try temporaryDirectory()
        let current = root.appendingPathComponent("Applications/daVinci.app")
        let source = root.appendingPathComponent("source/daVinci.app")
        try makeApp(at: current, identifier: "com.davinci.app", version: "1.0.0", build: 1)
        try makeApp(at: source, identifier: "com.davinci.app", version: "1.1.0", build: 2)

        let archive = root.appendingPathComponent("daVinci.zip")
        let archiveBytes = Data("signed archive".utf8)
        try archiveBytes.write(to: archive)
        let sha = try UpdateArtifact.sha256(fileAt: archive)
        let manifest = try makeManifest(
            version: "1.1.0",
            build: 2,
            size: archiveBytes.count,
            sha: sha
        )
        let identity = try UpdateBundleIdentity.read(from: current)
        let extractor = StaticExtractor(source: source)
        return Fixture(
            root: root,
            current: current,
            archive: archive,
            archiveSHA: sha,
            archiveSize: archiveBytes.count,
            manifest: manifest,
            identity: identity,
            extractor: extractor,
            installer: UpdateInstaller(
                extractor: extractor,
                signature: AcceptingSignatureChecker()
            )
        )
    }

    private static func makeManifest(
        identifier: String = "com.davinci.app",
        version: String,
        build: Int,
        size: Int,
        sha: String
    ) throws -> UpdateFeed.Manifest {
        UpdateFeed.Manifest(
            bundleIdentifier: identifier,
            channel: "stable",
            version: UpdateVersion(version)!,
            build: build,
            artifact: UpdateFeed.Artifact(
                url: URL(string: "https://example.com/daVinci.zip")!,
                sha256: sha,
                size: size
            ),
            notes: "A release."
        )
    }

    private static func payload(
        sha: String,
        version: String,
        build: Int,
        url: String = "https://example.com/daVinci.zip"
    ) -> [String: Any] {
        [
            "bundle": "com.davinci.app",
            "channel": "stable",
            "version": version,
            "build": build,
            "artifact": [
                "url": url,
                "sha256": sha,
                "size": 1234,
            ],
            "notes": "A release.",
        ]
    }

    private static func signed(
        _ payload: [String: Any],
        key: Curve25519.Signing.PrivateKey
    ) throws -> Data {
        let payloadData = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys]
        )
        let signature = try key.signature(for: payloadData)
        let envelope: [String: Any] = [
            "format": 1,
            "payload": payloadData.base64EncodedString(),
            "signature": signature.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    private static func makeApp(
        at bundleURL: URL,
        identifier: String,
        version: String,
        build: Int,
        extra: ((URL) throws -> Void)? = nil
    ) throws {
        let fileManager = FileManager.default
        let contents = bundleURL.appendingPathComponent("Contents")
        try fileManager.createDirectory(
            at: contents.appendingPathComponent("MacOS"),
            withIntermediateDirectories: true
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": String(build),
            "CFBundleExecutable": "daVinci",
            "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try Data("executable".utf8).write(
            to: contents.appendingPathComponent("MacOS/daVinci")
        )
        try extra?(bundleURL)
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-updates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func waitForOutput(at url: URL) -> Bool {
        for _ in 0..<100 {
            if let size = try? Data(contentsOf: url).count, size > 0 { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return false
    }

    private static func throwsError<T, E: Error & Equatable>(
        _ body: () throws -> T,
        _ expected: E
    ) -> Bool {
        do {
            _ = try body()
            return false
        } catch let error as E {
            return error == expected
        } catch {
            return false
        }
    }
}

private actor SharedCheckTransport: UpdateTransport {
    private var feeds: [Data]
    private(set) var fetchCount = 0

    init(feeds: [Data]) {
        self.feeds = feeds
    }

    func fetchFeed(from url: URL) async throws -> Data {
        fetchCount += 1
        guard !feeds.isEmpty else { throw UpdateTransportError.badResponse }
        return feeds.removeFirst()
    }

    func downloadArtifact(from url: URL, expectedSize: Int, into directory: URL) async throws -> URL {
        throw UpdateTransportError.badResponse
    }
}

private struct StaticExtractor: UpdateArchiveExtracting {
    let source: URL

    func extract(archive: URL, into directory: URL) throws {
        try FileManager.default.copyItem(
            at: source,
            to: directory.appendingPathComponent(source.lastPathComponent)
        )
    }
}

private struct AcceptingSignatureChecker: UpdateCodeSignatureChecking {
    func teamIdentifier(of bundleAt: URL) throws -> String? { "TESTTEAM" }
    func verify(
        bundleAt: URL,
        expectedIdentifier: String,
        expectedTeamIdentifier: String
    ) throws {}
}

private struct RejectingSignatureChecker: UpdateCodeSignatureChecking {
    func teamIdentifier(of bundleAt: URL) throws -> String? { "TESTTEAM" }
    func verify(
        bundleAt: URL,
        expectedIdentifier: String,
        expectedTeamIdentifier: String
    ) throws {
        throw UpdateBundleError.signatureInvalid
    }
}

private struct UnsignedSignatureChecker: UpdateCodeSignatureChecking {
    func teamIdentifier(of bundleAt: URL) throws -> String? { nil }
    func verify(
        bundleAt: URL,
        expectedIdentifier: String,
        expectedTeamIdentifier: String
    ) throws {}
}

private struct FailingExtractor: UpdateArchiveExtracting {
    func extract(archive: URL, into directory: URL) throws {
        throw UpdateInstallError.extractionFailed
    }
}

private struct SymlinkExtractor: UpdateArchiveExtracting {
    let destination: URL

    func extract(archive: URL, into directory: URL) throws {
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("daVinci.app"),
            withDestinationURL: destination
        )
    }
}
