import AppKit
import SwiftUI

/// The settings window content: a searchable sidebar of sections and a
/// grouped form for the selected one. `SettingsWindowController` owns the
/// window, so the sidebar and toolbar take the system materials. All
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

    public var body: some View {
        NavigationSplitView {
            sidebar
                .frame(width: DesignTokens.Size.settingsSidebar)
                .navigationSplitViewColumnWidth(
                    min: DesignTokens.Size.settingsSidebar,
                    ideal: DesignTokens.Size.settingsSidebar,
                    max: DesignTokens.Size.settingsSidebar
                )
                .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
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

    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(Array(visibleGroups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(group) { pane in
                        Label {
                            Text(pane.title)
                        } icon: {
                            Image(systemName: pane.symbol)
                                .foregroundStyle(Color(nsColor: .controlAccentColor))
                        }
                        .tag(pane)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, placement: .sidebar, prompt: "Search")
        .onSubmit(of: .search) {
            if let first = visibleGroups.first?.first { selection = first }
        }
    }

    private var detail: some View {
        let pane = selection ?? .general
        return Group {
            switch pane {
            case .general: GeneralPane(model: model)
            case .machines: MachinesPane()
            case .interface: InterfacePane(model: model)
            case .themes: ThemesPane(model: model)
            case .terminal: TerminalPane(model: model)
            case .shortcuts: ShortcutsPane(model: model, query: query)
            case .notifications: NotificationsPane()
            case .developer: DeveloperPane(model: model)
            }
        }
        .id(pane)
        .navigationTitle(pane.title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button { go(back: true) } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .disabled(back.isEmpty)
                    .help("Back")
                    Button { go(back: false) } label: {
                        Label("Forward", systemImage: "chevron.forward")
                    }
                    .disabled(forward.isEmpty)
                    .help("Forward")
                }
                .controlGroupStyle(.navigation)
            }
        }
    }

    private func go(back isBack: Bool) {
        guard let current = selection else { return }
        let target: SettingsPane?
        if isBack {
            target = back.popLast()
            if target != nil { forward.append(current) }
        } else {
            target = forward.popLast()
            if target != nil { back.append(current) }
        }
        guard let target else { return }
        navigating = true
        selection = target
        DispatchQueue.main.async { navigating = false }
    }
}

// MARK: - Shared pieces

/// Every pane uses the same grouped form and shows the last save or file
/// error at the bottom, so a rejected edit is never silent.
struct PaneForm<Content: View>: View {
    @ObservedObject var model: SettingsModel
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            content
            if let error = model.saveError ?? model.externalError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityLabel("Settings error: \(error)")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A row title with an optional one-line explanation beneath it.
struct RowLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A section footer note in the form's secondary style.
struct FooterNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A toggle bound to one of the plain on/off settings; flipping it saves.
struct SettingToggle: View {
    @ObservedObject var model: SettingsModel
    let flag: BoolSetting
    let title: String
    var detail: String?

    var body: some View {
        Toggle(isOn: Binding(
            get: { model[keyPath: flag.model] },
            set: { model[keyPath: flag.model] = $0; model.commit(flag) }
        )) {
            RowLabel(title, detail: detail)
        }
        .toggleStyle(.switch)
    }
}

/// An empty state: a 28 pt symbol, a title, one caption and at most one
/// capsule button.
struct SettingsEmptyState: View {
    let symbol: String
    let title: String
    let caption: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: DesignTokens.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: DesignTokens.Icon.emptyState))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Space.xxxl)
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
