import Foundation

/// The General pane's live view of the update check. It owns one
/// `UpdateController` and writes the time of the last completed check to the
/// user defaults, so the pane reports a real "Last checked" line after a
/// relaunch. A build with no signed feed stays idle and says so.
@MainActor
public final class UpdateStatusModel: ObservableObject {
    /// The defaults key for the last completed check, menu or pane.
    public static let lastCheckedKey = "DVLastUpdateCheckDate"

    public enum Badge: Equatable, Sendable {
        case none
        case checking
        case upToDate
        case available
        case failed
    }

    @Published public private(set) var state: UpdateController.State = .idle
    @Published public private(set) var lastCheckedAt: Date?

    public let isConfigured: Bool
    public let currentVersion: String

    private let defaults: UserDefaults
    private var controller: UpdateController?
    private var presenter: ((UpdateController.State) -> Void)?

    public static let shared = UpdateStatusModel()

    public convenience init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.init(
            defaults: defaults,
            version: Self.version(in: bundle),
            configuration: UpdateConfiguration.current(bundle: bundle),
            identity: try? UpdateBundleIdentity.read(from: bundle.bundleURL),
            bundleURL: bundle.bundleURL,
            transport: URLSessionUpdateTransport()
        )
    }

    init(
        defaults: UserDefaults,
        version: String,
        configuration: UpdateConfiguration?,
        identity: UpdateBundleIdentity?,
        bundleURL: URL,
        transport: any UpdateTransport
    ) {
        self.defaults = defaults
        self.lastCheckedAt = defaults.object(forKey: Self.lastCheckedKey) as? Date
        self.currentVersion = version

        guard let configuration, let identity else {
            isConfigured = false
            return
        }
        isConfigured = true
        let controller = UpdateController(
            configuration: configuration,
            currentBundleURL: bundleURL,
            current: identity,
            transport: transport
        )
        controller.onStateChange = { [weak self] state in
            guard let self else { return }
            self.state = state
            if Self.completesCheck(state) {
                self.recordCheck()
            }
            self.presenter?(state)
        }
        self.controller = controller
    }

    /// Reads a date written by an earlier check, including one started from
    /// the app menu.
    public func refreshLastChecked() {
        lastCheckedAt = defaults.object(forKey: Self.lastCheckedKey) as? Date
    }

    public func check(presenting presenter: ((UpdateController.State) -> Void)? = nil) {
        guard isConfigured, let controller, !controller.isBusy else { return }
        self.presenter = presenter
        controller.checkForUpdates()
    }

    public func install(presenting presenter: ((UpdateController.State) -> Void)? = nil) {
        guard case let .available(manifest) = state else { return }
        self.presenter = presenter
        controller?.downloadAndInstall(manifest)
    }

    /// The status row's one trailing button: install when a release is ready,
    /// otherwise ask the feed again.
    public func performAction() {
        if case .available = state {
            install()
        } else {
            check()
        }
    }

    public var title: String {
        Self.title(for: state, version: currentVersion)
    }

    public func subtitle(now: Date = Date()) -> String {
        Self.subtitle(
            for: state,
            isConfigured: isConfigured,
            lastCheckedAt: lastCheckedAt,
            now: now
        )
    }

    public var badge: Badge {
        Self.badge(for: state)
    }

    public var actionTitle: String? {
        switch state {
        case .available: "Install Update\u{2026}"
        case .idle, .upToDate, .failed: "Check Now"
        case .checking, .downloading, .installing, .ready: nil
        }
    }

    public var isBusy: Bool { controller?.isBusy ?? false }
    public var isChecking: Bool {
        state == .checking || state == .downloading || state == .installing
    }

    public var canUseAction: Bool {
        guard isConfigured, !isChecking else { return false }
        if case .ready = state { return false }
        return true
    }

    private func recordCheck(at date: Date = Date()) {
        lastCheckedAt = date
        defaults.set(date, forKey: Self.lastCheckedKey)
    }

    private static func completesCheck(_ state: UpdateController.State) -> Bool {
        switch state {
        case .upToDate, .available, .failed: true
        case .idle, .checking, .downloading, .installing, .ready: false
        }
    }

    static func title(for state: UpdateController.State, version: String) -> String {
        switch state {
        case .idle:
            version.isEmpty ? "daVinci" : "daVinci \(version)"
        case .checking:
            "Checking for updates\u{2026}"
        case .upToDate:
            "daVinci is up to date"
        case let .available(manifest):
            "daVinci \(manifest.version) is available"
        case .downloading, .installing:
            "Installing the update\u{2026}"
        case .ready:
            "Update installed"
        case .failed:
            "Update check failed"
        }
    }

    static func subtitle(
        for state: UpdateController.State,
        isConfigured: Bool,
        lastCheckedAt: Date?,
        now: Date
    ) -> String {
        guard isConfigured else { return "This build has no signed update feed." }
        switch state {
        case .checking:
            return "Contacting the update server\u{2026}"
        case .downloading:
            return "Downloading the update\u{2026}"
        case .installing:
            return "Installing the update\u{2026}"
        case .ready:
            return "Relaunch daVinci to use the new version."
        case let .failed(message):
            return message
        case .idle, .upToDate, .available:
            return lastCheckedText(lastCheckedAt, now: now)
        }
    }

    static func lastCheckedText(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Not checked yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Last checked " + formatter.localizedString(for: date, relativeTo: now)
    }

    static func badge(for state: UpdateController.State) -> Badge {
        switch state {
        case .idle: .none
        case .checking, .downloading, .installing: .checking
        case .upToDate, .ready: .upToDate
        case .available: .available
        case .failed: .failed
        }
    }

    private static func version(in bundle: Bundle) -> String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}
