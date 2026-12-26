import Foundation

/// A release version that is safe as one path component. It follows the same
/// restricted alphabet as `scripts/package` so a version from `Info.plist`
/// can never be a path, option or shell fragment.
public struct RemoteInstallVersion: Comparable, Equatable, Hashable, Sendable {
    public let text: String

    public init(_ text: String) throws {
        guard !text.isEmpty, text.utf8.count <= 64 else {
            throw RemoteInstallVersionError.invalid
        }
        guard let first = text.utf8.first, Self.isAlphanumeric(first),
              let last = text.utf8.last, last != UInt8(ascii: ".")
        else {
            throw RemoteInstallVersionError.invalid
        }
        for byte in text.utf8 where !Self.isAllowed(byte) {
            throw RemoteInstallVersionError.invalid
        }
        self.text = text
    }

    public static func < (lhs: RemoteInstallVersion, rhs: RemoteInstallVersion) -> Bool {
        lhs.text < rhs.text
    }

    private static func isAllowed(_ byte: UInt8) -> Bool {
        isAlphanumeric(byte) || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "+")
            || byte == UInt8(ascii: "-")
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
    }
}

public enum RemoteInstallVersionError: Error, Equatable, Sendable {
    case invalid

    public var code: String { "invalid_version" }
}

/// The remote layout. Everything is under the account's home directory; an
/// administrator password is never needed. The agent is one job, while daemon
/// images are kept by version so a later release can add another image without
/// deleting the one a running session uses.
public struct RemoteInstallLayout: Equatable, Sendable {
    public static let label = "com.davinci.app.remote.agent"
    public static let stateRelativePath = "Library/Application Support/daVinci"
    public static let daemonsRelativePath = "Library/Application Support/daVinci/daemons"
    public static let plistRelativePath = "Library/LaunchAgents/com.davinci.app.remote.agent.plist"

    // Linux user-level layout under $HOME (no root / sudo required).
    public static let linuxServiceName = "davinci-remote.service"
    public static let linuxStateRelativePath = ".local/share/davinci"
    public static let linuxDaemonsRelativePath = ".local/share/davinci/daemons"
    public static let linuxServiceRelativePath = ".config/systemd/user/davinci-remote.service"

    public init() {}

    public func daemonRelativePath(for version: RemoteInstallVersion) -> String {
        "\(Self.daemonsRelativePath)/\(version.text)/davincid"
    }

    public func displayDaemonPath(for version: RemoteInstallVersion) -> String {
        "~/\(daemonRelativePath(for: version))"
    }

    public var displayPlistPath: String { "~/\(Self.plistRelativePath)" }

    public func linuxDaemonRelativePath(for version: RemoteInstallVersion) -> String {
        "\(Self.linuxDaemonsRelativePath)/\(version.text)/davincid"
    }

    public func displayLinuxDaemonPath(for version: RemoteInstallVersion) -> String {
        "~/\(linuxDaemonRelativePath(for: version))"
    }

    public var displayLinuxServicePath: String { "~/\(Self.linuxServiceRelativePath)" }
}

/// What the user is agreeing to. An install names the version, the SHA-256 of
/// the image that will be sent and the exact destination. An uninstall names
/// every version that will be removed. The controller compares the whole value
/// before any write, so a stale sheet cannot authorize a different action.
public enum RemoteInstallKind: Equatable, Sendable {
    case install(version: RemoteInstallVersion, sha256: String, destination: String)
    case uninstall(destination: String, versions: [RemoteInstallVersion])
}

public struct RemoteInstallProposal: Equatable, Sendable {
    public let target: RemoteInstallTarget
    public let kind: RemoteInstallKind
    public let architectures: [String]
    /// True when the remote agent is loaded now. A different version restarts
    /// it; for the same image the script exits without touching launchd.
    public let replacesRunningAgent: Bool

    public init(
        target: RemoteInstallTarget,
        kind: RemoteInstallKind,
        architectures: [String] = [],
        replacesRunningAgent: Bool = false
    ) {
        self.target = target
        self.kind = kind
        self.architectures = architectures
        self.replacesRunningAgent = replacesRunningAgent
    }

    public var title: String {
        switch kind {
        case let .install(version, _, _):
            "Install daVinci \(version.text) on \(target.host)?"
        case .uninstall:
            "Remove the daVinci daemon from \(target.host)?"
        }
    }

    public var detail: String {
        switch kind {
        case let .install(version, sha256, destination):
            let restart = replacesRunningAgent
                ? """

                  The daemon login item is running. Installing a different \
                  version restarts it and ends its live sessions.
                  """
                : ""
            return """
            The signed universal daemon will be copied to:
            \(destination)

            Version: \(version.text)
            SHA-256: \(sha256)
            Architectures: \(architectures.joined(separator: ", "))

            No administrator password is needed. The daemon starts in your \
            login session and can be removed later without deleting windows \
            or terminal history.\(restart)
            """
        case let .uninstall(destination, versions):
            let listed = versions.isEmpty
                ? "No installed daemon versions were found."
                : "Versions: \(versions.map(\.text).joined(separator: ", "))"
            return """
            The daemon and its login item will be stopped and removed from:
            \(destination)

            \(listed)

            Window and terminal history under the account stay in place. \
            No administrator password is needed.
            """
        }
    }

    public var isDestructive: Bool {
        if case .uninstall = kind { return true }
        return false
    }
}

public struct RemoteInstallConsent: Equatable, Sendable {
    public let proposal: RemoteInstallProposal
    public let confirmed: Bool

    public init(proposal: RemoteInstallProposal, confirmed: Bool) {
        self.proposal = proposal
        self.confirmed = confirmed
    }
}

public struct RemoteInstallInspection: Equatable, Sendable {
    public let system: String
    public let architecture: String?
    public let agentLoaded: Bool
    public let versions: [RemoteInstallVersion]
    public let hashes: [RemoteInstallVersion: String]

    public init(
        system: String,
        architecture: String? = nil,
        agentLoaded: Bool,
        versions: [RemoteInstallVersion],
        hashes: [RemoteInstallVersion: String]
    ) {
        self.system = system
        self.architecture = architecture
        self.agentLoaded = agentLoaded
        self.versions = versions
        self.hashes = hashes
    }

    public func hash(for version: RemoteInstallVersion) -> String? {
        hashes[version]
    }
}

public enum RemoteInstallOutcome: Equatable, Sendable {
    case installed(RemoteInstallVersion)
    case alreadyCurrent(RemoteInstallVersion)
    case uninstalled([RemoteInstallVersion])
}

public enum RemoteInstallError: Error, Equatable, Sendable {
    case consentRequired
    case unsupportedSystem
    case artifactMissing
    case artifactTooLarge
    case artifactUnreadable
    case malformedMachO
    case malformedELF
    case notUniversal
    case signatureInvalid
    case inspectFailed
    case hashMismatch
    case architectureMismatch
    case versionCollision
    case uploadFailed
    case activationFailed
    case agentStartFailed
    case uninstallFailed
    case transportUnavailable
    case commandFailed

    /// Static names only. No remote output, path, hash or environment value is
    /// recorded, so a failure is safe to show or log.
    public var code: String {
        switch self {
        case .consentRequired: "consent_required"
        case .unsupportedSystem: "unsupported_system"
        case .artifactMissing: "artifact_missing"
        case .artifactTooLarge: "artifact_too_large"
        case .artifactUnreadable: "artifact_unreadable"
        case .malformedMachO: "malformed_macho"
        case .malformedELF: "malformed_elf"
        case .notUniversal: "not_universal"
        case .signatureInvalid: "signature_invalid"
        case .inspectFailed: "inspect_failed"
        case .hashMismatch: "hash_mismatch"
        case .architectureMismatch: "architecture_mismatch"
        case .versionCollision: "version_collision"
        case .uploadFailed: "upload_failed"
        case .activationFailed: "activation_failed"
        case .agentStartFailed: "agent_start_failed"
        case .uninstallFailed: "uninstall_failed"
        case .transportUnavailable: "transport_unavailable"
        case .commandFailed: "command_failed"
        }
    }
}
