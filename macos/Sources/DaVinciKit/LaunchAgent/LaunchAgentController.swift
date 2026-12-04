import Foundation

public enum LaunchAgentState: Equatable, Sendable {
    case idle
    case disabled
    case registered
    case requiresApproval
    case failed(LaunchAgentError)
}

/// Owns the one registration the app makes. It repairs a registration whose
/// bundle path or program identity changed, and it never ends a daemon that
/// the user did not ask to stop.
///
/// The app calls this on one serial background queue: registration reads and
/// writes small files, which must not block the main thread. The mutable
/// state is therefore only touched by that queue.
public final class LaunchAgentController: @unchecked Sendable {
    public private(set) var state: LaunchAgentState = .idle
    public private(set) var lastWarning: LaunchAgentError?

    private let bundle: LaunchAgentBundle
    private let service: LaunchAgentService
    private let records: LaunchAgentRecordStore

    public init(
        bundle: LaunchAgentBundle,
        service: LaunchAgentService,
        records: LaunchAgentRecordStore
    ) {
        self.bundle = bundle
        self.service = service
        self.records = records
    }

    /// Returns nil when this process is not a release app bundle. The
    /// development loop starts its daemon directly and must stay isolated.
    public static func standard(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LaunchAgentController? {
        guard let installed = LaunchAgentBundle.current(
            bundle: bundle,
            environment: environment
        ) else {
            return nil
        }
        let service = SMAppServiceLaunchAgent(plistName: installed.manifest.plistName)
        let storage = FileLaunchAgentRecordStorage(
            url: installed.registrationRecordURL(environment: environment)
        )
        return LaunchAgentController(
            bundle: installed,
            service: service,
            records: LaunchAgentRecordStore(storage: storage)
        )
    }

    /// Reports whether registration points somewhere this bundle would replace.
    /// Reading the record and the program identity has no side effects, so the
    /// caller can defer the repair while sessions are live.
    public func replacementNeeded() -> Bool {
        do {
            let fingerprint = try bundle.fingerprint()
            guard let record = try records.load() else { return false }
            let pathChanged = record.bundlePath != bundle.bundleURL.path
            let programChanged = record.fingerprint != fingerprint
            let oldBundleMissing = !FileManager.default.fileExists(
                atPath: record.bundlePath
            )
            return pathChanged || programChanged || oldBundleMissing
        } catch {
            return false
        }
    }

    /// `allowReplacement` is false while the old daemon still owns sessions.
    /// Unregistering a running job ends it, so the stale record is left in
    /// place and a later call with permission performs the repair.
    @discardableResult
    public func ensureRegistered(allowReplacement: Bool = true) -> LaunchAgentState {
        lastWarning = nil
        do {
            _ = try bundle.loadDefinition()
            let fingerprint = try bundle.fingerprint()
            let record = try records.load()

            switch service.status() {
            case .enabled, .requiresApproval:
                try reconcile(
                    record: record,
                    fingerprint: fingerprint,
                    allowReplacement: allowReplacement
                )
            case .notRegistered, .notFound:
                try register(fingerprint: fingerprint)
            case .unknown:
                throw LaunchAgentError.serviceUnavailable
            }
        } catch let error as LaunchAgentError {
            state = .failed(error)
        } catch {
            state = .failed(.registrationFailed)
        }
        return state
    }

    /// Removes this bundle's login item. A missing or already-unregistered
    /// service is not an error; the record is still cleared.
    @discardableResult
    public func uninstall() -> LaunchAgentState {
        do {
            switch service.status() {
            case .enabled, .requiresApproval:
                try service.unregister()
            case .notRegistered, .notFound:
                break
            case .unknown:
                throw LaunchAgentError.serviceUnavailable
            }
            try records.remove()
            state = .disabled
        } catch let error as LaunchAgentError {
            state = .failed(error)
        } catch {
            state = .failed(.unregistrationFailed)
        }
        return state
    }

    private func reconcile(
        record: LaunchAgentRecord?,
        fingerprint: LaunchAgentFingerprint,
        allowReplacement: Bool
    ) throws {
        guard let record else {
            // launchd already has an enabled item, but this build has no
            // record (for example a user registered it by hand). Adopt it
            // rather than restarting the daemon on every app launch.
            try save(fingerprint: fingerprint)
            state = service.status() == .requiresApproval ? .requiresApproval : .registered
            return
        }

        let pathChanged = record.bundlePath != bundle.bundleURL.path
        let programChanged = record.fingerprint != fingerprint
        let oldBundleMissing = !FileManager.default.fileExists(
            atPath: record.bundlePath
        )
        guard pathChanged || programChanged || oldBundleMissing else {
            state = service.status() == .requiresApproval ? .requiresApproval : .registered
            return
        }
        guard allowReplacement else {
            // Keep the running job and its sessions. The stale record makes the
            // next permitted call repair the registration instead of adopting it.
            state = service.status() == .requiresApproval ? .requiresApproval : .registered
            return
        }

        // The old job may still point at the previous bundle after a move,
        // reinstall or in-place update. Drop it before registering the current
        // program; P0.7 found that register alone can leave a stale job.
        do {
            try service.unregister()
        } catch {
            throw LaunchAgentError.unregistrationFailed
        }
        try register(fingerprint: fingerprint)
    }

    private func register(fingerprint: LaunchAgentFingerprint) throws {
        do {
            try service.register()
        } catch {
            throw LaunchAgentError.registrationFailed
        }
        try save(fingerprint: fingerprint)
        switch service.status() {
        case .enabled:
            state = .registered
        case .requiresApproval:
            state = .requiresApproval
        case .notRegistered, .notFound:
            throw LaunchAgentError.registrationFailed
        case .unknown:
            throw LaunchAgentError.serviceUnavailable
        }
    }

    private func save(fingerprint: LaunchAgentFingerprint) throws {
        let record = LaunchAgentRecord(
            bundlePath: bundle.bundleURL.path,
            fingerprint: fingerprint
        )
        do {
            try records.save(record)
        } catch {
            // Registration succeeded; a lost record only means the next launch
            // re-adopts an enabled item instead of repairing it by path.
            lastWarning = .recordWriteFailed
        }
    }
}
