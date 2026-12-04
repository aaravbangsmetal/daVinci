import Foundation

/// A terminal engine build, named by the opaque identifier the daemon sends in
/// `WELCOME`. The value is not a release version: two identifiers are either
/// equal or they are not, exactly as `docs/protocol.md` specifies. Attachment
/// requires an equal identifier because the snapshot format has no cross-version
/// ABI promise.
public struct RemoteEngineBuild: Hashable, Sendable, CustomStringConvertible {
    public static let maximumLength = 128

    public let identifier: String

    public init?(_ identifier: String) {
        guard !identifier.isEmpty, identifier.utf8.count <= Self.maximumLength else {
            return nil
        }
        guard identifier.unicodeScalars.allSatisfy(Self.isAllowed) else { return nil }
        self.identifier = identifier
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39:
            return true
        default:
            break
        }
        switch scalar {
        case ".", "_", ":", "+", "-":
            return true
        default:
            return false
        }
    }

    public var description: String { identifier }
}

/// One engine image the app can run. `isolationKey` names the separate library
/// image loaded for this build. Two builds never share an image, so a snapshot
/// from an older daemon is never decoded by the newer engine.
public struct RemoteMirrorEngine: Equatable, Sendable {
    public static let maximumIsolationKeyLength = 256

    public let build: RemoteEngineBuild
    public let isolationKey: String

    public init?(build: RemoteEngineBuild, isolationKey: String) {
        guard !isolationKey.isEmpty,
              isolationKey.utf8.count <= Self.maximumIsolationKeyLength
        else {
            return nil
        }
        self.build = build
        self.isolationKey = isolationKey
    }
}

/// The loaded image a host hands back for a build. The bridge compares both
/// fields with the request before it trusts the handle.
public struct RemoteMirrorEngineHandle: Equatable, Sendable {
    public let build: RemoteEngineBuild
    public let isolationKey: String

    public init(build: RemoteEngineBuild, isolationKey: String) {
        self.build = build
        self.isolationKey = isolationKey
    }
}

/// The engines shipped inside this app: the current engine and the previous
/// engine kept beside it. An app update moves the old current engine into
/// `previous`, so a daemon that has not updated yet still has an exact match.
public struct RemoteEngineRegistry: Equatable, Sendable {
    public let current: RemoteMirrorEngine
    public let previous: [RemoteMirrorEngine]

    public init(current: RemoteMirrorEngine, previous: [RemoteMirrorEngine] = []) {
        self.current = current
        var seen: Set<RemoteEngineBuild> = [current.build]
        var retained: [RemoteMirrorEngine] = []
        retained.reserveCapacity(previous.count)
        for engine in previous where seen.insert(engine.build).inserted {
            retained.append(engine)
        }
        self.previous = retained
    }

    /// The engine whose build matches exactly. The current engine wins when an
    /// identifier appears twice; otherwise the first previous engine wins.
    public func engine(for build: RemoteEngineBuild) -> RemoteMirrorEngine? {
        if build == current.build { return current }
        return previous.first { $0.build == build }
    }

    public var previousBuilds: [RemoteEngineBuild] {
        previous.map(\.build)
    }
}

/// A named action offered while a daemon runs an engine the app does not ship.
/// Neither choice ends a session automatically; keeping plain text is the
/// default because it changes nothing on the remote machine.
public enum RemoteVersionChoice: Equatable, Sendable, CaseIterable {
    case keepPlainText
    case installMatchingDaemon

    public var title: String {
        switch self {
        case .keepPlainText: "Keep using plain text"
        case .installMatchingDaemon: "Install the matching daemon"
        }
    }

    public var detail: String {
        switch self {
        case .keepPlainText:
            "Control and plain text keep working. Nothing on that machine changes."
        case .installMatchingDaemon:
            "Installs this app's daemon on that machine. Restarting a running daemon can end its sessions."
        }
    }

    /// Installing replaces the remote daemon, which may end sessions that are
    /// running there. Keeping plain text never does.
    public var mayEndRemoteSessions: Bool {
        self == .installMatchingDaemon
    }
}

public struct RemoteVersionChoiceOption: Equatable, Sendable {
    public let choice: RemoteVersionChoice
    public let title: String
    public let detail: String
    public let mayEndRemoteSessions: Bool

    public init(choice: RemoteVersionChoice) {
        self.choice = choice
        self.title = choice.title
        self.detail = choice.detail
        self.mayEndRemoteSessions = choice.mayEndRemoteSessions
    }
}

/// Explains why a daemon cannot open a terminal stream. The session itself
/// keeps running on that machine; this is not a disconnect.
public struct RemoteVersionFallback: Equatable, Sendable {
    public let machine: RemoteSSHHost
    public let daemonBuild: RemoteEngineBuild
    public let bundledCurrent: RemoteEngineBuild
    public let bundledPrevious: [RemoteEngineBuild]

    public init(
        machine: RemoteSSHHost,
        daemonBuild: RemoteEngineBuild,
        bundledCurrent: RemoteEngineBuild,
        bundledPrevious: [RemoteEngineBuild] = []
    ) {
        self.machine = machine
        self.daemonBuild = daemonBuild
        self.bundledCurrent = bundledCurrent
        self.bundledPrevious = bundledPrevious
    }

    public var title: String {
        "This machine runs a different terminal engine"
    }

    public var message: String {
        let kept = "Its sessions keep running there; this window keeps control and plain text."
        if bundledPrevious.isEmpty {
            return "\(machine) runs \(daemonBuild), which this app does not bundle. " + kept
        }
        return "\(machine) runs \(daemonBuild), which this app does not bundle. " + kept
    }

    /// Keeping plain text is first so the default changes nothing on the remote
    /// machine. Installing is the only choice that may end remote sessions.
    public var options: [RemoteVersionChoiceOption] {
        [.init(choice: .keepPlainText), .init(choice: .installMatchingDaemon)]
    }

    public var defaultChoice: RemoteVersionChoice { .keepPlainText }
}

/// What a pane should use for one daemon's engine. Every case keeps the remote
/// session alive; none is a disconnect or a request to end sessions.
public enum RemoteMirrorChoice: Equatable, Sendable {
    /// The daemon matches the engine this app ships.
    case current(RemoteMirrorEngine)
    /// The daemon matches the previous engine kept beside the current one. The
    /// engine is loaded from its own isolated image, so its snapshots are
    /// decoded by the same build that produced them.
    case previous(RemoteMirrorEngine)
    /// No bundled engine matches. Control requests and plain-text reads still
    /// work; a terminal stream is not opened. A named update choice is offered.
    case plainText(RemoteVersionFallback)

    public var engine: RemoteMirrorEngine? {
        switch self {
        case .current(let engine), .previous(let engine): engine
        case .plainText: nil
        }
    }

    /// Only an exact engine match may open a terminal stream or decode a
    /// snapshot.
    public var allowsTerminalStream: Bool {
        engine != nil
    }

    /// Connection-level control, including `pane.read`, works in every case.
    public var allowsControl: Bool { true }

    public var fallback: RemoteVersionFallback? {
        if case .plainText(let fallback) = self { return fallback }
        return nil
    }

    /// A version mismatch never ends a session by itself.
    public var endsSessions: Bool { false }
}

/// The host seam: it owns the bundled engine images and loads one on demand.
/// The bridge never guesses; a missing, mismatched or wrong-isolation handle
/// falls back to control and plain text.
@MainActor
public protocol RemoteMirrorEngineHost: AnyObject {
    func engineRegistry() -> RemoteEngineRegistry
    func loadMirrorEngine(_ engine: RemoteMirrorEngine) -> RemoteMirrorEngineHandle?
}

/// Resolves a remote daemon's engine build to the current engine, the retained
/// previous engine, or a control/plain-text fallback.
///
/// This is the P17.6 decision: an app update keeps the previous mirror engine
/// bundled in isolation, so a machine still running the previous release
/// attaches with that engine instead of being stranded. If the app cannot load
/// an exact engine image, the remote session is not ended; it stays reachable
/// through control and plain text while the user decides whether to install the
/// matching daemon.
@MainActor
public final class RemoteVersionBridge {
    private let host: RemoteMirrorEngineHost

    public init(host: RemoteMirrorEngineHost) {
        self.host = host
    }

    public func resolve(
        machine: RemoteSSHHost,
        daemonBuild: RemoteEngineBuild
    ) -> RemoteMirrorChoice {
        let registry = host.engineRegistry()
        guard let engine = registry.engine(for: daemonBuild) else {
            return .plainText(
                RemoteVersionFallback(
                    machine: machine,
                    daemonBuild: daemonBuild,
                    bundledCurrent: registry.current.build,
                    bundledPrevious: registry.previousBuilds
                )
            )
        }

        // The host must load exactly the requested image. A handle for another
        // build or another isolation slot is never used to decode this daemon.
        guard let handle = host.loadMirrorEngine(engine),
              handle.build == engine.build,
              handle.isolationKey == engine.isolationKey
        else {
            return .plainText(
                RemoteVersionFallback(
                    machine: machine,
                    daemonBuild: daemonBuild,
                    bundledCurrent: registry.current.build,
                    bundledPrevious: registry.previousBuilds
                )
            )
        }

        return engine.build == registry.current.build
            ? .current(engine)
            : .previous(engine)
    }
}
