import Foundation

/// Shared live update state for the app menu and General pane. One controller
/// owns the operation, and one model records the last completed check.
/// A build with no signed feed stays idle and says so.
@MainActor
public final class UpdateStatusModel: ObservableObject {
    public static let shared = UpdateStatusModel()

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
    @Published public private(set) var channel: UpdateChannel
    @Published public private(set) var isConfigured = false

    public let currentVersion: String

    private let defaults: UserDefaults
    private let controllerFactory: ((UpdateChannel) -> UpdateController?)?
    private var controller: UpdateController?
    private var pendingChannel: UpdateChannel?
    private var completion: ((UpdateController.State) -> Void)?

    public convenience init(
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        channel: UpdateChannel = .stable
    ) {
        let factory: (UpdateChannel) -> UpdateController? = { nextChannel in
            Self.makeController(channel: nextChannel, bundle: bundle)
        }
        self.init(
            defaults: defaults,
            currentVersion: Self.version(in: bundle),
            channel: channel,
            controller: factory(channel),
            controllerFactory: factory
        )
    }

    init(
        defaults: UserDefaults,
        currentVersion: String,
        channel: UpdateChannel = .stable,
        controller: UpdateController?,
        controllerFactory: ((UpdateChannel) -> UpdateController?)? = nil
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.channel = channel
        self.controllerFactory = controllerFactory
        self.lastCheckedAt = defaults.object(forKey: Self.lastCheckedKey) as? Date
        installController(controller)
    }

    /// Apply a live `updates.channel` change without waiting for a relaunch.
    /// If an update check or install is currently in flight, the channel change
    /// is queued and applied as soon as the active operation finishes.
    public func setChannel(_ next: UpdateChannel) {
        if isBusy {
            pendingChannel = next == channel ? nil : next
            return
        }
        pendingChannel = nil
        guard next != channel else { return }
        applyChannel(next)
    }

    private func applyChannel(_ next: UpdateChannel) {
        channel = next
        state = .idle
        if let controllerFactory {
            installController(controllerFactory(next))
        }
    }

    private func installController(_ next: UpdateController?) {
        controller = next
        isConfigured = next != nil
        next?.onStateChange = { [weak self] state in
            self?.receive(state)
        }
    }

    private static func makeController(
        channel: UpdateChannel,
        bundle: Bundle
    ) -> UpdateController? {
        guard let configuration = UpdateConfiguration.current(for: channel, bundle: bundle),
              let identity = try? UpdateBundleIdentity.read(from: bundle.bundleURL)
        else {
            return nil
        }
        return UpdateController(
            configuration: configuration,
            currentBundleURL: bundle.bundleURL,
            current: identity,
            channel: channel
        )
    }

    private func receive(_ state: UpdateController.State) {
        let wasChecking = self.state == .checking
        self.state = state
        if wasChecking, Self.completesCheck(state) {
            recordCheck()
        }
        // Only the entry point that started an operation receives its result.
        // Clear before calling it: a menu alert may start the install.
        guard controller?.isBusy == false else { return }
        let callback = completion
        completion = nil
        callback?(state)
        if let pending = pendingChannel {
            pendingChannel = nil
            if pending != channel {
                applyChannel(pending)
            }
        }
    }

    /// Reads a date written by an earlier check, including one started from
    /// the app menu.
    public func refreshLastChecked() {
        lastCheckedAt = defaults.object(forKey: Self.lastCheckedKey) as? Date
    }

    public func check() {
        check(onCompletion: nil)
    }

    func check(onCompletion: ((UpdateController.State) -> Void)?) {
        guard let controller, !controller.isBusy else { return }
        completion = onCompletion
        controller.checkForUpdates()
    }

    public func install() {
        guard case let .available(manifest) = state else { return }
        install(manifest, onCompletion: nil)
    }

    func install(
        _ manifest: UpdateFeed.Manifest,
        onCompletion: ((UpdateController.State) -> Void)?
    ) {
        guard let controller, !controller.isBusy else { return }
        completion = onCompletion
        controller.downloadAndInstall(manifest)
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
