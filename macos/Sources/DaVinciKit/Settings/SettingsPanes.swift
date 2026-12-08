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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        PaneForm(model: model) {
            Section {
                SettingToggle(
                    model: model,
                    flag: .paneDimInactive,
                    title: "Dim inactive panes",
                    detail: "Quiet the panes that are not taking input while more than one is open."
                )
                SettingToggle(
                    model: model,
                    flag: .paneTranslucent,
                    title: "Translucent panes",
                    detail: "Let the window material show behind the pane paper."
                )
                .disabled(!TranslucencyAvailability.isEnabled(reduceTransparency: reduceTransparency))
            } footer: {
                if reduceTransparency {
                    FooterNote("Unavailable while Reduce Transparency is on.")
                }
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
}

/// The Translucent panes switch follows the system accessibility setting, so
/// the pane renderer and the control agree on when translucency applies.
public enum TranslucencyAvailability {
    public static func isEnabled(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }
}

// MARK: - Themes

struct ThemesPane: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PaneForm(model: model) {
            Section {
                Picker("Appearance", selection: appearance) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.settingsTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                ThemePreview(variant: previewVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } footer: {
                FooterNote("System follows the appearance set in macOS Settings.")
            }
        }
    }

    private var appearance: Binding<AppearanceMode> {
        Binding(get: { model.appearance }, set: { model.appearance = $0; model.commitAppearance() })
    }

    private var previewVariant: TerminalThemeVariant {
        ThemePreviewResolver.variant(for: model.appearance, colorScheme: colorScheme)
    }
}

// MARK: - Terminal

struct TerminalPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PaneForm(model: model) {
            Section("Typography") {
                Picker("Terminal font", selection: familyBinding) {
                    ForEach(choices) { choice in
                        Text(choice.name)
                            .font(font(for: choice.family))
                            .tag(choice.family)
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
                TerminalPreview(
                    family: model.fontFamily,
                    size: model.fontSize,
                    cursorColor: model.cursorColor
                )
            }

            Section("Cursor") {
                Picker("Cursor color", selection: cursorColorBinding) {
                    Text("Text Color").tag(CursorColorMode.text)
                    Text("Accent Color").tag(CursorColorMode.accent)
                }
                SettingToggle(
                    model: model,
                    flag: .cursorBlink,
                    title: "Blink cursor",
                    detail: "The program can still ask for a steady cursor."
                )
                SettingToggle(
                    model: model,
                    flag: .hideMouseWhileTyping,
                    title: "Hide pointer while typing",
                    detail: "Move the mouse to show it again."
                )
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

    private var choices: [TerminalFontChoice] {
        TerminalFontCatalog.installedChoices(current: model.fontFamily)
    }

    private func font(for family: String) -> Font {
        if family.isEmpty { return .system(.body, design: .monospaced) }
        return .custom(family, size: DesignTokens.Font.body.pointSize)
    }

    private var familyBinding: Binding<String> {
        Binding(get: { model.fontFamily }, set: { model.fontFamily = $0; model.commitFontFamily() })
    }

    private var cursorColorBinding: Binding<CursorColorMode> {
        Binding(get: { model.cursorColor }, set: { model.cursorColor = $0; model.commitCursorColor() })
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

/// One font choice. The empty family is the system monospaced face, which the
/// terminal calls "SF Mono"; every other entry is an installed family drawn in
/// its own face.
public struct TerminalFontChoice: Identifiable, Equatable, Sendable {
    public let name: String
    public let family: String

    public var id: String { family }

    public init(name: String, family: String) {
        self.name = name
        self.family = family
    }
}

/// The font picker's order: the system face first, then installed fixed-pitch
/// families. A family that is still set in the file but no longer installed
/// stays selectable so the setting is not silently replaced.
public enum TerminalFontCatalog {
    public static let system = TerminalFontChoice(name: "SF Mono", family: "")

    @MainActor
    public static func installedChoices(current: String = "") -> [TerminalFontChoice] {
        choices(installed: MonospacedFamilies.all, current: current)
    }

    public static func choices(
        installed: [String],
        current: String = ""
    ) -> [TerminalFontChoice] {
        var families = installed.filter {
            !$0.isEmpty && $0 != system.name && $0 != system.family
        }
        if !current.isEmpty, !families.contains(current) {
            families.insert(current, at: 0)
        }
        return [system] + families.map { TerminalFontChoice(name: $0, family: $0) }
    }
}

/// The preview line uses the terminal palette for the effective appearance,
/// the selected face and size, and a cursor cell in the configured colour.
private struct TerminalPreview: View {
    let family: String
    let size: Double
    let cursorColor: CursorColorMode
    @Environment(\.colorScheme) private var colorScheme

    private var palette: TerminalPalette {
        TerminalTheme.palette(for: colorScheme == .dark ? .dark : .light)
    }

    private var font: Font {
        if family.isEmpty { return .system(size: size, design: .monospaced) }
        return .custom(family, size: size)
    }

    private var fill: Color {
        cursorColor == .accent ? palette.cursor.swiftUIColor : palette.foreground.swiftUIColor
    }

    var body: some View {
        HStack(spacing: 0) {
            Text("daVinci ~ $ make check")
                .foregroundStyle(palette.foreground.swiftUIColor)
            Text(" ")
                .background(fill)
        }
        .font(font)
        .lineLimit(1)
        .padding(DesignTokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.background.swiftUIColor)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal preview")
    }
}

/// Installed fixed-pitch families, read once. The terminal grid needs equal
/// advances, so proportional families are not offered.
@MainActor
enum MonospacedFamilies {
    static let all: [String] = NSFontManager.shared.availableFontFamilies.filter { family in
        guard !family.hasPrefix("."),
              let font = NSFont(name: family, size: DesignTokens.Font.monoSize)
                ?? NSFontManager.shared.font(
                    withFamily: family,
                    traits: [],
                    weight: 5,
                    size: DesignTokens.Font.monoSize
                )
        else { return false }
        return font.isFixedPitch
    }
}

// MARK: - Shortcuts

struct ShortcutsPane: View {
    @ObservedObject var model: SettingsModel
    let query: String

    var body: some View {
        PaneForm(model: model) {
            if visibleGroups.isEmpty {
                Section {
                    Text(emptyMessage)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(visibleGroups) { entry in
                    Section {
                        ForEach(entry.actions) { action in
                            row(action)
                        }
                    } header: {
                        Text(entry.group.rawValue)
                    } footer: {
                        if entry.group == visibleGroups.first?.group {
                            FooterNote(
                                "Click a key combination and press a new one. Escape cancels; Delete leaves the action unbound so programs receive the keys."
                            )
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
        LabeledContent(action.title) {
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
        }
        .help(action.detail)
    }

    private struct GroupActions: Identifiable {
        let group: ShortcutAction.Group
        let actions: [ShortcutAction]

        var id: String { group.id }
    }

    private var visibleGroups: [GroupActions] {
        ShortcutAction.Group.allCases.compactMap { group in
            let actions = group.actions.filter {
                ShortcutFilter.matches(
                    query,
                    action: $0,
                    binding: model.currentShortcut(for: $0)
                )
            }
            return actions.isEmpty ? nil : GroupActions(group: group, actions: actions)
        }
    }

    private var emptyMessage: String {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return "No shortcuts match \u{201C}\(needle)\u{201D}."
    }
}

/// The one filter for shortcut rows. The window's search field and the sidebar
/// both use it, so a search for a key shows the matching actions.
public enum ShortcutFilter {
    public static func matches(
        _ query: String,
        action: ShortcutAction,
        binding: ShortcutBinding?
    ) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        let fields = [
            action.title, action.detail, action.rawValue,
            binding?.description ?? "", binding?.display ?? "",
        ]
        return fields.contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    @MainActor
    public static func matches(_ query: String, model: SettingsModel) -> Bool {
        ShortcutAction.allCases.contains {
            matches(query, action: $0, binding: model.currentShortcut(for: $0))
        }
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
