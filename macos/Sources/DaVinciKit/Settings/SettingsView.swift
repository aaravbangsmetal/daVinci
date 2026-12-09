import AppKit
import Combine
import SwiftUI

/// The settings window content: a fixed sidebar with the system search field
/// and the live Server status row, and a detail area whose title and
/// Back/Forward group share the window's unified toolbar. `SettingsWindowController`
/// owns the window, so the sidebar takes the system material. All validation
/// and merging lives in `SettingsModel` and `ConfigWriter`.
public struct SettingsView: View {
    @ObservedObject private var model: SettingsModel
    @AppStorage(SettingsSelection.lastPaneKey) private var lastPane = SettingsPane.general.rawValue
    @State private var selection: SettingsPane?
    @State private var query: String
    @State private var history: SettingsNavigationHistory
    @StateObject private var daemon = DaemonStatusModel()

    private let refresh = Timer.publish(
        every: DaemonStatusModel.refreshInterval,
        on: .main,
        in: .common
    ).autoconnect()

    private init(model: SettingsModel, section: SettingsPane, search: String) {
        self.model = model
        _selection = State(initialValue: section)
        _query = State(initialValue: search)
        _history = State(initialValue: SettingsNavigationHistory(current: section))
    }

    public init(model: SettingsModel) {
        self.init(model: model, section: SettingsSelection.restoredPane(), search: "")
    }

    /// Opens on the section with this raw name, for visual checks.
    public init(model: SettingsModel, section: String) {
        self.init(
            model: model,
            section: SettingsPane(rawValue: section) ?? .general,
            search: ""
        )
    }

    /// Opens on the section with a search already typed, for visual checks.
    public init(model: SettingsModel, section: String, search: String) {
        self.init(
            model: model,
            section: SettingsPane(rawValue: section) ?? .general,
            search: search
        )
    }

    /// Every section's raw name, in sidebar order. The status row is first.
    public static var sectionNames: [String] {
        [SettingsPane.statusPane.rawValue] + SettingsPane.groups.flatMap { $0.map(\.rawValue) }
    }

    /// The sidebar groups below the status row, for checks.
    public static var sectionGroups: [[String]] {
        SettingsPane.groups.map { $0.map(\.rawValue) }
    }

    /// The status row's raw section name, for checks.
    public static var statusSection: String { SettingsPane.statusPane.rawValue }

    /// The symbol a section's sidebar row uses, for checks that it resolves.
    public static func symbol(for section: String) -> String? {
        SettingsPane(rawValue: section)?.symbol
    }

    /// The category tint of a section's sidebar tile, for checks.
    public static func tileColor(for section: String) -> NSColor? {
        SettingsPane(rawValue: section)?.tileColor
    }

    /// The window title a section shows, for captures and checks.
    public static func title(for section: String) -> String? {
        SettingsPane(rawValue: section)?.title
    }

    /// The settings a section presents, for checks that each control lives
    /// in one place.
    public static func controls(in section: String) -> Set<String> {
        guard let pane = SettingsPane(rawValue: section) else { return [] }
        return Set(pane.controls.map(\.rawValue))
    }

    /// Whether the sidebar search keeps a section while this query is typed.
    public static func matches(_ query: String, section: String) -> Bool {
        guard let pane = SettingsPane(rawValue: section) else { return false }
        return pane.matches(query)
    }

    /// The groups the sidebar keeps for a query, for checks.
    static func visibleSections(
        matching query: String,
        model: SettingsModel
    ) -> [[SettingsPane]] {
        SettingsPane.groups
            .map { $0.filter { matches($0, query, model: model) } }
            .filter { !$0.isEmpty }
    }

    private static func matches(
        _ pane: SettingsPane,
        _ query: String,
        model: SettingsModel
    ) -> Bool {
        if pane == .shortcuts, ShortcutFilter.matches(query, model: model) { return true }
        return pane.matches(query)
    }

    private var pane: SettingsPane { selection ?? .general }

    private var visibleGroups: [[SettingsPane]] {
        Self.visibleSections(matching: query, model: model)
    }

    private var showsStatus: Bool {
        SettingsPane.statusPane.matches(query)
    }

    public var body: some View {
        NavigationSplitView {
            SettingsSidebar(
                selection: $selection,
                groups: visibleGroups,
                showsStatus: showsStatus,
                daemon: daemon
            )
            .frame(width: DesignTokens.Size.settingsSidebar)
            .navigationSplitViewColumnWidth(
                min: DesignTokens.Size.settingsSidebar,
                ideal: DesignTokens.Size.settingsSidebar,
                max: DesignTokens.Size.settingsSidebar
            )
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .navigationTitle(pane.title)
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Find a setting")
        .onSubmit(of: .search) { submitSearch() }
        .toolbar {
            ToolbarItem(placement: .navigation) { navigationGroup }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(
            minWidth: DesignTokens.Size.settingsWindowMinimum.width,
            minHeight: DesignTokens.Size.settingsWindowMinimum.height
        )
        .onChange(of: selection) { _, new in
            guard let new else { return }
            lastPane = new.rawValue
            // Back and Forward move the history before they change the
            // selection, so visiting the already-current pane records nothing.
            history.visit(new)
        }
        .task { daemon.refresh() }
        .onReceive(refresh) { _ in
            daemon.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            daemon.refresh()
        }
    }

    /// Back and Forward in one navigation ControlGroup. The system draws the
    /// pair in a single glass capsule on macOS 26 and later.
    private var navigationGroup: some View {
        ControlGroup {
            Button(action: goBack) {
                Label("Back", systemImage: "chevron.backward")
            }
            .disabled(!history.canGoBack)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back")
            Button(action: goForward) {
                Label("Forward", systemImage: "chevron.forward")
            }
            .disabled(!history.canGoForward)
            .keyboardShortcut("]", modifiers: .command)
            .help("Forward")
        }
        .controlGroupStyle(.navigation)
        .fixedSize()
    }

    private var detail: some View {
        Group {
            switch pane {
            case .server: ServerPane(daemon: daemon)
            case .general: GeneralPane(model: model, query: query)
            case .machines: MachinesPane()
            case .interface: InterfacePane(model: model, query: query)
            case .themes: ThemesPane(model: model, query: query)
            case .terminal: TerminalPane(model: model, query: query)
            case .shortcuts: ShortcutsPane(model: model, query: query)
            case .notifications: NotificationsPane()
            case .developer: DeveloperPane(model: model)
            }
        }
        .id(pane)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func goBack() {
        guard let target = history.goBack() else { return }
        selection = target
    }

    private func goForward() {
        guard let target = history.goForward() else { return }
        selection = target
    }

    private func submitSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if showsStatus {
            selection = SettingsPane.statusPane
        } else if let first = visibleGroups.first?.first {
            selection = first
        }
    }
}

/// The Back and Forward stack for the Settings panes. A sidebar visit appends
/// the current pane; Back and Forward move between the stacks without
/// appending, because the current pane is already the destination.
struct SettingsNavigationHistory: Equatable {
    private(set) var current: SettingsPane
    private(set) var back: [SettingsPane] = []
    private(set) var forward: [SettingsPane] = []

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    init(current: SettingsPane) {
        self.current = current
    }

    mutating func visit(_ pane: SettingsPane) {
        guard pane != current else { return }
        back.append(current)
        forward.removeAll()
        current = pane
    }

    @discardableResult mutating func goBack() -> SettingsPane? {
        guard let target = back.popLast() else { return nil }
        forward.append(current)
        current = target
        return target
    }

    @discardableResult mutating func goForward() -> SettingsPane? {
        guard let target = forward.popLast() else { return nil }
        back.append(current)
        current = target
        return target
    }
}

/// The last pane the Settings window showed, restored on the next open.
public enum SettingsSelection {
    /// The `UserDefaults` key shared with `@AppStorage` in `SettingsView`.
    public static let lastPaneKey = "settings.lastPane"

    /// The pane to show when Settings opens, or General when nothing valid is
    /// stored.
    static func restoredPane(from defaults: UserDefaults = .standard) -> SettingsPane {
        guard let raw = defaults.string(forKey: lastPaneKey),
              let pane = SettingsPane(rawValue: raw)
        else { return .general }
        return pane
    }

    /// The raw name of the pane to show, for checks.
    public static func restoredPaneName(from defaults: UserDefaults = .standard) -> String {
        restoredPane(from: defaults).rawValue
    }
}
