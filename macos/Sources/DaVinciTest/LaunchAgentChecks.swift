import DaVinciKit
import Foundation

@MainActor
enum LaunchAgentChecks {
    private static let bundleIdentifier = "com.example.davinci"

    static func run(_ check: (String, Bool) -> Void) {
        manifestChecks(check)
        bundleChecks(check)
        controllerChecks(check)
        uninstallChecks(check)
        recordChecks(check)
    }

    // MARK: - Fixtures

    private static var templateURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("LaunchAgents/agent.plist.in")
    }

    private static func renderedPlist(
        identifier: String = bundleIdentifier
    ) throws -> Data {
        let template = try String(contentsOf: templateURL, encoding: .utf8)
        return Data(template.replacingOccurrences(of: "@BUNDLE_ID@", with: identifier).utf8)
    }

    private static func temporaryBundle(
        identifier: String = bundleIdentifier,
        plist: Data? = nil
    ) throws -> (LaunchAgentBundle, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-agent-\(UUID().uuidString)", isDirectory: true)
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

        let bundle = try LaunchAgentBundle(
            bundleURL: app,
            bundleIdentifier: identifier
        )
        try FileManager.default.createDirectory(
            at: bundle.plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try (plist ?? renderedPlist(identifier: identifier)).write(to: bundle.plistURL)
        return (bundle, root)
    }

    private static func remove(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private static func fingerprint(path: String, inode: UInt64 = 1) -> LaunchAgentFingerprint {
        LaunchAgentFingerprint(
            path: path,
            device: 1,
            inode: inode,
            size: 1,
            modifiedSeconds: 1,
            modifiedNanoseconds: 1
        )
    }

    private static func record(
        for bundle: LaunchAgentBundle,
        fingerprint: LaunchAgentFingerprint? = nil
    ) -> LaunchAgentRecord {
        LaunchAgentRecord(
            bundlePath: bundle.bundleURL.path,
            fingerprint: fingerprint ?? (try! bundle.fingerprint())
        )
    }

    // MARK: - Manifest

    private static func manifestChecks(_ check: (String, Bool) -> Void) {
        do {
            let definition = try LaunchAgentDefinition.parse(
                renderedPlist(),
                bundleIdentifier: bundleIdentifier
            )
            check(
                "launch agent: template uses Interactive in the Aqua session",
                definition.processType == "Interactive"
                    && definition.sessionType == "Aqua"
            )
            check(
                "launch agent: template restarts only after failure",
                definition.runAtLoad
                    && definition.restartOnFailure
                    && definition.throttleInterval == 10
            )
            check(
                "launch agent: template is associated with its app",
                definition.label == "\(bundleIdentifier).agent"
                    && definition.bundleIdentifier == bundleIdentifier
            )
        } catch {
            check("launch agent: template parses", false)
        }

        func rejected(
            _ name: String,
            _ transform: (String) -> String,
            _ expected: LaunchAgentError
        ) -> Bool {
            guard let text = try? String(data: renderedPlist(), encoding: .utf8) else {
                return false
            }
            do {
                _ = try LaunchAgentDefinition.parse(
                    Data(transform(text).utf8),
                    bundleIdentifier: bundleIdentifier
                )
                return false
            } catch let error as LaunchAgentError {
                return error == expected
            } catch {
                return false
            }
        }

        check(
            "launch agent: a non-interactive job is rejected",
            rejected(
                "process type",
                { $0.replacingOccurrences(of: "<string>Interactive</string>", with: "<string>Background</string>") },
                .wrongManifestField(.processType)
            )
        )
        check(
            "launch agent: an always-restart job is rejected",
            rejected(
                "keep alive",
                {
                    $0.replacingOccurrences(
                        of: "\t<key>KeepAlive</key>\n\t<dict>\n\t\t<key>SuccessfulExit</key>\n\t\t<false/>\n\t</dict>",
                        with: "\t<key>KeepAlive</key>\n\t<true/>"
                    )
                },
                .wrongManifestField(.keepAlive)
            )
        )
        check(
            "launch agent: restarting after a clean exit is rejected",
            rejected(
                "successful exit",
                { $0.replacingOccurrences(of: "<key>SuccessfulExit</key>\n\t\t<false/>", with: "<key>SuccessfulExit</key>\n\t\t<true/>") },
                .wrongManifestField(.keepAlive)
            )
        )
        check(
            "launch agent: a missing RunAtLoad is rejected",
            rejected(
                "run at load",
                { $0.replacingOccurrences(of: "\t<key>RunAtLoad</key>\n\t<true/>\n", with: "") },
                .wrongManifestField(.runAtLoad)
            )
        )
        check(
            "launch agent: a plist cannot supply the shell environment",
            rejected(
                "environment",
                {
                    $0.replacingOccurrences(
                        of: "<key>ThrottleInterval</key>",
                        with: """
                        <key>EnvironmentVariables</key>
                        <dict>
                        \t<key>PATH</key>
                        \t<string>/usr/bin:/bin</string>
                        </dict>
                        <key>ThrottleInterval</key>
                        """
                    )
                },
                .forbiddenEnvironment
            )
        )
        check(
            "launch agent: an arbitrary plist environment is rejected",
            rejected(
                "arbitrary environment",
                {
                    $0.replacingOccurrences(
                        of: "<key>ThrottleInterval</key>",
                        with: """
                        <key>EnvironmentVariables</key>
                        <dict>
                        \t<key>APP_ONLY</key>
                        \t<string>value</string>
                        </dict>
                        <key>ThrottleInterval</key>
                        """
                    )
                },
                .forbiddenEnvironment
            )
        )
        check(
            "launch agent: malformed XML is rejected",
            rejected(
                "xml",
                { String($0.dropLast("</plist>".count)) },
                .malformedManifest
            )
        )
        check(
            "launch agent: an invalid bundle identifier is rejected",
            (try? LaunchAgentManifest(bundleIdentifier: "com..example")) == nil
                || (try? LaunchAgentManifest(bundleIdentifier: ".example")) == nil
        )
    }

    // MARK: - Bundle

    private static func bundleChecks(_ check: (String, Bool) -> Void) {
        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let definition = try bundle.loadDefinition()
            check(
                "launch agent: a valid bundle loads its packaged plist",
                definition.label == "\(bundleIdentifier).agent"
                    && bundle.plistURL.path.contains("/Contents/Library/LaunchAgents/")
            )
            check(
                "launch agent: a bundle fingerprints its daemon",
                (try bundle.fingerprint()).path == bundle.programURL.path
            )
        } catch {
            check("launch agent: a valid bundle loads its packaged plist", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            try FileManager.default.removeItem(at: bundle.plistURL)
            do {
                _ = try bundle.loadDefinition()
                check("launch agent: a missing plist is a hard error", false)
            } catch let error as LaunchAgentError {
                check("launch agent: a missing plist is a hard error", error == .missingManifest)
            }
        } catch {
            check("launch agent: a missing plist is a hard error", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            try FileManager.default.removeItem(at: bundle.programURL)
            do {
                _ = try bundle.loadDefinition()
                check("launch agent: a missing daemon is a hard error", false)
            } catch let error as LaunchAgentError {
                check("launch agent: a missing daemon is a hard error", error == .missingProgram)
            }
        } catch {
            check("launch agent: a missing daemon is a hard error", false)
        }

        do {
            _ = try LaunchAgentBundle(
                bundleURL: URL(fileURLWithPath: "/tmp/daVinci"),
                bundleIdentifier: bundleIdentifier
            )
            check("launch agent: a non-app path is rejected", false)
        } catch let error as LaunchAgentError {
            check(
                "launch agent: a non-app path is rejected",
                error == .invalidBundleIdentifier
            )
        } catch {
            check("launch agent: a non-app path is rejected", false)
        }
    }

    // MARK: - Controller

    private static func controllerChecks(_ check: (String, Bool) -> Void) {
        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.notRegistered)
            let storage = MemoryLaunchAgentRecordStorage()
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )

            check(
                "launch agent: a first launch registers",
                controller.ensureRegistered() == .registered
                    && service.calls == ["register"]
            )
            check(
                "launch agent: registration is recorded",
                (try? LaunchAgentRecordStore(storage: storage).load())??.bundlePath
                    == bundle.bundleURL.path
            )
        } catch {
            check("launch agent: a first launch registers", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.enabled)
            let storage = MemoryLaunchAgentRecordStorage()
            try LaunchAgentRecordStore(storage: storage).save(record(for: bundle))
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: an unchanged registered app is left alone",
                controller.ensureRegistered() == .registered && service.calls.isEmpty
            )
        } catch {
            check("launch agent: an unchanged registered app is left alone", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.enabled)
            let storage = MemoryLaunchAgentRecordStorage()
            let oldPath = root.appendingPathComponent("Old.app").path
            let old = LaunchAgentRecord(
                bundlePath: oldPath,
                fingerprint: fingerprint(path: oldPath)
            )
            try LaunchAgentRecordStore(storage: storage).save(old)
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: moving the app re-registers the new path",
                controller.ensureRegistered() == .registered
                    && service.calls == ["unregister", "register"]
            )
            check(
                "launch agent: the moved app records its new path",
                (try? LaunchAgentRecordStore(storage: storage).load())??.bundlePath
                    == bundle.bundleURL.path
            )
        } catch {
            check("launch agent: moving the app re-registers the new path", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.enabled)
            let storage = MemoryLaunchAgentRecordStorage()
            let oldPath = root.appendingPathComponent("Gone.app").path
            try LaunchAgentRecordStore(storage: storage).save(
                LaunchAgentRecord(bundlePath: oldPath, fingerprint: fingerprint(path: oldPath))
            )
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: a deleted app bundle is replaced",
                controller.ensureRegistered() == .registered
                    && service.calls == ["unregister", "register"]
            )
        } catch {
            check("launch agent: a deleted app bundle is replaced", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.enabled)
            let storage = MemoryLaunchAgentRecordStorage()
            let current = try bundle.fingerprint()
            let old = LaunchAgentFingerprint(
                path: current.path,
                device: current.device,
                inode: current.inode + 1,
                size: current.size,
                modifiedSeconds: current.modifiedSeconds,
                modifiedNanoseconds: current.modifiedNanoseconds
            )
            try LaunchAgentRecordStore(storage: storage).save(
                LaunchAgentRecord(bundlePath: bundle.bundleURL.path, fingerprint: old)
            )
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: replacing the daemon in place re-registers",
                controller.ensureRegistered() == .registered
                    && service.calls == ["unregister", "register"]
            )
        } catch {
            check("launch agent: replacing the daemon in place re-registers", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.notFound)
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: MemoryLaunchAgentRecordStorage())
            )
            check(
                "launch agent: a login restores a missing registration",
                controller.ensureRegistered() == .registered
                    && service.calls == ["register"]
            )
        } catch {
            check("launch agent: a login restores a missing registration", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.requiresApproval)
            let storage = MemoryLaunchAgentRecordStorage()
            try LaunchAgentRecordStore(storage: storage).save(record(for: bundle))
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: approval is reported without a second registration",
                controller.ensureRegistered() == .requiresApproval
                    && service.calls.isEmpty
            )
        } catch {
            check("launch agent: approval is reported without a second registration", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.unknown)
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: MemoryLaunchAgentRecordStorage())
            )
            check(
                "launch agent: an unavailable service is reported",
                controller.ensureRegistered() == .failed(.serviceUnavailable)
                    && service.calls.isEmpty
            )
        } catch {
            check("launch agent: an unavailable service is reported", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.enabled)
            service.unregisterFails = true
            let storage = MemoryLaunchAgentRecordStorage()
            let oldPath = root.appendingPathComponent("Old.app").path
            try LaunchAgentRecordStore(storage: storage).save(
                LaunchAgentRecord(bundlePath: oldPath, fingerprint: fingerprint(path: oldPath))
            )
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: a failed unregister stops the repair",
                controller.ensureRegistered() == .failed(.unregistrationFailed)
                    && service.calls == ["unregister"]
            )
        } catch {
            check("launch agent: a failed unregister stops the repair", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.notRegistered)
            service.registerFails = true
            let storage = MemoryLaunchAgentRecordStorage()
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: a failed register is reported and not recorded",
                controller.ensureRegistered() == .failed(.registrationFailed)
                    && ((try? LaunchAgentRecordStore(storage: storage).load()) ?? nil) == nil
            )
        } catch {
            check("launch agent: a failed register is reported and not recorded", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            try FileManager.default.removeItem(at: bundle.plistURL)
            let service = ScriptedLaunchAgentService(.notRegistered)
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: MemoryLaunchAgentRecordStorage())
            )
            check(
                "launch agent: an invalid bundle never reaches launchd",
                controller.ensureRegistered() == .failed(.missingManifest)
                    && service.calls.isEmpty
            )
        } catch {
            check("launch agent: an invalid bundle never reaches launchd", false)
        }
    }

    // MARK: - Uninstall

    private static func uninstallChecks(_ check: (String, Bool) -> Void) {
        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.enabled)
            let storage = MemoryLaunchAgentRecordStorage()
            try LaunchAgentRecordStore(storage: storage).save(record(for: bundle))
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: uninstall removes an enabled item",
                controller.uninstall() == .disabled
                    && service.calls == ["unregister"]
                    && ((try? LaunchAgentRecordStore(storage: storage).load()) ?? nil) == nil
            )
        } catch {
            check("launch agent: uninstall removes an enabled item", false)
        }

        do {
            let (bundle, root) = try temporaryBundle()
            defer { remove(root) }
            let service = ScriptedLaunchAgentService(.notRegistered)
            let storage = MemoryLaunchAgentRecordStorage()
            try LaunchAgentRecordStore(storage: storage).save(record(for: bundle))
            let controller = LaunchAgentController(
                bundle: bundle,
                service: service,
                records: LaunchAgentRecordStore(storage: storage)
            )
            check(
                "launch agent: uninstall clears an absent registration",
                controller.uninstall() == .disabled
                    && service.calls.isEmpty
                    && ((try? LaunchAgentRecordStore(storage: storage).load()) ?? nil) == nil
            )
        } catch {
            check("launch agent: uninstall clears an absent registration", false)
        }
    }

    // MARK: - Records

    private static func recordChecks(_ check: (String, Bool) -> Void) {
        let storage = MemoryLaunchAgentRecordStorage()
        let store = LaunchAgentRecordStore(storage: storage)

        storage.data = Data("not json".utf8)
        check(
            "launch agent: a corrupt record is ignored",
            ((try? store.load()) ?? nil) == nil
        )

        storage.data = Data(repeating: 0x20, count: LaunchAgentRecordStore.maxBytes + 1)
        check(
            "launch agent: an oversized record is ignored",
            ((try? store.load()) ?? nil) == nil
        )

        let fp = fingerprint(path: "/tmp/daVinci.app/Contents/MacOS/davincid")
        do {
            try store.save(LaunchAgentRecord(bundlePath: "/tmp/daVinci.app", fingerprint: fp))
            let loaded = try store.load()
            check(
                "launch agent: a record round-trips",
                loaded?.bundlePath == "/tmp/daVinci.app" && loaded?.fingerprint == fp
            )
        } catch {
            check("launch agent: a record round-trips", false)
        }
    }
}

private final class ScriptedLaunchAgentService: LaunchAgentService, @unchecked Sendable {
    private let initial: LaunchAgentServiceStatus
    private(set) var calls: [String] = []
    var registerFails = false
    var unregisterFails = false

    init(_ initial: LaunchAgentServiceStatus) {
        self.initial = initial
    }

    private var current: LaunchAgentServiceStatus?

    func status() -> LaunchAgentServiceStatus {
        current ?? initial
    }

    func register() throws {
        calls.append("register")
        if registerFails { throw NSError(domain: "test", code: 1) }
        current = .enabled
    }

    func unregister() throws {
        calls.append("unregister")
        if unregisterFails { throw NSError(domain: "test", code: 1) }
        current = .notRegistered
    }
}

private final class MemoryLaunchAgentRecordStorage: LaunchAgentRecordStorage, @unchecked Sendable {
    var data: Data?

    func read() throws -> Data? { data }

    func write(_ data: Data) throws { self.data = data }

    func remove() throws { data = nil }
}
