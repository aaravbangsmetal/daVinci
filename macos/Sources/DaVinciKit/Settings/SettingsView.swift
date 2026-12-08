import AppKit
import SwiftUI

/// The settings window content: a fixed sidebar of sections with a search
/// field at its top, and a detail area whose header carries Back and Forward
/// and the pane title. `SettingsWindowController` owns the window, so the
/// sidebar takes the system material and the title follows the pane. All
/// validation and merging lives in `SettingsModel` and `ConfigWriter`.
public struct SettingsView: View {
    @ObservedObject private var model: SettingsModel
    @AppStorage(SettingsSelection.lastPaneKey) private var lastPane = SettingsPane.general.rawValue
    @State private var selection: SettingsPane?
    @State private var query = ""
    @State private var back: [SettingsPane] = []
    @State private var forward: [SettingsPane] = []
    @State private var navigating = false

    public init(model: SettingsModel) {
        self.model = model
        _selection = State(initialValue: SettingsSelection.restoredPane())
    }

    /// Opens on the section with this raw name, for visual checks.
    public init(model: SettingsModel, section: String) {
        self.model = model
        _selection = State(initialValue: SettingsPane(rawValue: section) ?? .general)
    }

    /// Every section's raw name, in sidebar order.
    public static var sectionNames: [String] { SettingsPane.groups.flatMap { $0.map(\.rawValue) } }

    /// The sidebar's groups of section names, for checks.
    public static var sectionGroups: [[String]] { SettingsPane.groups.map { $0.map(\.rawValue) } }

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

    private var pane: SettingsPane { selection ?? .general }

    public var body: some View {
        NavigationSplitView {
            SettingsSidebar(selection: $selection, query: $query, groups: visibleGroups)
                .frame(width: DesignTokens.Size.settingsSidebar)
                .navigationSplitViewColumnWidth(
                    min: DesignTokens.Size.settingsSidebar,
                    ideal: DesignTokens.Size.settingsSidebar,
                    max: DesignTokens.Size.settingsSidebar
                )
                .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                SettingsDetailHeader(
                    pane: pane,
                    canGoBack: !back.isEmpty,
                    canGoForward: !forward.isEmpty,
                    goBack: { go(back: true) },
                    goForward: { go(back: false) }
                )
                detail
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(pane.title)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(
            minWidth: DesignTokens.Size.settingsWindow.width,
            minHeight: DesignTokens.Size.settingsWindow.height
        )
        .onChange(of: selection) { old, new in
            if let new {
                lastPane = new.rawValue
            }
            guard !navigating, let old, old != new else { return }
            back.append(old)
            forward.removeAll()
        }
    }

    private var visibleGroups: [[SettingsPane]] {
        SettingsPane.groups
            .map { $0.filter { matches($0, query) } }
            .filter { !$0.isEmpty }
    }

    private func matches(_ pane: SettingsPane, _ search: String) -> Bool {
        if pane == .shortcuts, ShortcutFilter.matches(search, model: model) { return true }
        return pane.matches(search)
    }

    private var detail: some View {
        Group {
            switch pane {
            case .server: ServerPane()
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

    private func go(back isBack: Bool) {
        let target: SettingsPane?
        if isBack {
            target = back.popLast()
            if target != nil { forward.append(pane) }
        } else {
            target = forward.popLast()
            if target != nil { back.append(pane) }
        }
        guard let target else { return }
        navigating = true
        selection = target
        DispatchQueue.main.async { navigating = false }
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
