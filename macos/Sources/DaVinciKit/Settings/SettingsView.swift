import AppKit
import SwiftUI
import TerminalView

/// The settings window: a searchable sidebar of panes and an inset grouped
/// form for the selected pane. All validation and merging lives in
/// `SettingsModel` and `ConfigWriter`; SwiftUI is used only for settings and
/// secondary views, as the architecture allows.
public struct SettingsView: View {
    @ObservedObject private var model: SettingsModel
    @State private var selection: SettingsPane? = .general
    @State private var query = ""
    @State private var back: [SettingsPane] = []
    @State private var forward: [SettingsPane] = []
    @State private var navigating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: SettingsModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 260)
        } detail: {
            detail
        }
        .frame(minWidth: 700, minHeight: 500)
        .navigationTitle((selection ?? .general).title)
        .background(WindowTitle(title: (selection ?? .general).title))
        .onChange(of: selection) { old, new in
            guard !navigating, let old, old != new else { return }
            back.append(old)
            forward.removeAll()
        }
    }

    private var visibleGroups: [[SettingsPane]] {
        SettingsPane.groups
            .map { $0.filter { $0.matches(query) } }
            .filter { !$0.isEmpty }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(Array(visibleGroups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(group) { pane in
                        Label {
                            Text(pane.title)
                        } icon: {
                            SettingsSidebarIcon(pane: pane)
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
            case .appearance: AppearancePane(model: model)
            case .terminal: TerminalPane(model: model)
            case .shortcuts: ShortcutsPane(model: model)
            case .notifications: NotificationsPane()
            case .machines: MachinesPane()
            case .advanced: AdvancedPane(model: model)
            }
        }
        .id(pane)
        .transition(.opacity)
        .animation(
            reduceMotion ? nil : .easeInOut(duration: DesignTokens.Motion.overlay.duration),
            value: pane
        )
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button { go(back: true) } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .disabled(back.isEmpty)
                    .help("Back")
                    .accessibilityLabel("Back")
                    Button { go(back: false) } label: {
                        Image(systemName: "chevron.forward")
                    }
                    .disabled(forward.isEmpty)
                    .help("Forward")
                    .accessibilityLabel("Forward")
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

/// Keeps the AppKit window title in step with the pane, so the toolbar title,
/// the Window menu and VoiceOver all name the visible pane. Kept alongside
/// `.navigationTitle`: in a window hosted by `NSHostingController` the
/// navigation title has not been shown to update the window title reliably
/// on every pane change, and nothing here can verify it without a UI test.
private struct WindowTitle: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let title = self.title
        DispatchQueue.main.async { view.window?.title = title }
    }
}

/// Every pane uses the same inset grouped form and shows the last save or
/// file error at the bottom, so a rejected edit is never silent.
private struct PaneForm<Content: View>: View {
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

private struct RowLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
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
                .font(.title)
                .fontWeight(.semibold)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Space.xxxl)
    }
}

// MARK: - Panes

private struct GeneralPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section("Windows") {
                Toggle(isOn: commit(\.restoreWindowFrames) { model.commitRestoreWindowFrames() }) {
                    RowLabel(
                        "Restore window size and position",
                        detail: "Sessions always survive in the daemon; this only remembers window frames."
                    )
                }
            }
            Section("History") {
                Toggle(isOn: commit(\.historySave) { model.commitHistorySave() }) {
                    RowLabel(
                        "Save terminal history",
                        detail: "Restores screen and scrollback after relaunch. Private windows never save."
                    )
                }
            }
        }
    }

    private func commit(
        _ key: ReferenceWritableKeyPath<SettingsModel, Bool>,
        _ action: @escaping () -> Void
    ) -> Binding<Bool> {
        Binding(get: { model[keyPath: key] }, set: { model[keyPath: key] = $0; action() })
    }
}

private struct AppearancePane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section("Theme") {
                Picker("Appearance", selection: binding) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.settingsTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                ThemePreview(variant: ThemePreviewResolver.variant(for: model.appearance))
                    .frame(height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
                    .accessibilityLabel("Terminal palette preview")
                Text("System follows macOS. The preview uses the terminal's palette.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var binding: Binding<AppearanceMode> {
        Binding(get: { model.appearance }, set: { model.appearance = $0; model.commitAppearance() })
    }
}

private struct TerminalPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section("Font") {
                Picker("Family", selection: familyBinding) {
                    Text("Built-in").tag("")
                    Divider()
                    ForEach(families, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                LabeledContent("Size") {
                    HStack(spacing: DesignTokens.Space.s) {
                        Text(sizeText)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Size", value: sizeBinding, in: 8...72, step: 1)
                            .labelsHidden()
                    }
                }
                Text("daVinci \u{2014} The quick brown fox jumps over the lazy dog 0123")
                    .font(previewFont)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Font preview")
            }
        }
    }

    private var families: [String] {
        var list = MonospacedFamilies.all
        let current = model.fontFamily
        if !current.isEmpty, !list.contains(current) { list.insert(current, at: 0) }
        return list
    }

    private var previewFont: Font {
        let size = min(model.fontSize, 22)
        if model.fontFamily.isEmpty { return .system(size: size, design: .monospaced) }
        return .custom(model.fontFamily, size: size)
    }

    private var familyBinding: Binding<String> {
        Binding(get: { model.fontFamily }, set: { model.fontFamily = $0; model.commitFontFamily() })
    }

    private var sizeBinding: Binding<Double> {
        Binding(get: { model.fontSize }, set: { model.fontSize = $0; model.commitFontSize() })
    }

    private var sizeText: String {
        model.fontSize.rounded() == model.fontSize
            ? "\(Int(model.fontSize)) pt"
            : String(format: "%.1f pt", model.fontSize)
    }
}

/// Installed fixed-pitch families, read once. The terminal grid needs equal
/// advances, so proportional families are not offered.
@MainActor
enum MonospacedFamilies {
    static let all: [String] = NSFontManager.shared.availableFontFamilies.filter { family in
        guard !family.hasPrefix("."),
              let font = NSFont(name: family, size: 13)
                ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 13)
        else { return false }
        return font.isFixedPitch
    }
}

private struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent {
                        HStack(spacing: DesignTokens.Space.s) {
                            ShortcutRecorder(
                                title: action.title,
                                binding: model.currentShortcut(for: action)
                            ) { binding in
                                model.setShortcut(action, to: binding)
                            }
                            .fixedSize()
                            Button {
                                model.restoreDefaultShortcut(action)
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderless)
                            .disabled(model.currentShortcut(for: action) == model.defaultShortcut(for: action))
                            .help("Restore the default shortcut")
                            .accessibilityLabel("Restore default for \(action.title)")
                        }
                    } label: {
                        RowLabel(action.title, detail: action.detail)
                    }
                }
            } footer: {
                Text("Click a shortcut and press a new key chord. Escape cancels; Delete gives the chord back to the program.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct NotificationsPane: View {
    @State private var permission: NotificationPermission?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(statusText).foregroundStyle(.secondary)
                } label: {
                    RowLabel(
                        "Command finished alerts",
                        detail: "daVinci posts an alert when a long command finishes in a pane you aren't watching."
                    )
                }
                if permission == .notDetermined {
                    LabeledContent("Permission") {
                        Button("Allow Notifications\u{2026}") {
                            Task { permission = await SystemNotificationPermission().requestPermission() }
                        }
                    }
                } else {
                    LabeledContent("Alert style and sounds") {
                        Button("Open System Settings\u{2026}") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { permission = await SystemNotificationPermission().permission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { permission = await SystemNotificationPermission().permission() }
        }
    }

    private var statusText: String {
        switch permission {
        case .allowed: "On"
        case .denied: "Off in System Settings"
        case .notDetermined: "Not set up"
        case nil: ""
        }
    }
}

private struct AdvancedPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section {
                LabeledContent("Location") {
                    Text(displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                LabeledContent {
                    HStack {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
                        }
                        Button("Open") {
                            NSWorkspace.shared.open(model.fileURL)
                        }
                    }
                } label: {
                    RowLabel(
                        "Configuration file",
                        detail: "Hand edits apply live. A line that can't be used is reported here."
                    )
                }
            } header: {
                Text("config.toml")
            }
        }
    }

    private var displayPath: String {
        (model.fileURL.path as NSString).abbreviatingWithTildeInPath
    }
}

extension AppearanceMode {
    var settingsTitle: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
