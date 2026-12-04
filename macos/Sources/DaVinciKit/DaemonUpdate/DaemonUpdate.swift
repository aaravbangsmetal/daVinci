import Foundation

/// A release version used only to explain the direction of a daemon change.
/// The daemon protocol does not carry a version, so the app derives this from
/// the release that shipped each image. A value that is not dotted numbers is
/// still a distinct build; it just has no ordering.
public struct DaemonVersion: Comparable, Equatable, Sendable {
    public let text: String
    public let components: [UInt64]

    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var components: [UInt64] = []
        components.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy(\.isNumber),
                  let value = UInt64(part)
            else {
                return nil
            }
            components.append(value)
        }
        self.text = text
        self.components = components
    }

    public static func < (lhs: DaemonVersion, rhs: DaemonVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    /// `1.2` and `1.2.0` name the same release even though their text differs.
    public static func == (lhs: DaemonVersion, rhs: DaemonVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return false }
        }
        return true
    }
}

/// One daemon image. The engine is the value the handshake compares before a
/// snapshot; the version only names the release that shipped the image.
public struct DaemonBuild: Equatable, Sendable {
    public let version: String
    public let engine: String

    public init(version: String, engine: String) {
        self.version = version
        self.engine = engine
    }

    public var parsedVersion: DaemonVersion? {
        DaemonVersion(version)
    }

    /// `self` is the bundled image, `other` is the running one.
    public func relation(to other: DaemonBuild) -> DaemonBuildRelation {
        if self == other { return .same }
        guard let bundled = parsedVersion, let running = other.parsedVersion else {
            return .differing
        }
        if bundled == running {
            // The version is the same; only a different engine makes it a
            // replacement, and that has no ordering.
            return engine == other.engine ? .same : .differing
        }
        return bundled > running ? .bundledNewer : .runningNewer
    }
}

public enum DaemonBuildRelation: Equatable, Sendable {
    case same
    case bundledNewer
    case runningNewer
    case differing
}

/// The update is a choice, not a background action. The default choice keeps
/// the running daemon and starts the bundled one only after the last session
/// has ended on its own.
public enum DaemonUpdateChoice: Equatable, Sendable, CaseIterable {
    case waitForSessions
    case endSessionsNow
    case keepRunning

    public var title: String {
        switch self {
        case .waitForSessions: "Update after sessions end"
        case .endSessionsNow: "Update now and end sessions"
        case .keepRunning: "Keep the running daemon"
        }
    }

    public var detail: String {
        switch self {
        case .waitForSessions:
            "Keeps the running daemon. The bundled daemon starts when no sessions remain."
        case .endSessionsNow:
            "Ends the running sessions, then starts the bundled daemon. This cannot be undone."
        case .keepRunning:
            "Does not update this launch. No session ends."
        }
    }

    public var isDestructive: Bool {
        self == .endSessionsNow
    }
}

public struct DaemonUpdateChoiceOption: Equatable, Sendable {
    public let choice: DaemonUpdateChoice
    public let title: String
    public let detail: String
    public let isDestructive: Bool

    public init(choice: DaemonUpdateChoice) {
        self.choice = choice
        self.title = choice.title
        self.detail = choice.detail
        self.isDestructive = choice.isDestructive
    }
}

/// Presented while a different daemon is waiting. It never ends a session by
/// itself; `endSessionsNow` is the only option that does, and it is named.
public struct DaemonUpdatePrompt: Equatable, Sendable {
    public let running: DaemonBuild
    public let bundled: DaemonBuild
    public let relation: DaemonBuildRelation
    public let sessions: Int

    public init(
        running: DaemonBuild,
        bundled: DaemonBuild,
        relation: DaemonBuildRelation,
        sessions: Int
    ) {
        self.running = running
        self.bundled = bundled
        self.relation = relation
        self.sessions = max(0, sessions)
    }

    public var title: String {
        switch relation {
        case .bundledNewer:
            "A newer daemon is ready"
        case .runningNewer:
            "The running daemon is newer than this app"
        case .same, .differing:
            "The running daemon is a different build"
        }
    }

    public var message: String {
        let kept =
            "The running daemon keeps its sessions. The bundled daemon starts after they end."
        switch relation {
        case .bundledNewer:
            return "This app includes a newer daemon. " + kept
        case .runningNewer:
            return "This app is older than the running daemon. " + kept
        case .same, .differing:
            return kept
        }
    }

    public var options: [DaemonUpdateChoiceOption] {
        DaemonUpdateChoice.allCases.map(DaemonUpdateChoiceOption.init(choice:))
    }

    public func withSessions(_ count: Int) -> DaemonUpdatePrompt {
        DaemonUpdatePrompt(
            running: running,
            bundled: bundled,
            relation: relation,
            sessions: count
        )
    }
}

public enum DaemonUpdateFailure: Equatable, Sendable {
    case bundledDaemonMissing
    case replacementFailed
    case replacementMismatch

    public var code: String {
        switch self {
        case .bundledDaemonMissing: "bundled_daemon_missing"
        case .replacementFailed: "replacement_failed"
        case .replacementMismatch: "replacement_mismatch"
        }
    }
}

public enum DaemonUpdatePhase: Equatable, Sendable {
    case idle
    /// The running daemon is the bundled build.
    case current
    /// A different build is waiting for live sessions to end. Nothing ended.
    case pending(DaemonUpdatePrompt)
    case replacing
    /// The bundled build is now running.
    case updated
    /// The user chose to keep the running daemon for this launch.
    case kept
    case failed(DaemonUpdateFailure)
}

/// The app's only daemon-update operations. The concrete adapter reads the
/// launch-agent record and the daemon's live pane count; tests script it.
@MainActor
public protocol DaemonUpdateHost: AnyObject {
    /// The image that is running now, or nil when no daemon is listening.
    func runningDaemon() -> DaemonBuild?
    /// The image shipped inside this app bundle.
    func bundledDaemon() -> DaemonBuild?
    /// Live panes or sessions owned by the running daemon.
    func liveSessionCount() -> Int
    /// Replace the running image with the bundled one. `endingSessions` is true
    /// only for a named destructive choice; the host must refuse otherwise.
    func replaceRunningDaemon(endingSessions: Bool) throws -> DaemonBuild
}

/// Decides when the bundled daemon may replace the running one.
///
/// The default is deliberately passive: a different build with live sessions
/// is only recorded as pending. The bundled daemon starts after the last
/// session ends, which cannot end work because nothing is left. The only path
/// that ends live sessions is the explicitly destructive `endSessionsNow`
/// choice. A launch-agent repair uses the same gate, because unregistering a
/// running job also ends its sessions.
@MainActor
public final class DaemonUpdateCoordinator {
    public private(set) var phase: DaemonUpdatePhase = .idle
    public var onPhaseChange: ((DaemonUpdatePhase) -> Void)?

    private let host: DaemonUpdateHost

    public init(host: DaemonUpdateHost) {
        self.host = host
    }

    public var pendingUpdate: DaemonUpdatePrompt? {
        if case .pending(let prompt) = phase { return prompt }
        return nil
    }

    /// Compare once at app launch, before any window tries to attach.
    public func evaluate() {
        guard phase == .idle else { return }

        guard let bundled = host.bundledDaemon() else {
            fail(.bundledDaemonMissing)
            return
        }

        guard let running = host.runningDaemon() else {
            replace(with: bundled, endingSessions: false)
            return
        }

        let relation = bundled.relation(to: running)
        guard relation != .same else {
            setPhase(.current)
            return
        }

        let sessions = max(0, host.liveSessionCount())
        guard sessions == 0 else {
            present(bundled: bundled, running: running, relation: relation, sessions: sessions)
            return
        }
        replace(with: bundled, endingSessions: false)
    }

    /// Only a pending prompt can be answered. Waiting is already the default,
    /// so it leaves the prompt in place without starting anything.
    public func choose(_ choice: DaemonUpdateChoice) {
        guard case .pending(let prompt) = phase else { return }

        switch choice {
        case .waitForSessions:
            break
        case .endSessionsNow:
            replace(with: prompt.bundled, endingSessions: true)
        case .keepRunning:
            setPhase(.kept)
        }
    }

    /// Call when the daemon reports a session count change. Reaching zero is
    /// safe: the replacement cannot end work that no longer exists.
    public func sessionsChanged(to count: Int) {
        guard case .pending(let prompt) = phase else { return }
        let sessions = max(0, count)
        guard sessions == 0 else {
            setPhase(.pending(prompt.withSessions(sessions)))
            return
        }
        replace(with: prompt.bundled, endingSessions: false)
    }

    public func sessionEnded() {
        sessionsChanged(to: host.liveSessionCount())
    }

    private func present(
        bundled: DaemonBuild,
        running: DaemonBuild,
        relation: DaemonBuildRelation,
        sessions: Int
    ) {
        let prompt = DaemonUpdatePrompt(
            running: running,
            bundled: bundled,
            relation: relation,
            sessions: sessions
        )
        setPhase(.pending(prompt))
    }

    private func replace(with bundled: DaemonBuild, endingSessions: Bool) {
        // Re-check immediately before acting. A session may have appeared after
        // the count that led here, and an automatic replacement must never take
        // the destructive path to compensate.
        let sessions = max(0, host.liveSessionCount())
        if !endingSessions && sessions > 0 {
            let running = host.runningDaemon() ?? bundled
            present(
                bundled: bundled,
                running: running,
                relation: bundled.relation(to: running),
                sessions: sessions
            )
            return
        }

        setPhase(.replacing)
        do {
            let installed = try host.replaceRunningDaemon(endingSessions: endingSessions)
            guard installed == bundled else {
                fail(.replacementMismatch)
                return
            }
            setPhase(.updated)
        } catch {
            fail(.replacementFailed)
        }
    }

    private func fail(_ failure: DaemonUpdateFailure) {
        setPhase(.failed(failure))
    }

    private func setPhase(_ next: DaemonUpdatePhase) {
        guard phase != next else { return }
        phase = next
        onPhaseChange?(next)
    }
}
