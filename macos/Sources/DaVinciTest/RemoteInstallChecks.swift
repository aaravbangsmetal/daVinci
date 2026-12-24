import DaVinciKit
import Foundation

@MainActor
enum RemoteInstallChecks {
    private static let cpuArm64: Int32 = 0x0100_000c
    private static let cpuX86_64: Int32 = 0x0100_0007

    static func run(_ check: (String, Bool) -> Void) {
        targetChecks(check)
        versionChecks(check)
        artifactChecks(check)
        prepareChecks(check)
        consentChecks(check)
        failureChecks(check)
        uninstallChecks(check)
        transportChecks(check)
        linuxChecks(check)
    }

    // MARK: - Fixtures

    private final class FakeTransport: RemoteInstallTransport, @unchecked Sendable {
        private(set) var commands: [RemoteInstallCommand] = []
        var handler: (RemoteInstallCommand) throws -> RemoteInstallCommandResult

        init(handler: @escaping (RemoteInstallCommand) throws -> RemoteInstallCommandResult) {
            self.handler = handler
        }

        func execute(_ command: RemoteInstallCommand) throws -> RemoteInstallCommandResult {
            commands.append(command)
            return try handler(command)
        }
    }

    private struct FakeSigning: RemoteDaemonSignatureChecking {
        var failure: RemoteInstallError?
        func verifySignature(at url: URL) throws {
            if let failure { throw failure }
        }
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-remote-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func writeArtifact(
        _ data: Data,
        in directory: URL
    ) throws -> URL {
        let url = directory.appendingPathComponent("davincid")
        try data.write(to: url)
        return url
    }

    private static func appendBig(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    private static func appendLittle(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }

    private static func appendBig64(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }

    private static func fat(
        _ architectures: [Int32],
        wide: Bool = false,
        magic: UInt32 = 0xcafe_babe
    ) -> Data {
        var data = Data()
        appendBig(magic, to: &data)
        appendBig(UInt32(architectures.count), to: &data)
        let entry = wide ? 32 : 20
        let firstOffset = 8 + architectures.count * entry
        for (index, cpu) in architectures.enumerated() {
            appendBig(UInt32(bitPattern: cpu), to: &data)
            appendBig(0, to: &data)
            if wide {
                appendBig64(UInt64(firstOffset + index * 64), to: &data)
                appendBig64(64, to: &data)
            } else {
                appendBig(UInt32(firstOffset + index * 64), to: &data)
                appendBig(64, to: &data)
            }
            appendBig(0, to: &data)
            if wide { appendBig(0, to: &data) }
        }
        data.append(Data(repeating: 0, count: architectures.count * 64))
        return data
    }

    private static func thin(_ cpu: Int32) -> Data {
        var data = Data()
        appendLittle(0xfeed_facf, to: &data)
        appendLittle(UInt32(bitPattern: cpu), to: &data)
        data.append(Data(repeating: 0, count: 8))
        return data
    }

    private static func target() -> RemoteInstallTarget {
        try! RemoteInstallTarget("guest@example.com")
    }

    private static func makeController(
        daemon: URL?,
        signing: FakeSigning = FakeSigning(),
        handler: @escaping (RemoteInstallCommand) throws -> RemoteInstallCommandResult
    ) -> (RemoteInstallController, FakeTransport) {
        let transport = FakeTransport(handler: handler)
        let controller = RemoteInstallController(
            target: target(),
            transport: transport,
            localDaemon: daemon,
            signing: signing
        )
        return (controller, transport)
    }

    private static func inspection(
        _ versions: [(String, String)] = [],
        loaded: Bool = false,
        system: String = "Darwin"
    ) -> String {
        var text = "os=\(system)\nloaded=\(loaded ? "yes" : "no")\n"
        for (version, hash) in versions {
            text += "version=\(version)\nhash=\(version)=\(hash)\n"
        }
        return text
    }

    private static func defaultHash() -> String {
        String(repeating: "a", count: 64)
    }

    /// Handler that answers the read-only inspect script and lets each test
    /// choose the install or uninstall exit status.
    private static func handler(
        inspections: @escaping () -> String,
        installStatus: Int32 = 0,
        installOutput: String = "installed\n",
        uninstallStatus: Int32 = 0
    ) -> (RemoteInstallCommand) throws -> RemoteInstallCommandResult {
        var uninstalled = false
        return { command in
            if command.script.contains("mktemp") {
                return RemoteInstallCommandResult(
                    status: installStatus,
                    stdout: installStatus == 0 ? installOutput : ""
                )
            }
            if command.script.contains("rm -rf \"$daemons\"") {
                uninstalled = true
                return RemoteInstallCommandResult(
                    status: uninstallStatus,
                    stdout: uninstallStatus == 0 ? "uninstalled\n" : ""
                )
            }
            let text = uninstalled ? "os=Darwin\nloaded=no\n" : inspections()
            return RemoteInstallCommandResult(status: 0, stdout: text)
        }
    }

    // MARK: - Targets and versions

    private static func targetChecks(_ check: (String, Bool) -> Void) {
        check("remote install: ordinary destination is accepted",
              (try? RemoteInstallTarget("guest@example.com")) != nil)
        check("remote install: bracketed IPv6 destination is accepted",
              (try? RemoteInstallTarget("guest@[fe80::1%lo0]")) != nil)
        check(
            "remote install: a leading dash is rejected",
            (try? RemoteInstallTarget("-oProxyCommand=evil")) == nil
        )
        check(
            "remote install: a newline is rejected",
            (try? RemoteInstallTarget("guest@example.com\nother")) == nil
        )
        check(
            "remote install: whitespace is rejected",
            (try? RemoteInstallTarget("guest @example.com")) == nil
        )
        check("remote install: an empty destination is rejected",
              (try? RemoteInstallTarget("")) == nil)
        check(
            "remote install: an overlong destination is rejected",
            (try? RemoteInstallTarget(String(repeating: "a", count: 256))) == nil
        )
        if let machine = MachineHost(rawValue: "guest@example.com:2222") {
            check(
                "remote install: a P17.3 machine destination is accepted",
                (try? RemoteInstallTarget(machine.rawValue)) != nil
            )
        } else {
            check("remote install: a P17.3 machine destination is accepted", false)
        }
    }

    private static func versionChecks(_ check: (String, Bool) -> Void) {
        check("remote install: dotted version is accepted",
              (try? RemoteInstallVersion("1.2.3")) != nil)
        check(
            "remote install: prerelease and build suffixes are accepted",
            (try? RemoteInstallVersion("1.2.3-rc.1+build.7")) != nil
        )
        for bad in ["", ".1.2", "1.2.", "1.2.3/../x", "v1 2", String(repeating: "1", count: 65)] {
            check(
                "remote install: invalid version \(bad.debugDescription) is rejected",
                (try? RemoteInstallVersion(bad)) == nil
            )
        }
    }

    // MARK: - Artifact

    private static func artifactChecks(_ check: (String, Bool) -> Void) {
        do {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }

            let universal = try writeArtifact(
                fat([cpuArm64, cpuX86_64]),
                in: directory
            )
            let artifact = try RemoteDaemonArtifact.load(from: universal)
            check(
                "remote install: universal fat image names both slices",
                artifact.architectures == ["arm64", "x86_64"] && artifact.isUniversal
            )
            check(
                "remote install: artifact hash is lowercase SHA-256",
                artifact.sha256.count == 64
                    && artifact.sha256.allSatisfy(\.isHexDigit)
                    && artifact.sha256 == artifact.sha256.lowercased()
            )
            check(
                "remote install: the loaded bytes are the file bytes",
                artifact.data == (try Data(contentsOf: universal))
            )

            let wide = try writeArtifact(
                fat([cpuX86_64, cpuArm64], wide: true, magic: 0xcafe_babf),
                in: directory
            )
            check(
                "remote install: 64-bit fat header is accepted",
                (try RemoteDaemonArtifact.load(from: wide)).isUniversal
            )

            let armOnly = try writeArtifact(fat([cpuArm64]), in: directory)
            check(
                "remote install: a single-slice fat image is not universal",
                (try? RemoteDaemonArtifact.load(from: armOnly)) == nil
            )

            let thinArm = try writeArtifact(thin(cpuArm64), in: directory)
            check(
                "remote install: a thin image is not universal",
                (try? RemoteDaemonArtifact.load(from: thinArm)) == nil
            )

            let truncated = try writeArtifact(
                Data([0xca, 0xfe, 0xba, 0xbe, 0x00]),
                in: directory
            )
            check(
                "remote install: a truncated fat header is rejected",
                (try? RemoteDaemonArtifact.load(from: truncated)) == nil
            )

            let missing = directory.appendingPathComponent("not-there")
            check(
                "remote install: a missing image is rejected",
                (try? RemoteDaemonArtifact.load(from: missing)) == nil
            )

            let huge = directory.appendingPathComponent("huge")
            FileManager.default.createFile(atPath: huge.path, contents: nil)
            let handle = try FileHandle(forWritingTo: huge)
            try handle.truncate(
                atOffset: UInt64(RemoteDaemonArtifact.maxBytes) + 1
            )
            try handle.close()
            check(
                "remote install: an oversized image is rejected",
                (try? RemoteDaemonArtifact.load(from: huge)) == nil
            )
        } catch {
            check("remote install: artifact fixtures build", false)
        }
    }

    // MARK: - Prepare

    private static func prepareChecks(_ check: (String, Bool) -> Void) {
        do {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let daemon = try writeArtifact(fat([cpuArm64, cpuX86_64]), in: directory)
            let artifact = try RemoteDaemonArtifact.load(from: daemon)

            let (controller, transport) = makeController(
                daemon: daemon,
                handler: handler(inspections: { inspection() })
            )
            let proposal = try controller.prepareInstall(version: "1.2.3")
            check(
                "remote install: the proposal names the version and hash",
                proposal.kind == .install(
                    version: try RemoteInstallVersion("1.2.3"),
                    sha256: artifact.sha256,
                    destination: "~/Library/Application Support/daVinci/daemons/1.2.3/davincid"
                )
            )
            check(
                "remote install: the proposal names both architectures",
                proposal.architectures == ["arm64", "x86_64"]
            )
            check(
                "remote install: the consent text names version, path and password rule",
                proposal.title.contains("1.2.3")
                    && proposal.detail.contains("daemons/1.2.3/davincid")
                    && proposal.detail.contains("No administrator password is needed")
            )
            check(
                "remote install: preparing only reads the remote account",
                transport.commands.count == 1
                    && transport.commands[0].stdin == nil
                    && transport.commands[0].script.contains("os=%s")
                    && !transport.commands[0].script.contains("mktemp")
                    && !transport.commands[0].script.contains("bootstrap")
            )

            let (running, _) = makeController(
                daemon: daemon,
                handler: handler(inspections: { inspection(loaded: true) })
            )
            let runningProposal = try running.prepareInstall(version: "1.2.3")
            check(
                "remote install: a running agent makes the restart explicit",
                runningProposal.replacesRunningAgent
                    && runningProposal.detail.contains("ends its live sessions")
            )

            let (linux, _) = makeController(
                daemon: daemon,
                handler: handler(inspections: { inspection(system: "Linux") })
            )
            check(
                "remote install: a non-Mac remote is rejected",
                (try? linux.prepareInstall(version: "1.2.3")) == nil
            )

            let (unsigned, _) = makeController(
                daemon: daemon,
                signing: FakeSigning(failure: .signatureInvalid),
                handler: handler(inspections: { inspection() })
            )
            check(
                "remote install: an unsigned local image is rejected",
                (try? unsigned.prepareInstall(version: "1.2.3")) == nil
            )

            let (collision, _) = makeController(
                daemon: daemon,
                handler: handler(inspections: {
                    inspection([("1.2.3", String(repeating: "b", count: 64))])
                })
            )
            check(
                "remote install: a same-version different image is rejected",
                (try? collision.prepareInstall(version: "1.2.3")) == nil
            )

            let (noDaemon, _) = makeController(
                daemon: nil,
                handler: handler(inspections: { inspection() })
            )
            check(
                "remote install: prepare needs a bundled daemon",
                (try? noDaemon.prepareInstall(version: "1.2.3")) == nil
            )
        } catch {
            check("remote install: prepare fixtures build", false)
        }
    }

    // MARK: - Consent and success

    private static func consentChecks(_ check: (String, Bool) -> Void) {
        do {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let daemon = try writeArtifact(fat([cpuArm64, cpuX86_64]), in: directory)
            let artifact = try RemoteDaemonArtifact.load(from: daemon)

            let (controller, transport) = makeController(
                daemon: daemon,
                handler: handler(inspections: { inspection() })
            )
            let proposal = try controller.prepareInstall(version: "1.2.3")
            let afterPrepare = transport.commands.count

            let noConsent = try? controller.install(proposal, consent: nil)
            check(
                "remote install: no consent performs no write",
                noConsent == nil && transport.commands.count == afterPrepare
            )

            let declined = RemoteInstallConsent(proposal: proposal, confirmed: false)
            let declinedResult = try? controller.install(proposal, consent: declined)
            check(
                "remote install: a declined sheet performs no write",
                declinedResult == nil && transport.commands.count == afterPrepare
            )

            let otherProposal = try controller.prepareInstall(version: "1.2.3")
            let mismatched = RemoteInstallConsent(
                proposal: RemoteInstallProposal(
                    target: target(),
                    kind: .install(
                        version: try RemoteInstallVersion("9.9.9"),
                        sha256: artifact.sha256,
                        destination: "~/Library/Application Support/daVinci/daemons/9.9.9/davincid"
                    ),
                    architectures: otherProposal.architectures
                ),
                confirmed: true
            )
            let mismatchResult = try? controller.install(proposal, consent: mismatched)
            check(
                "remote install: consent for another version performs no write",
                mismatchResult == nil
            )

            let consent = RemoteInstallConsent(proposal: proposal, confirmed: true)
            let outcome = try controller.install(proposal, consent: consent)
            check(
                "remote install: a confirmed proposal installs that version",
                outcome == .installed(try RemoteInstallVersion("1.2.3"))
            )

            var inspectCount = 0
            let (stale, staleTransport) = makeController(
                daemon: daemon,
                handler: handler(inspections: {
                    inspectCount += 1
                    return inspection(loaded: inspectCount > 1)
                })
            )
            let staleProposal = try stale.prepareInstall(version: "1.2.3")
            let staleConsent = RemoteInstallConsent(
                proposal: staleProposal,
                confirmed: true
            )
            let staleResult = try? stale.install(staleProposal, consent: staleConsent)
            check(
                "remote install: a daemon that starts after the sheet asks again",
                staleResult == nil
                    && !staleTransport.commands.contains { $0.script.contains("mktemp") }
            )

            guard let command = transport.commands.last else {
                check("remote install: install command exists", false)
                return
            }
            let script = command.script
            check(
                "remote install: the install upload carries the artifact bytes",
                command.stdin == artifact.data
            )
            check(
                "remote install: the install script uses the versioned path and hash",
                script.contains("target=\"$daemons\"/'1.2.3'")
                    && script.contains("'\(artifact.sha256)'")
            )
            check(
                "remote install: the script verifies hash, signature and both slices",
                script.contains("shasum -a 256")
                    && script.contains("codesign --verify --strict")
                    && script.contains("*x86_64*") && script.contains("*arm64*")
            )
            check(
                "remote install: verification precedes stopping and starting launchd",
                index(script, after: "shasum -a 256") < index(script, after: "launchctl bootout")
                    && index(script, after: "launchctl bootout")
                        < index(script, after: "launchctl bootstrap")
            )
            check(
                "remote install: the agent is Interactive in the Aqua GUI domain",
                script.contains("-insert ProcessType -string Interactive")
                    && script.contains("-insert LimitLoadToSessionType -string Aqua")
                    && script.contains("gui/$uid")
            )
            check(
                "remote install: no admin, Applications or system-domain write",
                script.contains("[ -n \"$HOME\" ] && [ \"$HOME\" != \"/\" ]")
                    && !script.contains("sudo")
                    && !script.contains("/Applications")
                    && !script.contains("bootstrap system")
                    && !script.contains("load -w /Library")
            )
            check(
                "remote install: a failed start restores the previous plist",
                script.contains("previous.plist")
                    && script.contains("mv -f \"$staging/previous.plist\" \"$plist\"")
            )
            check(
                "remote install: staging is removed on every exit",
                script.contains("trap cleanup EXIT HUP INT TERM")
                    && script.contains("rm -rf \"$staging\"")
            )
        } catch {
            check("remote install: consent fixtures build", false)
        }
    }

    private static func failureChecks(_ check: (String, Bool) -> Void) {
        do {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let daemon = try writeArtifact(fat([cpuArm64, cpuX86_64]), in: directory)
            let artifact = try RemoteDaemonArtifact.load(from: daemon)

            func failure(_ status: Int32) -> RemoteInstallError? {
                let (controller, _) = makeController(
                    daemon: daemon,
                    handler: handler(inspections: { inspection() }, installStatus: status)
                )
                guard let proposal = try? controller.prepareInstall(version: "1.2.3") else {
                    return nil
                }
                let consent = RemoteInstallConsent(proposal: proposal, confirmed: true)
                do {
                    _ = try controller.install(proposal, consent: consent)
                    return nil
                } catch let error as RemoteInstallError {
                    return error
                } catch {
                    return nil
                }
            }

            check("remote install: upload failure maps to upload_failed",
                  failure(14) == .uploadFailed)
            check("remote install: hash failure maps to hash_mismatch",
                  failure(17) == .hashMismatch)
            check("remote install: signature failure maps to signature_invalid",
                  failure(18) == .signatureInvalid)
            check("remote install: architecture failure maps to architecture_mismatch",
                  failure(21) == .architectureMismatch)
            check("remote install: collision maps to version_collision",
                  failure(23) == .versionCollision)
            check("remote install: plist failure maps to activation_failed",
                  failure(31) == .activationFailed)
            check("remote install: start failure maps to agent_start_failed",
                  failure(40) == .agentStartFailed)
            check("remote install: unknown status maps to command_failed",
                  failure(99) == .commandFailed)

            let (current, currentTransport) = makeController(
                daemon: daemon,
                handler: handler(
                    inspections: {
                        inspection([("1.2.3", artifact.sha256)], loaded: true)
                    },
                    installOutput: "current\n"
                )
            )
            let currentProposal = try current.prepareInstall(version: "1.2.3")
            let sameHash = RemoteInstallConsent(
                proposal: currentProposal,
                confirmed: true
            )
            let outcome = try current.install(currentProposal, consent: sameHash)
            check(
                "remote install: a matching running version reports current",
                outcome == .alreadyCurrent(try RemoteInstallVersion("1.2.3"))
            )
            let currentScript = currentTransport.commands
                .last { $0.script.contains("mktemp") }?.script ?? ""
            check(
                "remote install: a matching running version is not restarted",
                currentScript.contains("printf 'current")
                    && index(currentScript, after: "printf 'current")
                        < index(currentScript, after: "launchctl bootout")
            )
        } catch {
            check("remote install: failure fixtures build", false)
        }
    }

    // MARK: - Uninstall

    private static func uninstallChecks(_ check: (String, Bool) -> Void) {
        do {
            var versions = [("1.2.3", defaultHash()), ("1.2.4", defaultHash())]
            let (controller, transport) = makeController(
                daemon: nil,
                handler: handler(inspections: {
                    inspection(versions, loaded: true)
                })
            )
            let proposal = try controller.prepareUninstall()
            guard case let .uninstall(destination, listed) = proposal.kind else {
                check("remote install: uninstall proposal is an uninstall", false)
                return
            }
            check(
                "remote install: uninstall names the daemon directory and versions",
                destination == "~/Library/Application Support/daVinci/daemons"
                    && listed.map(\.text) == ["1.2.3", "1.2.4"]
                    && proposal.isDestructive
            )
            let afterPrepare = transport.commands.count
            let declined = RemoteInstallConsent(proposal: proposal, confirmed: false)
            check(
                "remote install: uninstall without consent performs no write",
                (try? controller.uninstall(proposal, consent: declined)) == nil
                    && transport.commands.count == afterPrepare
            )

            versions = [("1.2.3", defaultHash())]
            check(
                "remote install: a changed version list asks again",
                (try? controller.uninstall(
                    proposal,
                    consent: RemoteInstallConsent(proposal: proposal, confirmed: true)
                )) == nil
            )
            versions = [("1.2.3", defaultHash()), ("1.2.4", defaultHash())]

            let consent = RemoteInstallConsent(proposal: proposal, confirmed: true)
            let outcome = try controller.uninstall(proposal, consent: consent)
            check(
                "remote install: uninstall removes the named versions",
                outcome == .uninstalled(try ["1.2.3", "1.2.4"].map(RemoteInstallVersion.init))
            )
            guard let command = transport.commands.last(where: {
                $0.script.contains("rm -rf \"$daemons\"")
            }) else {
                check("remote install: uninstall command exists", false)
                return
            }
            let script = command.script
            check(
                "remote install: uninstall stops the agent and removes only daemon files",
                script.contains("launchctl bootout")
                    && script.contains("rm -f \"$plist\"")
                    && script.contains("rm -rf \"$daemons\"")
                    && !script.contains("rm -rf \"$state\"")
                    && !script.contains("sudo")
                    && !script.contains("/Applications")
                    && !script.contains("system/")
            )
            check(
                "remote install: uninstall verifies the job is gone",
                script.contains("launchctl print") && script.contains("exit 13")
            )

            let (failing, failingTransport) = makeController(
                daemon: nil,
                handler: handler(
                    inspections: { inspection([("1.2.3", defaultHash())], loaded: true) },
                    uninstallStatus: 13
                )
            )
            let failingProposal = try failing.prepareUninstall()
            let failingConsent = RemoteInstallConsent(
                proposal: failingProposal,
                confirmed: true
            )
            let failure = try? failing.uninstall(failingProposal, consent: failingConsent)
            check(
                "remote install: a job that stays loaded reports uninstall_failed",
                failure == nil
                    && failingTransport.commands.contains {
                        $0.script.contains("rm -rf \"$daemons\"")
                    }
            )
        } catch {
            check("remote install: uninstall fixtures build", false)
        }
    }

    // MARK: - SSH command channel

    private static func transportChecks(_ check: (String, Bool) -> Void) {
        do {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let recorder = directory.appendingPathComponent("ssh")
            let script = """
            #!/bin/sh
            i=0
            for arg in "$@"; do
              /usr/bin/printf 'arg%d=<%s>\\n' "$i" "$arg"
              i=$((i+1))
            done
            /usr/bin/printf 'ask=<%s>\\n' "${SSH_ASKPASS:-}"
            /usr/bin/printf 'agent=<%s>\\n' "${SSH_AUTH_SOCK:-}"
            /bin/cat >/dev/null
            exit 0
            """
            try Data(script.utf8).write(to: recorder)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: recorder.path
            )
            let transport = SSHRemoteInstallTransport(
                target: try RemoteInstallTarget("guest@example.com"),
                ssh: recorder,
                askpass: URL(fileURLWithPath: "/tmp/askpass helper"),
                agentSocket: "/tmp/agent.sock"
            )
            let result = try transport.execute(
                RemoteInstallCommand(
                    script: "echo 'hi'\nprintf 'x\\n'",
                    stdin: Data("payload".utf8)
                )
            )
            check(
                "remote install: ssh receives the host as its first argument",
                result.stdout.contains("arg0=<guest@example.com>")
            )
            check(
                "remote install: the script is one remote command argument",
                result.stdout.contains("arg1=</bin/sh -c 'echo '\\''hi'\\''")
            )
            check(
                "remote install: the command channel carries askpass and agent settings",
                result.stdout.contains("ask=</tmp/askpass helper>")
                    && result.stdout.contains("agent=</tmp/agent.sock>")
            )
            let missingSSH = { () -> Bool in
                guard let target = try? RemoteInstallTarget("guest@example.com") else {
                    return false
                }
                let broken = SSHRemoteInstallTransport(
                    target: target,
                    ssh: directory.appendingPathComponent("missing")
                )
                do {
                    _ = try broken.execute(RemoteInstallCommand(script: "true"))
                    return false
                } catch let error as RemoteInstallError {
                    return error == .transportUnavailable
                } catch {
                    return false
                }
            }()
            check(
                "remote install: a missing local ssh reports transport_unavailable",
                missingSSH
            )

            let daemon = try writeArtifact(fat([cpuArm64, cpuX86_64]), in: directory)
            let (installer, installTransport) = makeController(
                daemon: daemon,
                handler: handler(inspections: { inspection() })
            )
            let proposal = try installer.prepareInstall(version: "1.2.3")
            _ = try installer.install(
                proposal,
                consent: RemoteInstallConsent(proposal: proposal, confirmed: true)
            )
            for script in installTransport.commands.map(\.script) {
                check("remote install: generated install script parses", shellParses(script))
            }

            let (remover, removeTransport) = makeController(
                daemon: nil,
                handler: handler(inspections: {
                    inspection([("1.2.3", defaultHash())], loaded: true)
                })
            )
            let removeProposal = try remover.prepareUninstall()
            _ = try remover.uninstall(
                removeProposal,
                consent: RemoteInstallConsent(proposal: removeProposal, confirmed: true)
            )
            for script in removeTransport.commands.map(\.script) {
                check("remote install: generated uninstall script parses", shellParses(script))
            }
        } catch {
            check("remote install: SSH command channel fixture builds", false)
        }
    }

    private static func elf64(machine: UInt16) -> Data {
        var data = Data(repeating: 0, count: 64)
        data[0] = 0x7f
        data[1] = UInt8(ascii: "E")
        data[2] = UInt8(ascii: "L")
        data[3] = UInt8(ascii: "F")
        data[4] = 2 // ELFCLASS64
        data[5] = 1 // ELFDATA2LSB
        data[16] = 3 // ET_DYN
        data[17] = 0
        data[18] = UInt8(machine & 0xff)
        data[19] = UInt8((machine >> 8) & 0xff)
        return data
    }

    private static func linuxChecks(_ check: (String, Bool) -> Void) {
        do {
            let dir = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }

            let amd64URL = dir.appendingPathComponent("davincid-x86_64")
            try elf64(machine: 0x003e).write(to: amd64URL)
            let amd64 = try RemoteDaemonArtifact.loadLinux(from: amd64URL, expectedArchitecture: "x86_64")
            check("remote install: ELF x86_64 loads", amd64.architectures == ["x86_64"])

            let arm64URL = dir.appendingPathComponent("davincid-arm64")
            try elf64(machine: 0x00b7).write(to: arm64URL)
            let arm64 = try RemoteDaemonArtifact.loadLinux(from: arm64URL, expectedArchitecture: "arm64")
            check("remote install: ELF arm64 loads", arm64.architectures == ["arm64"])

            var wrongArch = false
            do {
                _ = try RemoteDaemonArtifact.loadLinux(from: arm64URL, expectedArchitecture: "x86_64")
            } catch RemoteInstallError.architectureMismatch {
                wrongArch = true
            }
            check("remote install: ELF architecture mismatch fails", wrongArch)

            let badURL = dir.appendingPathComponent("davincid-bad")
            try Data([0x7f, 0x45, 0x4c, 0x46]).write(to: badURL)
            var malformed = false
            do {
                _ = try RemoteDaemonArtifact.loadLinux(from: badURL, expectedArchitecture: "x86_64")
            } catch RemoteInstallError.malformedELF {
                malformed = true
            }
            check("remote install: truncated ELF fails", malformed)

            let target = try RemoteInstallTarget(host: "linux-box")
            let transport = FakeTransport { command in
                if command.script.contains("uname -s") {
                    return RemoteInstallCommandResult(
                        status: 0,
                        stdout: "os=Linux\narch=aarch64\nloaded=no\n",
                        stderr: ""
                    )
                }
                if command.script.contains("ExecStart=") {
                    return RemoteInstallCommandResult(status: 0, stdout: "installed\n", stderr: "")
                }
                return RemoteInstallCommandResult(status: 0, stdout: "uninstalled\n", stderr: "")
            }

            let controller = RemoteInstallController(
                target: target,
                transport: transport,
                localDaemon: nil,
                localLinuxDaemon: { arch in arch == "arm64" ? arm64URL : nil },
                signing: FakeSigning()
            )
            let proposal = try controller.prepareInstall(version: "0.2.0")
            check("remote install: Linux proposal uses arm64", proposal.architectures == ["arm64"])

            let outcome = try controller.install(
                proposal,
                consent: RemoteInstallConsent(proposal: proposal, confirmed: true)
            )
            if case .installed(let v) = outcome {
                check("remote install: Linux install returns version", v.text == "0.2.0")
            } else {
                check("remote install: Linux install returns version", false)
            }
            for command in transport.commands {
                check("remote install: Linux script parses", shellParses(command.script))
                check("remote install: Linux script has no sudo", !command.script.contains("sudo"))
            }
        } catch {
            check("remote install: Linux fixture builds", false)
        }
    }

    private static func shellParses(_ script: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let input = Pipe()
        process.standardInput = input
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
            try input.fileHandleForWriting.close()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationReason == .exit && process.terminationStatus == 0
    }

    private static func index(_ text: String, after needle: String) -> Int {
        text.range(of: needle)?.lowerBound.utf16Offset(in: text) ?? Int.max
    }
}
