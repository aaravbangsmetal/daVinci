import Foundation

/// Prepares and performs the remote daemon install. Every write is preceded by
/// an explicit consent value that names the host, version, hash and path.
///
/// Calls block on `ssh` and `codesign`, so the app runs them off the main
/// thread. The type is immutable apart from its injected transport.
public final class RemoteInstallController: Sendable {
    public let target: RemoteInstallTarget

    private let transport: any RemoteInstallTransport
    private let signing: any RemoteDaemonSignatureChecking
    private let localDaemon: URL?
    // Pending P31.1 (#835): exact bundle path & Linux binary signature scheme.
    private let localLinuxDaemon: (@Sendable (String) -> URL?)?
    private let layout = RemoteInstallLayout()

    public init(
        target: RemoteInstallTarget,
        transport: any RemoteInstallTransport,
        localDaemon: URL?,
        localLinuxDaemon: (@Sendable (String) -> URL?)? = nil,
        signing: any RemoteDaemonSignatureChecking = CodesignRemoteDaemonSignature()
    ) {
        self.target = target
        self.transport = transport
        self.localDaemon = localDaemon
        self.localLinuxDaemon = localLinuxDaemon
        self.signing = signing
    }

    /// The daemon inside a release app bundle. A bare SwiftPM build has none.
    public static func bundledDaemonURL(in bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL
            .appendingPathComponent("Contents/MacOS/davincid", isDirectory: false)
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Reads the remote account only. Safe to call before the user agrees to
    /// anything; the consent sheet uses the returned versions and state.
    public func inspect() throws -> RemoteInstallInspection {
        let result = try execute(RemoteInstallScripts.inspect())
        guard result.status == 0 else { throw RemoteInstallError.inspectFailed }
        return try RemoteInstallInspectionParser.parse(result.stdout)
    }

    /// Loads, hashes and verifies the local image, then reads the remote state.
    /// No remote write happens here. A same-version image with a different hash
    /// is refused instead of being replaced silently.
    public func prepareInstall(version text: String) throws -> RemoteInstallProposal {
        let version = try RemoteInstallVersion(text)
        let inspection = try inspect()

        switch inspection.system {
        case "Darwin":
            guard let localDaemon else { throw RemoteInstallError.artifactMissing }
            let artifact = try RemoteDaemonArtifact.load(from: localDaemon)
            try signing.verifySignature(at: localDaemon)

            if let existing = inspection.hash(for: version),
               existing.lowercased() != artifact.sha256
            {
                throw RemoteInstallError.versionCollision
            }

            return RemoteInstallProposal(
                target: target,
                kind: .install(
                    version: version,
                    sha256: artifact.sha256,
                    destination: layout.displayDaemonPath(for: version)
                ),
                architectures: artifact.architectures,
                replacesRunningAgent: inspection.agentLoaded
            )
        case "Linux":
            guard let arch = inspection.architecture else {
                throw RemoteInstallError.architectureMismatch
            }
            guard let linuxURL = localLinuxDaemon?(arch) else {
                throw RemoteInstallError.artifactMissing
            }
            let artifact = try RemoteDaemonArtifact.loadLinux(
                from: linuxURL,
                expectedArchitecture: arch
            )
            if let existing = inspection.hash(for: version),
               existing.lowercased() != artifact.sha256
            {
                throw RemoteInstallError.versionCollision
            }

            return RemoteInstallProposal(
                target: target,
                kind: .install(
                    version: version,
                    sha256: artifact.sha256,
                    destination: layout.displayLinuxDaemonPath(for: version)
                ),
                architectures: artifact.architectures,
                replacesRunningAgent: inspection.agentLoaded
            )
        default:
            throw RemoteInstallError.unsupportedSystem
        }
    }

    public func prepareUninstall() throws -> RemoteInstallProposal {
        let inspection = try inspect()
        let destination: String
        switch inspection.system {
        case "Darwin":
            destination = "~/\(RemoteInstallLayout.daemonsRelativePath)"
        case "Linux":
            destination = "~/\(RemoteInstallLayout.linuxDaemonsRelativePath)"
        default:
            throw RemoteInstallError.unsupportedSystem
        }
        return RemoteInstallProposal(
            target: target,
            kind: .uninstall(
                destination: destination,
                versions: inspection.versions.sorted()
            )
        )
    }

    /// Copies, verifies and starts the daemon. A failed upload, hash, signature
    /// or architecture check exits before launchd is touched, and the script
    /// removes its staging directory. A failed start restores the previous
    /// plist when one existed.
    public func install(
        _ proposal: RemoteInstallProposal,
        consent: RemoteInstallConsent?
    ) throws -> RemoteInstallOutcome {
        guard let consent,
              consent.confirmed,
              consent.proposal == proposal,
              proposal.target == target
        else {
            throw RemoteInstallError.consentRequired
        }
        guard case let .install(version, sha256, destination) = proposal.kind else {
            throw RemoteInstallError.commandFailed
        }

        let inspection = try inspect()
        let script: RemoteInstallCommand
        let stdinData: Data

        switch inspection.system {
        case "Darwin":
            guard destination == layout.displayDaemonPath(for: version) else {
                throw RemoteInstallError.commandFailed
            }
            guard Set(proposal.architectures).isSuperset(of: ["arm64", "x86_64"]) else {
                throw RemoteInstallError.architectureMismatch
            }
            guard proposal.replacesRunningAgent == inspection.agentLoaded else {
                // The daemon started or stopped after the sheet was built. Ask
                // again instead of restarting something the user did not see.
                throw RemoteInstallError.consentRequired
            }
            if let existing = inspection.hash(for: version),
               existing.lowercased() != sha256
            {
                throw RemoteInstallError.versionCollision
            }

            guard let localDaemon else { throw RemoteInstallError.artifactMissing }
            let artifact = try RemoteDaemonArtifact.load(from: localDaemon)
            guard artifact.sha256 == sha256 else { throw RemoteInstallError.hashMismatch }
            guard Set(artifact.architectures) == Set(proposal.architectures) else {
                throw RemoteInstallError.architectureMismatch
            }
            try signing.verifySignature(at: localDaemon)
            script = RemoteInstallScripts.install(version: version, sha256: sha256)
            stdinData = artifact.data
        case "Linux":
            guard destination == layout.displayLinuxDaemonPath(for: version) else {
                throw RemoteInstallError.commandFailed
            }
            guard let arch = inspection.architecture,
                  proposal.architectures == [arch]
            else {
                throw RemoteInstallError.architectureMismatch
            }
            guard proposal.replacesRunningAgent == inspection.agentLoaded else {
                throw RemoteInstallError.consentRequired
            }
            if let existing = inspection.hash(for: version),
               existing.lowercased() != sha256
            {
                throw RemoteInstallError.versionCollision
            }

            guard let linuxURL = localLinuxDaemon?(arch) else {
                throw RemoteInstallError.artifactMissing
            }
            let artifact = try RemoteDaemonArtifact.loadLinux(
                from: linuxURL,
                expectedArchitecture: arch
            )
            guard artifact.sha256 == sha256 else { throw RemoteInstallError.hashMismatch }
            script = RemoteInstallScripts.installLinux(
                version: version,
                sha256: sha256,
                expectedArchitecture: arch
            )
            stdinData = artifact.data
        default:
            throw RemoteInstallError.unsupportedSystem
        }

        let result = try execute(
            RemoteInstallCommand(script: script.script, stdin: stdinData)
        )
        switch result.status {
        case 0:
            switch Self.lastLine(result.stdout) {
            case "current":
                return .alreadyCurrent(version)
            case "installed":
                return .installed(version)
            default:
                throw RemoteInstallError.commandFailed
            }
        case 10...15:
            throw RemoteInstallError.uploadFailed
        case 16, 17:
            throw RemoteInstallError.hashMismatch
        case 18:
            throw RemoteInstallError.signatureInvalid
        case 19...22:
            throw RemoteInstallError.architectureMismatch
        case 23:
            throw RemoteInstallError.versionCollision
        case 24...38:
            throw RemoteInstallError.activationFailed
        case 39...41:
            throw RemoteInstallError.agentStartFailed
        default:
            throw RemoteInstallError.commandFailed
        }
    }

    /// Stops the agent and removes its plist and every installed daemon image.
    /// Window and terminal history under the account are left alone.
    public func uninstall(
        _ proposal: RemoteInstallProposal,
        consent: RemoteInstallConsent?
    ) throws -> RemoteInstallOutcome {
        guard let consent,
              consent.confirmed,
              consent.proposal == proposal,
              proposal.target == target
        else {
            throw RemoteInstallError.consentRequired
        }
        guard case let .uninstall(destination, versions) = proposal.kind else {
            throw RemoteInstallError.commandFailed
        }

        let inspection = try inspect()
        let uninstallCommand: RemoteInstallCommand
        switch inspection.system {
        case "Darwin":
            guard destination == "~/\(RemoteInstallLayout.daemonsRelativePath)" else {
                throw RemoteInstallError.commandFailed
            }
            uninstallCommand = RemoteInstallScripts.uninstall()
        case "Linux":
            guard destination == "~/\(RemoteInstallLayout.linuxDaemonsRelativePath)" else {
                throw RemoteInstallError.commandFailed
            }
            uninstallCommand = RemoteInstallScripts.uninstallLinux()
        default:
            throw RemoteInstallError.unsupportedSystem
        }
        guard inspection.versions.sorted() == versions.sorted() else {
            // A version appeared or disappeared after the sheet was built.
            // Ask again instead of removing something the user did not see.
            throw RemoteInstallError.consentRequired
        }

        let result = try execute(uninstallCommand)
        guard result.status == 0, Self.lastLine(result.stdout) == "uninstalled" else {
            throw RemoteInstallError.uninstallFailed
        }

        let after = try inspect()
        guard after.versions.isEmpty, !after.agentLoaded else {
            throw RemoteInstallError.uninstallFailed
        }
        return .uninstalled(versions)
    }

    private func execute(_ command: RemoteInstallCommand) throws -> RemoteInstallCommandResult {
        do {
            return try transport.execute(command)
        } catch let error as RemoteInstallError {
            throw error
        } catch {
            throw RemoteInstallError.transportUnavailable
        }
    }

    /// Only a final marker line counts, so extra remote output cannot be
    /// mistaken for a successful install or uninstall.
    private static func lastLine(_ text: String) -> String? {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .last
            .map(String.init)
    }
}

enum RemoteInstallInspectionParser {
    static let maxBytes = 64 * 1024

    static func parse(_ text: String) throws -> RemoteInstallInspection {
        guard text.utf8.count <= maxBytes else {
            throw RemoteInstallError.inspectFailed
        }
        var system: String?
        var architecture: String?
        var loaded: Bool?
        var versions: Set<RemoteInstallVersion> = []
        var hashes: [RemoteInstallVersion: String] = [:]

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            if let value = line.dropPrefix("os=") {
                if let system, system != value { throw RemoteInstallError.inspectFailed }
                system = String(value)
            } else if let value = line.dropPrefix("arch=") {
                let normalized: String
                switch value {
                case "x86_64": normalized = "x86_64"
                case "aarch64", "arm64": normalized = "arm64"
                default: continue
                }
                if let architecture, architecture != normalized {
                    throw RemoteInstallError.inspectFailed
                }
                architecture = normalized
            } else if let value = line.dropPrefix("loaded=") {
                let next: Bool
                switch value {
                case "yes": next = true
                case "no": next = false
                default: continue
                }
                if let loaded, loaded != next { throw RemoteInstallError.inspectFailed }
                loaded = next
            } else if let value = line.dropPrefix("version=") {
                if let version = try? RemoteInstallVersion(String(value)) {
                    versions.insert(version)
                }
            } else if let value = line.dropPrefix("hash=") {
                let parts = value.split(
                    separator: "=",
                    maxSplits: 1,
                    omittingEmptySubsequences: false
                )
                guard parts.count == 2,
                      let version = try? RemoteInstallVersion(String(parts[0])),
                      isSHA256(parts[1])
                else {
                    continue
                }
                hashes[version] = String(parts[1]).lowercased()
            }
        }

        guard let system, let loaded else {
            throw RemoteInstallError.inspectFailed
        }
        guard versions.count <= 64 else {
            throw RemoteInstallError.inspectFailed
        }
        return RemoteInstallInspection(
            system: system,
            architecture: architecture,
            agentLoaded: loaded,
            versions: versions.sorted(),
            hashes: hashes
        )
    }

    private static func isSHA256(_ value: Substring) -> Bool {
        guard value.count == 64 else { return false }
        return value.allSatisfy { character in
            character.isASCII
                && (("0"..."9").contains(character)
                    || ("a"..."f").contains(character)
                    || ("A"..."F").contains(character))
        }
    }
}

private extension Substring {
    func dropPrefix(_ prefix: String) -> Substring? {
        hasPrefix(prefix) ? dropFirst(prefix.count) : nil
    }
}
