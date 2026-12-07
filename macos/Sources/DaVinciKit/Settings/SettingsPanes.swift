import AppKit
import TerminalView
import SwiftUI

// MARK: - General

struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    private let updatesAvailable = UpdateConfiguration.current() != nil

    var body: some View {
        PaneForm(model: model) {
            Section {
                LabeledContent {
                    Button("Check Now") {
                        UpdateMenuController.shared.checkForUpdates(nil)
                    }
                    .disabled(!updatesAvailable)
                } label: {
                    HStack(spacing: DesignTokens.Space.l) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: DesignTokens.Icon.appIcon, height: DesignTokens.Icon.appIcon)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                            Text("daVinci \(Self.version)")
                                .font(.headline)
                            Text(updatesAvailable
                                ? "Updates are signed and checked before they install."
                                : "This build does not check for updates.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Launch") {
                SettingToggle(
                    model: model,
                    flag: .showWindowOnLaunch,
                    title: "Show window on launch",
                    detail: "When off, sessions keep running and the Dock icon opens a window."
                )
            }
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Development Build"
    }
}

// MARK: - Interface

struct InterfacePane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section {
                Picker("Color scheme", selection: appearance) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Label(mode.settingsTitle, systemImage: mode.settingsSymbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Appearance")
            } footer: {
                FooterNote("System follows the appearance set in macOS System Settings.")
            }

            Section("Window") {
                Toggle(isOn: Binding(
                    get: { model.restoreWindowFrames },
                    set: { model.restoreWindowFrames = $0; model.commitRestoreWindowFrames() }
                )) {
                    RowLabel(
                        "Restore window size and position",
                        detail: "Sessions always survive in the background; this only remembers where windows were."
                    )
                }
                .toggleStyle(.switch)
            }
        }
    }

    private var appearance: Binding<AppearanceMode> {
        Binding(get: { model.appearance }, set: { model.appearance = $0; model.commitAppearance() })
    }
}

// MARK: - Themes

struct ThemesPane: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PaneForm(model: model) {
            themeSection(.light, title: "Light Mode")
            themeSection(.dark, title: "Dark Mode")
            Section {
                LabeledContent("Follow macOS") {
                    Button("Use System") { set(.system) }
                        .disabled(model.appearance == .system)
                }
            } footer: {
                FooterNote("daVinci has a light and a dark palette. System switches between them with macOS.")
            }
        }
    }

    private func themeSection(_ variant: TerminalThemeVariant, title: String) -> some View {
        let active = activeVariant == variant
        return Section {
            ThemePreview(variant: variant)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
                .accessibilityLabel("\(title) palette preview")
            LabeledContent {
                Button(variant == .light ? "Always Light" : "Always Dark") {
                    set(variant == .light ? .light : .dark)
                }
                .disabled(model.appearance == (variant == .light ? .light : .dark))
            } label: {
                RowLabel("Built-in", detail: active ? "In use now" : nil)
            }
        } header: {
            HStack(spacing: DesignTokens.Space.xs) {
                Text(title)
                if active {
                    Text("\u{2014} Active").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var activeVariant: TerminalThemeVariant {
        switch model.appearance {
        case .light: .light
        case .dark: .dark
        case .system: colorScheme == .dark ? .dark : .light
        }
    }

    private func set(_ mode: AppearanceMode) {
        model.appearance = mode
        model.commitAppearance()
    }
}

// MARK: - Terminal

struct TerminalPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section("Typography") {
                Picker("Terminal font", selection: familyBinding) {
                    Text("Built-in").tag("")
                    Divider()
                    ForEach(families, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                LabeledContent("Font size") {
                    HStack(spacing: DesignTokens.Space.s) {
                        Text(sizeText)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Font size", value: sizeBinding, in: 8...72, step: 1)
                            .labelsHidden()
                    }
                }
                Text("~/project $ make check\nBuild complete (1.24 s)")
                    .font(previewFont)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Font preview")
            }

            Section {
                SettingToggle(
                    model: model,
                    flag: .copyOnSelect,
                    title: "Copy on selection",
                    detail: "Put selected text on the clipboard when you release the mouse."
                )
            } header: {
                Text("Selection")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { model.historySave },
                    set: { model.historySave = $0; model.commitHistorySave() }
                )) {
                    RowLabel(
                        "Save terminal history",
                        detail: "Restores screen and scrollback after relaunch."
                    )
                }
                .toggleStyle(.switch)
            } header: {
                Text("History")
            } footer: {
                FooterNote("History can hold anything printed on screen. Private windows never save.")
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
        if model.fontFamily.isEmpty { return .system(size: model.fontSize, design: .monospaced) }
        return .custom(model.fontFamily, size: model.fontSize)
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

// MARK: - Shortcuts

struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel
    @State private var filter = ""

    var body: some View {
        PaneForm(model: model) {
            Section {
                TextField("Filter", text: $filter, prompt: Text("Filter by name or key, such as cmd+k"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            } footer: {
                FooterNote("Click a key combination and press a new one. Escape cancels; Delete leaves the action unbound so programs receive the keys.")
            }

            ForEach(ShortcutAction.Group.allCases) { group in
                let actions = group.actions.filter(matches)
                if !actions.isEmpty {
                    Section(group.rawValue) {
                        ForEach(actions) { action in
                            row(action)
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Restore All Defaults") { model.restoreAllDefaultShortcuts() }
                        .disabled(!model.hasCustomShortcuts)
                    Button("Show Config File in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
            }
        }
    }

    private func row(_ action: ShortcutAction) -> some View {
        LabeledContent {
            HStack(spacing: DesignTokens.Space.s) {
                if model.currentShortcut(for: action) != model.defaultShortcut(for: action) {
                    Button {
                        model.restoreDefaultShortcut(action)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .help("Restore the default")
                    .accessibilityLabel("Restore default for \(action.title)")
                }
                ShortcutRecorder(
                    title: action.title,
                    binding: model.currentShortcut(for: action)
                ) { binding in
                    model.setShortcut(action, to: binding)
                }
                .fixedSize()
            }
        } label: {
            Text(action.title)
                .help(action.detail)
        }
    }

    private func matches(_ action: ShortcutAction) -> Bool {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        let binding = model.currentShortcut(for: action)
        let fields = [action.title, action.detail, action.rawValue, binding?.description ?? "", binding?.display ?? ""]
        return fields.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

// MARK: - Notifications

struct NotificationsPane: View {
    @State private var permission: NotificationPermission?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(statusText).foregroundStyle(.secondary)
                } label: {
                    RowLabel(
                        "Command finished alerts",
                        detail: "An alert when a long command finishes in a pane you can't see."
                    )
                }
                if permission == .notDetermined {
                    LabeledContent("Permission") {
                        Button("Allow Notifications\u{2026}") {
                            Task { permission = await SystemNotificationPermission().requestPermission() }
                        }
                    }
                } else {
                    LabeledContent("Alert style, sounds and badges") {
                        Button("Open System Settings\u{2026}") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } header: {
                Text("System Notifications")
            } footer: {
                FooterNote("macOS decides how alerts look and sound. daVinci never shows terminal text in an alert.")
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    /// The notification center needs an app bundle; an unbundled test run
    /// shows the undecided state instead of asking.
    private func refresh() async {
        guard Bundle.main.bundleIdentifier != nil else {
            permission = .notDetermined
            return
        }
        permission = await SystemNotificationPermission().permission()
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

// MARK: - Developer

struct DeveloperPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section("Developer") {
                SettingToggle(
                    model: model,
                    flag: .developerMode,
                    title: "Developer mode",
                    detail: "Show connection details for debugging."
                )
            }

            Section("Configuration File") {
                LabeledContent("Location") {
                    Text(displayPath(model.fileURL.path))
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
                        "config.toml",
                        detail: "Hand edits apply live. A line that can't be used is reported here."
                    )
                }
            }

            if model.developerMode {
                Section("Daemon") {
                    LabeledContent {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(TerminalDaemonLocator.selectedSocketPath(), forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("Copy the socket path")
                        .accessibilityLabel("Copy the socket path")
                    } label: {
                        RowLabel("Control socket", detail: displayPath(TerminalDaemonLocator.selectedSocketPath()))
                    }
                }
            }
        }
    }

    private func displayPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}
