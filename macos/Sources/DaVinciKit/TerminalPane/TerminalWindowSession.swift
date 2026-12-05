import AppKit
import CDavinci
import Foundation

/// Resolves the local daemon socket and starts the bundled daemon when it is
/// not running. The launch agent is the installed path, but a direct start is
/// always allowed so development and first run never depend on it.
public enum TerminalDaemonLocator {
    public static var defaultSocketPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/Application Support/daVinci/run/davincid.sock")
            .path
    }

    public static func candidates(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var result: [String] = []
        if let custom = environment["DAVINCI_SOCKET"], !custom.isEmpty {
            result.append(custom)
        }
        if !result.contains(defaultSocketPath) {
            result.append(defaultSocketPath)
        }
        return result
    }

    public static func selectedSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        for candidate in candidates(environment: environment)
        where FileManager.default.fileExists(atPath: candidate) {
            return candidate
        }
        return defaultSocketPath
    }

    public static func daemonExecutable() -> URL? {
        if let custom = ProcessInfo.processInfo.environment["DAVINCI_DAEMON"],
           !custom.isEmpty,
           FileManager.default.isExecutableFile(atPath: custom) {
            return URL(fileURLWithPath: custom)
        }
        if let directory = Bundle.main.executableURL?.deletingLastPathComponent() {
            let sibling = directory.appendingPathComponent("davincid")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("zig-out/bin/davincid")
        if FileManager.default.isExecutableFile(atPath: local.path) {
            return local
        }
        return nil
    }

    /// Starts the daemon and waits briefly for its socket. The daemon owns the
    /// child process; this app never waits for it after launch.
    public static func ensureDaemon(at path: String) throws {
        if FileManager.default.fileExists(atPath: path) { return }
        guard let executable = daemonExecutable() else { throw LocatorError.daemonMissing }
        let process = Process()
        process.executableURL = executable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: path) { return }
            usleep(50_000)
        }
        throw LocatorError.startTimeout
    }

    public enum LocatorError: Error, Sendable {
        case daemonMissing
        case startTimeout
    }
}

/// Owns one window's tab strip, its attached terminal panes and the daemon
/// control calls that create, close and reorder tabs.
///
/// Each tab gets its own streaming client because the C client owns one pane
/// subscription per handle. Control requests use short-lived sockets, so the
/// first pane may share the control client without blocking tab commands.
/// Closing a tab ends this app's subscription only; the daemon decides how
/// long the program keeps running, and this class never kills a child.
@MainActor
public final class TerminalWindowSession {
    /// Which daemon this window drives. A remote window still speaks the same
    /// protocol; only the bytes between this Mac and the daemon travel through
    /// SSH and `davincid bridge` instead of a local Unix socket.
    public enum Endpoint: Equatable, Sendable {
        case local
        case remote(MachineHost)
    }

    public let containerView: NSView
    public let contentView: NSView = PaneContentView(frame: .zero)
    public let tabStripView = TabStripView(frame: .zero)
    public let overlay = TerminalStatusOverlay()
    public let firstRunView = FirstRunView()
    public let paneView: TerminalPaneView
    public let client: DavinciClient
    public let endpoint: Endpoint
    /// Reports the machine state the title should show. A version mismatch is
    /// a reachable machine, so it stays connected instead of looking offline.
    public var onConnectionStateChange: ((MachineConnectionState) -> Void)?

    /// True once the first `window.list` round trip has produced a window.
    public private(set) var isReady = false
    /// The daemon tabs currently shown, in daemon order.
    public private(set) var tabs: [TerminalTab] = []
    public private(set) var selectedTabIndex = 0
    public var tabCount: Int { tabs.count }

    public var selectedPaneID: String? {
        guard tabs.indices.contains(selectedTabIndex) else { return nil }
        return tabs[selectedTabIndex].paneID
    }

    public var selectedPaneView: TerminalPaneView? {
        guard let paneID = selectedPaneID else { return nil }
        return paneViews[paneID]
    }

    /// Called after any model or selection change. Tests use it to wait for
    /// an asynchronous daemon response without polling private state.
    public var onUpdate: (() -> Void)?

    private let socketPath: String?
    private weak var window: NSWindow?
    private let setupQueue = DispatchQueue(label: "davinci.terminal-setup", qos: .userInitiated)
    private let controlQueue = DispatchQueue(label: "davinci.terminal-control", qos: .userInitiated)
    private var started = false
    private var connectedSocketPath: String?
    private var daemonWindowID: String?
    private var daemonRevision: UInt64 = 0
    private var paneViews: [String: TerminalPaneView] = [:]
    private var primaryViewAssigned = false
    private var config: AppConfig?
    private var theme: SystemTheme?

    public init(endpoint: Endpoint = .local, socketPath: String? = nil) throws {
        let client = try DavinciClient(onWake: {})
        self.client = client
        self.endpoint = endpoint
        self.socketPath = socketPath
        self.paneView = TerminalPaneView(client: client)
        let container = TabbedTerminalContainerView(
            header: tabStripView,
            body: contentView,
            overlay: overlay,
            firstRun: firstRunView
        )
        self.containerView = container

        paneView.frame = contentView.bounds
        paneView.autoresizingMask = [.width, .height]
        contentView.addSubview(paneView)
        firstRunView.isHidden = true

        client.setWakeHandler { [weak self] in self?.refreshAll() }
        paneView.onError = { [weak self] error in
            self?.onConnectionStateChange?(.disconnected(reason: .network))
            self?.presentFailure(.interrupted(detail: TerminalWindowSession.describe(error)))
        }
        overlay.onAction = { [weak self] in self?.start() }

        tabStripView.reservedTrailing = TabStripMetrics.newTabControlWidth
        tabStripView.onSelect = { [weak self] index in self?.selectTab(at: index) }
        tabStripView.onClose = { [weak self] index in self?.requestCloseTab(at: index) }
        tabStripView.onNewTab = { [weak self] in self?.newTab() }
        tabStripView.onMove = { [weak self] from, to in self?.moveTab(from: from, to: to) }
        tabStripView.onRename = { [weak self] index, name in
            self?.renameTab(at: index, to: name)
        }
    }

    public func attach(to window: NSWindow) {
        self.window = window
        containerView.frame = window.contentLayoutRect
        window.contentView = containerView
        containerView.layoutSubtreeIfNeeded()
    }

    /// Show the first-run explanation instead of connecting straight away. The
    /// one button starts a shell; it is the only choice on a cold launch.
    public func showFirstRun(onStart: @escaping () -> Void) {
        firstRunView.onStart = onStart
        firstRunView.show()
    }

    /// Reachable from a test hook and from a remote connection failure. The
    /// overlay keeps its Retry action bound to a fresh `start()`.
    public func presentFailure(_ failure: TerminalFailure) {
        overlay.show(
            title: failure.title,
            detail: failure.detail,
            actionTitle: failure.actionTitle
        )
        overlay.actionButton.setAccessibilityHelp(failure.accessibilityHelp)
    }

    /// Apply the terminal font and palette from `config.toml` to every live
    /// pane and remember it for tabs opened later.
    public func apply(config: AppConfig, theme: SystemTheme) {
        self.config = config
        self.theme = theme
        applyAppearance(to: paneView)
        for view in paneViews.values where view !== paneView {
            applyAppearance(to: view)
        }
    }

    public func apply(theme: SystemTheme) {
        self.theme = theme
        applyAppearance(to: paneView)
        for view in paneViews.values where view !== paneView {
            applyAppearance(to: view)
        }
    }

    private func applyAppearance(to view: TerminalPaneView) {
        let dark = theme == .dark
        if let config {
            view.apply(
                fontFamily: config.terminalFontFamily,
                fontSize: config.terminalFontSize,
                theme: dark ? .dark : .light
            )
        } else {
            view.apply(theme: dark ? .dark : .light)
        }
    }

    public func start() {
        guard !started else { return }
        started = true
        firstRunView.hide()
        switch endpoint {
        case .local:
            overlay.show(title: "Connecting to the daemon", detail: "Starting your shell…")
        case .remote:
            overlay.show(title: "Connecting to the machine", detail: "Opening a terminal over SSH…")
        }
        let client = self.client
        let endpoint = self.endpoint
        let path: String?
        switch endpoint {
        case .local:
            path = socketPath ?? TerminalDaemonLocator.selectedSocketPath()
        case .remote:
            path = nil
        }
        connectedSocketPath = path

        setupQueue.async { [weak self] in
            let result = Self.prepare(
                client: client,
                endpoint: endpoint,
                socketPath: path
            )
            Task { @MainActor in
                self?.apply(result)
            }
        }
    }

    private func apply(_ result: SetupResult) {
        started = false
        switch result {
        case let .ready(layout):
            isReady = true
            applyLayout(layout, selectLast: false)
            onConnectionStateChange?(.connected)
        case let .failure(failure):
            let presented = failure.terminalFailure
            FileHandle.standardError.write(
                Data("daVinci: terminal setup failed: \(presented.title) — \(presented.detail)\n".utf8)
            )
            if case .versionMismatch = failure {
                // The machine answered; only the engine differs.
                onConnectionStateChange?(.connected)
            } else {
                onConnectionStateChange?(.disconnected(reason: .network))
            }
            presentFailure(presented)
        }
    }

    // MARK: - Tabs

    public func newTab() {
        guard isReady else {
            if !started { start() }
            return
        }
        guard let windowID = daemonWindowID else {
            createWindowWithTab()
            return
        }
        let client = self.client
        let index = tabs.count
        controlQueue.async { [weak self] in
            let outcome = Self.createTab(client: client, windowID: windowID, index: index)
            Task { @MainActor in self?.applyCreate(outcome) }
        }
    }

    public func closeSelectedTab() {
        guard tabs.indices.contains(selectedTabIndex) else { return }
        requestClose(tab: tabs[selectedTabIndex])
    }

    public func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectedTabIndex = index
        showSelectedTab(focus: true)
    }

    public func selectNextTab() {
        guard !tabs.isEmpty else { return }
        selectedTabIndex = (selectedTabIndex + 1) % tabs.count
        showSelectedTab(focus: true)
    }

    public func selectPreviousTab() {
        guard !tabs.isEmpty else { return }
        selectedTabIndex = (selectedTabIndex - 1 + tabs.count) % tabs.count
        showSelectedTab(focus: true)
    }

    public func moveTab(from source: Int, to destination: Int) {
        guard tabs.indices.contains(source),
              let windowID = daemonWindowID
        else { return }
        let clamped = min(max(0, destination), max(0, tabs.count - 1))
        guard clamped != source else { return }
        let tab = tabs[source]
        let revision = daemonRevision
        let client = self.client
        controlQueue.async { [weak self] in
            let outcome = Self.moveTab(
                client: client,
                tabID: tab.daemonTabID,
                windowID: windowID,
                index: clamped,
                revision: revision
            )
            Task { @MainActor in
                self?.applyMove(
                    daemonTabID: tab.daemonTabID,
                    destination: clamped,
                    outcome: outcome
                )
            }
        }
    }

    private func requestCloseTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        requestClose(tab: tabs[index])
    }

    private func requestClose(tab: TerminalTab) {
        let revision = daemonRevision
        let client = self.client
        controlQueue.async { [weak self] in
            let outcome = Self.closeTab(
                client: client,
                tabID: tab.daemonTabID,
                revision: revision
            )
            Task { @MainActor in
                self?.applyClose(daemonTabID: tab.daemonTabID, outcome: outcome)
            }
        }
    }

    private func renameTab(at index: Int, to name: String?) {
        guard tabs.indices.contains(index) else { return }
        tabs[index].tab.title.rename(name)
        reloadStrip()
    }

    private func createWindowWithTab() {
        let client = self.client
        controlQueue.async { [weak self] in
            let outcome = Self.createWindow(client: client)
            Task { @MainActor in self?.applyCreatedWindow(outcome) }
        }
    }

    // MARK: - Applying daemon results

    private func applyLayout(_ layout: DaemonTabLayout, selectLast: Bool) {
        daemonWindowID = layout.windowID
        daemonRevision = layout.revision
        let previousSelection = selectedPaneID
        tabs = layout.tabs
        if selectLast {
            selectedTabIndex = max(0, tabs.count - 1)
        } else if let previousSelection,
                  let index = tabs.firstIndex(where: { $0.paneID == previousSelection })
        {
            selectedTabIndex = index
        } else {
            selectedTabIndex = 0
        }
        pruneDetachedViews()
        showSelectedTab(focus: true)
    }

    private func applyCreate(_ outcome: CreateOutcome) {
        switch outcome {
        case let .created(tab, revision):
            daemonRevision = revision
            if let index = tabs.firstIndex(where: { $0.daemonTabID == tab.daemonTabID }) {
                tabs[index] = tab
                selectedTabIndex = index
            } else {
                tabs.append(tab)
                selectedTabIndex = tabs.count - 1
            }
            showSelectedTab(focus: true)
        case let .failed(failure):
            handle(failure)
        }
    }

    private func applyCreatedWindow(_ outcome: LayoutOutcome) {
        switch outcome {
        case let .layout(layout):
            isReady = true
            applyLayout(layout, selectLast: true)
        case let .failed(failure):
            handle(failure)
        }
    }

    private func applyClose(daemonTabID: String, outcome: CloseOutcome) {
        switch outcome {
        case let .closed(revision):
            daemonRevision = revision
            guard let index = tabs.firstIndex(where: { $0.daemonTabID == daemonTabID }) else {
                return
            }
            let paneID = tabs[index].paneID
            detachView(paneID: paneID)
            tabs.remove(at: index)
            if tabs.isEmpty {
                daemonWindowID = nil
                selectedTabIndex = 0
                reloadStrip()
                showEmptyState()
                notifyUpdate()
                return
            }
            if index < selectedTabIndex {
                selectedTabIndex -= 1
            } else if index == selectedTabIndex {
                selectedTabIndex = min(index, tabs.count - 1)
            }
            showSelectedTab(focus: true)
        case let .failed(failure):
            handle(failure)
        }
    }

    private func applyMove(
        daemonTabID: String,
        destination: Int,
        outcome: MoveOutcome
    ) {
        switch outcome {
        case let .moved(revision):
            daemonRevision = revision
            let selectedID = tabs.indices.contains(selectedTabIndex)
                ? tabs[selectedTabIndex].daemonTabID
                : nil
            guard let source = tabs.firstIndex(where: { $0.daemonTabID == daemonTabID }) else {
                return
            }
            let tab = tabs.remove(at: source)
            tabs.insert(tab, at: min(max(0, destination), tabs.count))
            if let selectedID,
               let index = tabs.firstIndex(where: { $0.daemonTabID == selectedID })
            {
                selectedTabIndex = index
            } else {
                selectedTabIndex = min(selectedTabIndex, max(0, tabs.count - 1))
            }
            showSelectedTab(focus: false)
        case let .failed(failure):
            handle(failure)
        }
    }

    private func handle(_ failure: ControlFailure) {
        FileHandle.standardError.write(
            Data("daVinci: \(failure.title): \(failure.detail)\n".utf8)
        )
        if failure.code == "revision_conflict" {
            reloadFromDaemon()
            return
        }
        showError(title: failure.title, detail: failure.detail)
    }

    private func reloadFromDaemon() {
        guard let windowID = daemonWindowID else { return }
        let client = self.client
        let preferredPaneID = selectedPaneID
        controlQueue.async { [weak self] in
            let outcome = Self.loadLayout(
                client: client,
                preferredPaneID: preferredPaneID,
                preferredWindowID: windowID
            )
            Task { @MainActor in self?.applyReload(outcome) }
        }
    }

    private func applyReload(_ outcome: LayoutOutcome) {
        switch outcome {
        case let .layout(layout):
            applyLayout(layout, selectLast: false)
        case let .failed(failure):
            showError(title: failure.title, detail: failure.detail)
        }
    }

    // MARK: - Views

    private func showSelectedTab(focus: Bool) {
        guard tabs.indices.contains(selectedTabIndex) else {
            showEmptyState()
            return
        }
        let tab = tabs[selectedTabIndex]
        guard let selected = view(for: tab) else { return }
        overlay.hide()
        for (paneID, view) in paneViews {
            view.isHidden = paneID != tab.paneID
        }
        selected.isHidden = false
        selected.frame = contentView.bounds
        selected.needsLayout = true
        selected.refresh()
        reloadStrip()
        if focus, window?.isKeyWindow != false {
            window?.makeFirstResponder(selected)
        }
        notifyUpdate()
    }

    private func view(for tab: TerminalTab) -> TerminalPaneView? {
        if let existing = paneViews[tab.paneID] {
            if existing.streamID == 0 {
                guard attach(existing, to: tab) else { return nil }
            }
            return existing
        }

        let view: TerminalPaneView
        if !primaryViewAssigned {
            primaryViewAssigned = true
            view = paneView
        } else {
            guard let paneClient = makePaneClient() else {
                onConnectionStateChange?(.disconnected(reason: .network))
                showError(
                    title: "The tab could not be opened",
                    detail: "The client library could not allocate a connection."
                )
                return nil
            }
            view = TerminalPaneView(client: paneClient)
            view.frame = contentView.bounds
            view.autoresizingMask = [.width, .height]
            contentView.addSubview(view)
        }

        view.onError = { [weak self] error in
            self?.reportPaneError(error)
        }
        applyAppearance(to: view)
        paneViews[tab.paneID] = view
        guard attach(view, to: tab) else { return nil }
        return view
    }

    private func makePaneClient() -> DavinciClient? {
        do {
            let paneClient = try DavinciClient(onWake: {})
            switch endpoint {
            case .local:
                guard let path = connectedSocketPath else { return nil }
                try paneClient.connect(socketPath: path)
            case let .remote(host):
                try paneClient.connectRemote(
                    destination: host.sshDestination,
                    port: host.port
                )
            }
            paneClient.setWakeHandler { [weak self] in self?.refreshAll() }
            return paneClient
        } catch {
            return nil
        }
    }

    private func reportPaneError(_ error: DavinciClientError) {
        onConnectionStateChange?(.disconnected(reason: .network))
        showError(
            title: "The terminal connection was interrupted",
            detail: TerminalWindowSession.describe(error)
        )
    }

    @discardableResult
    private func attach(_ view: TerminalPaneView, to tab: TerminalTab) -> Bool {
        do {
            let size = view.measuredViewSize()
            let stream = try view.client.attach(paneID: tab.paneID, size: size)
            view.begin(streamID: stream)
            return true
        } catch let error as DavinciClientError {
            showError(
                title: "The tab could not be attached",
                detail: TerminalWindowSession.describe(error)
            )
            return false
        } catch {
            showError(
                title: "The tab could not be attached",
                detail: "The daemon returned an invalid pane."
            )
            return false
        }
    }

    private func detachView(paneID: String) {
        guard let view = paneViews.removeValue(forKey: paneID) else { return }
        if view.streamID != 0 {
            try? view.client.detach(streamID: view.streamID)
        }
        view.removeFromSuperview()
        if view !== paneView {
            view.client.setWakeHandler {}
        }
    }

    private func pruneDetachedViews() {
        let live = Set(tabs.map(\.paneID))
        for paneID in Array(paneViews.keys) where !live.contains(paneID) {
            detachView(paneID: paneID)
        }
    }

    private func refreshAll() {
        for view in paneViews.values {
            view.refresh()
        }
        if paneViews.isEmpty {
            paneView.refresh()
        }
    }

    private func reloadStrip() {
        tabStripView.reload(
            items: tabs.map(\.stripItem),
            selectedIndex: selectedTabIndex
        )
    }

    private func showEmptyState() {
        paneView.isHidden = true
        for view in paneViews.values {
            view.isHidden = true
        }
        tabStripView.reload(items: [], selectedIndex: 0)
        overlay.onAction = { [weak self] in self?.newTab() }
        overlay.show(
            title: "No tabs",
            detail: "Press Command-T to open a terminal.",
            actionTitle: "New Tab"
        )
        notifyUpdate()
    }

    private func showError(title: String, detail: String) {
        overlay.onAction = nil
        overlay.show(title: title, detail: detail)
        notifyUpdate()
    }

    private func notifyUpdate() {
        onUpdate?()
    }

    // MARK: - Daemon preparation

    private enum SetupResult: Sendable {
        case ready(DaemonTabLayout)
        case failure(SetupFailure)
    }

    private enum SetupFailure: Sendable {
        case daemon(String)
        case unreachable(String)
        case versionMismatch(String)
        case unsupported(String)
        case invalidLayout(String)

        var title: String {
            switch self {
            case .daemon: return "The daemon is not available"
            case .unreachable: return "The machine could not be reached"
            case .versionMismatch: return "The daemon uses a different terminal engine"
            case .unsupported: return "The daemon cannot attach a terminal"
            case .invalidLayout: return "The daemon returned no terminal pane"
            }
        }

        var detail: String {
            switch self {
            case .daemon(let detail), .unreachable(let detail),
                 .versionMismatch(let detail), .unsupported(let detail),
                 .invalidLayout(let detail):
                return detail
            }
        }

        var isRetryable: Bool { true }

        var terminalFailure: TerminalFailure {
            switch self {
            case .daemon:
                return .daemonDown
            case .unreachable(let detail):
                return .remoteUnreachable(detail: detail)
            case .versionMismatch(let detail):
                return .versionMismatch(detail: detail)
            case .unsupported(let detail):
                return .unsupported(detail: detail)
            case .invalidLayout(let detail):
                return .invalidLayout(detail: detail)
            }
        }
    }

    private struct ControlFailure: Sendable {
        let title: String
        let detail: String
        let code: String?
    }

    private enum CreateOutcome: Sendable {
        case created(TerminalTab, revision: UInt64)
        case failed(ControlFailure)
    }

    private enum CloseOutcome: Sendable {
        case closed(revision: UInt64)
        case failed(ControlFailure)
    }

    private enum MoveOutcome: Sendable {
        case moved(revision: UInt64)
        case failed(ControlFailure)
    }

    private enum LayoutOutcome: Sendable {
        case layout(DaemonTabLayout)
        case failed(ControlFailure)
    }

    nonisolated private static func prepare(
        client: DavinciClient,
        endpoint: Endpoint,
        socketPath: String?
    ) -> SetupResult {
        let isRemote: Bool
        switch endpoint {
        case .local:
            isRemote = false
            let path = socketPath ?? TerminalDaemonLocator.selectedSocketPath()
            do {
                try TerminalDaemonLocator.ensureDaemon(at: path)
            } catch {
                return .failure(.daemon("daVinci could not start the local daemon."))
            }

            do {
                try client.connect(socketPath: path)
            } catch let error as DavinciClientError {
                if case .status(DAVINCI_NOT_CONNECTED.rawValue) = error {
                    // A retry reuses the client that is already connected.
                } else {
                    return .failure(.daemon(describe(error)))
                }
            } catch {
                return .failure(.daemon("The local method could not connect to the daemon."))
            }
        case let .remote(host):
            isRemote = true
            do {
                try client.connectRemote(destination: host.sshDestination, port: host.port)
            } catch let error as DavinciClientError {
                if case .status(DAVINCI_NOT_CONNECTED.rawValue) = error {
                    // A retry reuses the SSH connection the client already owns.
                } else {
                    return .failure(.unreachable(describeRemote(error)))
                }
            } catch {
                return .failure(.unreachable("The SSH transport could not start."))
            }
        }

        let list: [String: Any]
        do {
            list = try client.request(method: "window.list")
        } catch let error as DavinciClientError {
            if isRemote { return .failure(.unreachable(describeRemote(error))) }
            if case let .daemon(code, _) = error, code == "unsupported" {
                return .failure(.unsupported(describe(error)))
            }
            return .failure(.daemon(describe(error)))
        } catch {
            if isRemote {
                return .failure(.unreachable("The machine did not answer the daemon request."))
            }
            return .failure(.daemon("The daemon did not answer window.list."))
        }

        let deadline = Date().addingTimeInterval(3)
        var state = client.connectionState
        while state == 0, Date() < deadline {
            usleep(50_000)
            state = client.connectionState
        }
        if state == 2 {
            return .failure(.versionMismatch(
                "This app and the running daemon were built with different terminal engines. Quit the daemon or restart it with this build before attaching."
            ))
        }
        if isRemote, state == 3 {
            return .failure(.unreachable(
                "The machine answered SSH but not the daemon handshake. Check Remote Login and that davincid is installed there."
            ))
        }

        let preferredPaneID = ProcessInfo.processInfo.environment["DAVINCI_PANE"]
        if let layout = DaemonTabLayout.parse(
            windowList: list,
            preferredPaneID: preferredPaneID
        ) {
            return .ready(layout)
        }

        let created: [String: Any]
        do {
            created = try client.request(
                method: "window.create",
                params: ["title": "daVinci", "tab_title": "Terminal"]
            )
        } catch let error as DavinciClientError {
            if isRemote { return .failure(.unreachable(describeRemote(error))) }
            if case let .daemon(code, _) = error, code == "unsupported" {
                return .failure(.unsupported(describe(error)))
            }
            return .failure(.invalidLayout(describe(error)))
        } catch {
            if isRemote {
                return .failure(.unreachable("The machine could not create a terminal."))
            }
            return .failure(.invalidLayout("The first terminal pane could not be created."))
        }
        guard let layout = DaemonTabLayout.parseCreation(created) else {
            return .failure(.invalidLayout("The daemon returned no terminal pane."))
        }
        return .ready(layout)
    }

    nonisolated private static func loadLayout(
        client: DavinciClient,
        preferredPaneID: String?,
        preferredWindowID: String?
    ) -> LayoutOutcome {
        do {
            let list = try client.request(method: "window.list")
            guard let layout = DaemonTabLayout.parse(
                windowList: list,
                preferredPaneID: preferredPaneID
            ) else {
                return .failed(ControlFailure(
                    title: "The tabs could not be refreshed",
                    detail: "The daemon returned no terminal tabs.",
                    code: nil
                ))
            }
            if let preferredWindowID, layout.windowID != preferredWindowID {
                return .failed(ControlFailure(
                    title: "The tabs could not be refreshed",
                    detail: "The daemon no longer has this window.",
                    code: nil
                ))
            }
            return .layout(layout)
        } catch {
            return .failed(controlFailure("The tabs could not be refreshed", error))
        }
    }

    /// Remote failures name the cause without repeating the host, which is
    /// already in the window title. The transport keeps host-key and auth
    /// details; the window only needs to say what to check.
    nonisolated private static func describeRemote(_ error: DavinciClientError) -> String {
        switch error {
        case .status(DAVINCI_INVALID_ARGUMENT.rawValue):
            return "The machine name is not a valid SSH destination."
        case .status(DAVINCI_NOT_CONNECTED.rawValue), .status(DAVINCI_IO_ERROR.rawValue):
            return "The SSH connection could not be started. Check the host, the user name and Remote Login."
        case .status(DAVINCI_OUT_OF_MEMORY.rawValue):
            return "daVinci ran out of memory before it could open the SSH connection."
        default:
            return "The machine could not be reached over SSH. Check Remote Login and the user name, then try again."
        }
    }

    nonisolated private static func createTab(
        client: DavinciClient,
        windowID: String,
        index: Int
    ) -> CreateOutcome {
        do {
            let result = try client.request(
                method: "tab.create",
                params: [
                    "window_id": windowID,
                    "index": index,
                    "title": "Terminal",
                ]
            )
            guard let tabID = result["tab_id"] as? String,
                  let paneID = result["pane_id"] as? String,
                  let tab = TerminalTab(daemonTabID: tabID, paneID: paneID)
            else {
                return .failed(ControlFailure(
                    title: "The tab could not be created",
                    detail: "The daemon returned an invalid tab.",
                    code: nil
                ))
            }
            let revision = (result["revision"] as? NSNumber)?.uint64Value ?? 0
            return .created(tab, revision: revision)
        } catch {
            return .failed(controlFailure("The tab could not be created", error))
        }
    }

    nonisolated private static func createWindow(client: DavinciClient) -> LayoutOutcome {
        do {
            let result = try client.request(
                method: "window.create",
                params: ["title": "daVinci", "tab_title": "Terminal"]
            )
            guard let layout = DaemonTabLayout.parseCreation(result) else {
                return .failed(ControlFailure(
                    title: "The tab could not be created",
                    detail: "The daemon returned an invalid window.",
                    code: nil
                ))
            }
            return .layout(layout)
        } catch {
            return .failed(controlFailure("The tab could not be created", error))
        }
    }

    nonisolated private static func closeTab(
        client: DavinciClient,
        tabID: String,
        revision: UInt64
    ) -> CloseOutcome {
        do {
            let result = try client.request(
                method: "tab.close",
                params: ["tab_id": tabID, "expected_revision": revision]
            )
            let revision = (result["revision"] as? NSNumber)?.uint64Value ?? revision
            return .closed(revision: revision)
        } catch {
            return .failed(controlFailure("The tab could not be closed", error))
        }
    }

    nonisolated private static func moveTab(
        client: DavinciClient,
        tabID: String,
        windowID: String,
        index: Int,
        revision: UInt64
    ) -> MoveOutcome {
        do {
            let result = try client.request(
                method: "tab.move",
                params: [
                    "tab_id": tabID,
                    "window_id": windowID,
                    "index": index,
                    "expected_revision": revision,
                ]
            )
            let revision = (result["revision"] as? NSNumber)?.uint64Value ?? revision
            return .moved(revision: revision)
        } catch {
            return .failed(controlFailure("The tab could not be moved", error))
        }
    }

    nonisolated private static func controlFailure(
        _ title: String,
        _ error: Error
    ) -> ControlFailure {
        var code: String?
        if let error = error as? DavinciClientError,
           case let .daemon(daemonCode, _) = error
        {
            code = daemonCode
        }
        return ControlFailure(
            title: title,
            detail: describe(error),
            code: code
        )
    }

    nonisolated private static func describe(_ error: Error) -> String {
        guard let error = error as? DavinciClientError else {
            return "The request could not be completed."
        }

        switch error {
        case .status(let code):
            return "The client library returned status \(code)."
        case let .daemon(code, message):
            return "\(message) (\(code))"
        case .invalidFrame:
            return "The daemon returned a response this app could not read."
        case .invalidPaneID:
            return "The daemon returned an invalid pane ID."
        case .responseTooLarge:
            return "The daemon response was larger than the control limit."
        }
    }
}

/// Lays the tab strip above the pane content so a resize never overlaps the
/// two and the overlay only covers the body.
@MainActor
private final class TabbedTerminalContainerView: NSView {
    private let header: NSView
    private let body: NSView
    private let statusOverlay: NSView
    private let firstRun: NSView

    init(header: NSView, body: NSView, overlay: NSView, firstRun: NSView) {
        self.header = header
        self.body = body
        self.statusOverlay = overlay
        self.firstRun = firstRun
        super.init(frame: .zero)
        addSubview(body)
        addSubview(overlay)
        addSubview(header)
        addSubview(firstRun)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        let headerHeight = min(TabStripMetrics.height, bounds.height)
        header.frame = NSRect(
            x: 0,
            y: bounds.height - headerHeight,
            width: bounds.width,
            height: headerHeight
        )
        body.frame = NSRect(
            x: 0,
            y: 0,
            width: bounds.width,
            height: max(0, bounds.height - headerHeight)
        )
        statusOverlay.frame = body.frame
        firstRun.frame = bounds
    }
}

/// Keeps every pane view the same size as the body. Background tabs stay in
/// the hierarchy so their mirror, renderer and scroll position survive a
/// switch; only `isHidden` changes.
@MainActor
private final class PaneContentView: NSView {
    override func layout() {
        super.layout()
        for subview in subviews {
            subview.frame = bounds
        }
    }
}
