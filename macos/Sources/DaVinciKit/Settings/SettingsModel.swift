import Foundation
import TerminalView

/// Runs a settings save off the main actor. The file is small, but a slow or
/// full disk must never stall a keystroke or a redraw.
public final class ConfigWriteService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "davinci.config.write")

    public init() {}

    public func write(
        _ edits: [ConfigEdit],
        to url: URL,
        completion: @escaping @Sendable (Result<Void, ConfigWriteError>) -> Void
    ) {
        queue.async {
            let result = ConfigWriter.write(edits, to: url)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }
}

/// The settings window's editable copy of `config.toml`. A save sends only the
/// keys the user changed; `ConfigWriter` merges them into the current file so
/// a hand edit made in another editor is not replaced by stale values.
@MainActor
public final class SettingsModel: ObservableObject {
    @Published public var fontFamily: String
    @Published public var fontSize: Double
    @Published public var fontWeight: TerminalFontWeight
    @Published public var appearance: AppearanceMode
    @Published public var restoreWindowFrames: Bool
    @Published public var historySave: Bool
    @Published public var showWindowOnLaunch: Bool
    @Published public var copyOnSelect: Bool
    @Published public var paneDimInactive: Bool
    @Published public var paneMaterial: PaneMaterial
    @Published public var paneHeaderControls: PaneHeaderControls
    @Published public var cursorColor: CursorColorMode
    @Published public var cursorBlink: Bool
    @Published public var hideMouseWhileTyping: Bool
    @Published public var developerMode: Bool
    @Published public var shortcutText: [ShortcutAction: String]

    @Published public private(set) var saveError: String?
    @Published public private(set) var externalError: String?
    @Published public private(set) var isSaving = false

    public private(set) var config: AppConfig

    public var fileURL: URL { url }

    private let url: URL
    private let service: ConfigWriteService
    private var lastSaved: AppConfig

    public init(
        url: URL,
        config: AppConfig,
        service: ConfigWriteService = ConfigWriteService()
    ) {
        self.url = url
        self.config = config
        self.lastSaved = config
        self.service = service
        self.fontFamily = config.terminalFontFamily
        self.fontSize = config.terminalFontSize
        self.fontWeight = config.terminalFontWeight
        self.appearance = config.appearance
        self.restoreWindowFrames = config.restoreWindowFrames
        self.historySave = config.historySave
        self.showWindowOnLaunch = config.showWindowOnLaunch
        self.copyOnSelect = config.copyOnSelect
        self.paneDimInactive = config.paneDimInactive
        self.paneMaterial = config.paneMaterial
        self.paneHeaderControls = config.paneHeaderControls
        self.cursorColor = config.cursorColor
        self.cursorBlink = config.cursorBlink
        self.hideMouseWhileTyping = config.hideMouseWhileTyping
        self.developerMode = config.developerMode
        self.shortcutText = Self.texts(for: config.shortcuts)
    }

    /// Fold in a configuration that came from the file watcher. A field the
    /// user has already changed stays as typed; every untouched field follows
    /// the external edit.
    public func applyExternal(_ next: AppConfig) {
        let previous = lastSaved
        if fontFamily == previous.terminalFontFamily { fontFamily = next.terminalFontFamily }
        if fontSize == previous.terminalFontSize { fontSize = next.terminalFontSize }
        if fontWeight == previous.terminalFontWeight { fontWeight = next.terminalFontWeight }
        if appearance == previous.appearance { appearance = next.appearance }
        if restoreWindowFrames == previous.restoreWindowFrames {
            restoreWindowFrames = next.restoreWindowFrames
        }
        if historySave == previous.historySave { historySave = next.historySave }
        if cursorColor == previous.cursorColor { cursorColor = next.cursorColor }
        if paneMaterial == previous.paneMaterial { paneMaterial = next.paneMaterial }
        if paneHeaderControls == previous.paneHeaderControls {
            paneHeaderControls = next.paneHeaderControls
        }
        for flag in BoolSetting.allCases where self[keyPath: flag.model] == previous[keyPath: flag.config] {
            self[keyPath: flag.model] = next[keyPath: flag.config]
        }

        let oldTexts = Self.texts(for: previous.shortcuts)
        let newTexts = Self.texts(for: next.shortcuts)
        for action in ShortcutAction.allCases
        where shortcutText[action] == oldTexts[action] {
            shortcutText[action] = newTexts[action]
        }

        lastSaved = next
        config = next
    }

    public func applyExternalError(_ error: ConfigError?) {
        externalError = error?.description
    }

    public func commitFontFamily() {
        let family = fontFamily
        guard family.utf8.count <= ConfigLoader.maxFontFamilyBytes,
              !family.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else {
            saveError =
                "terminal.font.family must be at most "
                + "\(ConfigLoader.maxFontFamilyBytes) bytes with no control characters"
            fontFamily = lastSaved.terminalFontFamily
            return
        }
        guard family != lastSaved.terminalFontFamily else { return }
        var updated = lastSaved
        updated.terminalFontFamily = family
        save([.string("terminal.font.family", family)], updated: updated)
    }

    public func commitFontSize() {
        let size = fontSize
        guard size.isFinite, (8.0...72.0).contains(size) else {
            saveError = "terminal.font.size must be a number from 8 through 72"
            fontSize = lastSaved.terminalFontSize
            return
        }
        guard size != lastSaved.terminalFontSize else { return }
        var updated = lastSaved
        updated.terminalFontSize = size
        save([.number("terminal.font.size", size)], updated: updated)
    }

    public func commitFontWeight() {
        let weight = fontWeight
        guard weight != lastSaved.terminalFontWeight else { return }
        var updated = lastSaved
        updated.terminalFontWeight = weight
        save([.string("terminal.font.weight", weight.rawValue)], updated: updated)
    }

    public func commitAppearance() {
        let mode = appearance
        guard mode != lastSaved.appearance else { return }
        var updated = lastSaved
        updated.appearance = mode
        save([.string("appearance", mode.rawValue)], updated: updated)
    }

    public func commitRestoreWindowFrames() {
        let enabled = restoreWindowFrames
        guard enabled != lastSaved.restoreWindowFrames else { return }
        var updated = lastSaved
        updated.restoreWindowFrames = enabled
        save([.boolean("window.restoreFrames", enabled)], updated: updated)
    }

    public func commitHistorySave() {
        let enabled = historySave
        guard enabled != lastSaved.historySave else { return }
        var updated = lastSaved
        updated.historySave = enabled
        save([.boolean("history.save", enabled)], updated: updated)
    }

    public func commitPaneMaterial() {
        let material = paneMaterial
        guard material != lastSaved.paneMaterial else { return }
        var updated = lastSaved
        updated.paneMaterial = material
        save([.string("pane.material", material.rawValue)], updated: updated)
    }

    public func commitPaneHeaderControls() {
        let mode = paneHeaderControls
        guard mode != lastSaved.paneHeaderControls else { return }
        var updated = lastSaved
        updated.paneHeaderControls = mode
        save([.string("pane.headerControls", mode.rawValue)], updated: updated)
    }

    public func commitCursorColor() {
        let mode = cursorColor
        guard mode != lastSaved.cursorColor else { return }
        var updated = lastSaved
        updated.cursorColor = mode
        save([.string("terminal.cursor.color", mode.rawValue)], updated: updated)
    }

    /// Saves one of the plain on/off settings that need no validation.
    public func commit(_ flag: BoolSetting) {
        let value = self[keyPath: flag.model]
        guard value != lastSaved[keyPath: flag.config] else { return }
        var updated = lastSaved
        updated[keyPath: flag.config] = value
        save([.boolean(flag.key, value)], updated: updated)
    }

    public func commitShortcut(_ action: ShortcutAction) {
        let typed = shortcutText[action] ?? "none"
        let binding: ShortcutBinding?
        do {
            binding = try Self.parseShortcut(typed)
        } catch let error as ShortcutBindingError {
            saveError = "shortcut.\(action.rawValue) \(error.description)"
            shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
            return
        } catch {
            saveError = "shortcut.\(action.rawValue) could not be read"
            shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
            return
        }

        let load = lastSaved.shortcuts.applying([
            ShortcutOverride(line: 1, action: action, binding: binding)
        ])
        if let error = load.errors.first {
            saveError = error.reason
            shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
            return
        }
        guard binding != lastSaved.shortcuts.binding(for: action) else { return }

        var updated = lastSaved
        updated.shortcuts = load.registry
        save([.shortcut(action, binding)], updated: updated)
    }

    /// Every binding back to the shipped defaults, as one save.
    public func restoreAllDefaultShortcuts() {
        var edits: [ConfigEdit] = []
        for action in ShortcutAction.allCases
        where lastSaved.shortcuts.binding(for: action) != defaultShortcut(for: action) {
            edits.append(.shortcut(action, defaultShortcut(for: action)))
        }
        guard !edits.isEmpty else { return }
        var updated = lastSaved
        updated.shortcuts = .defaults
        save(edits, updated: updated)
    }

    public var hasCustomShortcuts: Bool {
        lastSaved.shortcuts != .defaults
    }

    /// The binding a recorder records or clears. `nil` gives the chord back to
    /// the program. The file keeps the `cmd+shift+d` form.
    public func setShortcut(_ action: ShortcutAction, to binding: ShortcutBinding?) {
        shortcutText[action] = Self.text(for: binding)
        commitShortcut(action)
    }

    /// The binding the app ships with, for the reset button.
    public func defaultShortcut(for action: ShortcutAction) -> ShortcutBinding? {
        ShortcutRegistry.defaults.binding(for: action)
    }

    public func currentShortcut(for action: ShortcutAction) -> ShortcutBinding? {
        lastSaved.shortcuts.binding(for: action)
    }

    public func restoreDefaultShortcut(_ action: ShortcutAction) {
        setShortcut(action, to: defaultShortcut(for: action))
    }

    public func resetShortcut(_ action: ShortcutAction) {
        shortcutText[action] = Self.text(for: lastSaved.shortcuts.binding(for: action))
        saveError = nil
    }

    private func save(_ edits: [ConfigEdit], updated: AppConfig) {
        let previous = lastSaved
        isSaving = true
        saveError = nil
        service.write(edits, to: url) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSaving = false
                switch result {
                case .success:
                    self.lastSaved = updated
                    self.config = updated
                    self.shortcutText = Self.texts(for: updated.shortcuts)
                case .failure(let error):
                    self.saveError = error.description
                    self.lastSaved = previous
                    self.fontFamily = previous.terminalFontFamily
                    self.fontSize = previous.terminalFontSize
                    self.fontWeight = previous.terminalFontWeight
                    self.appearance = previous.appearance
                    self.restoreWindowFrames = previous.restoreWindowFrames
                    self.historySave = previous.historySave
                    self.cursorColor = previous.cursorColor
                    self.paneMaterial = previous.paneMaterial
                    self.paneHeaderControls = previous.paneHeaderControls
                    for flag in BoolSetting.allCases {
                        self[keyPath: flag.model] = previous[keyPath: flag.config]
                    }
                    self.shortcutText = Self.texts(for: previous.shortcuts)
                }
            }
        }
    }

    private static func parseShortcut(_ text: String) throws -> ShortcutBinding? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased() == "none" || trimmed.isEmpty { return nil }
        if trimmed.hasPrefix("\"") || trimmed.hasSuffix("\"") {
            return try ShortcutFile.binding(from: trimmed)
        }
        return try ShortcutBinding.parse(trimmed)
    }

    private static func texts(for registry: ShortcutRegistry) -> [ShortcutAction: String] {
        Dictionary(
            uniqueKeysWithValues: ShortcutAction.allCases.map {
                ($0, text(for: registry.binding(for: $0)))
            }
        )
    }

    private static func text(for binding: ShortcutBinding?) -> String {
        binding?.description ?? "none"
    }
}

/// The on/off settings that share one save path. Each names its file key,
/// the model field the form edits and the config field it saves to.
public enum BoolSetting: CaseIterable, Sendable {
    case showWindowOnLaunch
    case copyOnSelect
    case paneDimInactive
    case cursorBlink
    case hideMouseWhileTyping
    case developerMode

    public var key: String {
        switch self {
        case .showWindowOnLaunch: "window.showOnLaunch"
        case .copyOnSelect: "terminal.copyOnSelect"
        case .paneDimInactive: "pane.dimInactive"
        case .cursorBlink: "terminal.cursor.blink"
        case .hideMouseWhileTyping: "terminal.mouse.hideWhileTyping"
        case .developerMode: "developer.mode"
        }
    }

    @MainActor
    var model: ReferenceWritableKeyPath<SettingsModel, Bool> {
        switch self {
        case .showWindowOnLaunch: \.showWindowOnLaunch
        case .copyOnSelect: \.copyOnSelect
        case .paneDimInactive: \.paneDimInactive
        case .cursorBlink: \.cursorBlink
        case .hideMouseWhileTyping: \.hideMouseWhileTyping
        case .developerMode: \.developerMode
        }
    }

    var config: WritableKeyPath<AppConfig, Bool> {
        switch self {
        case .showWindowOnLaunch: \.showWindowOnLaunch
        case .copyOnSelect: \.copyOnSelect
        case .paneDimInactive: \.paneDimInactive
        case .cursorBlink: \.cursorBlink
        case .hideMouseWhileTyping: \.hideMouseWhileTyping
        case .developerMode: \.developerMode
        }
    }
}
