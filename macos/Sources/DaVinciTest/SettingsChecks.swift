import AppKit
import DaVinciKit
import Foundation

@MainActor
enum SettingsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        sidebarChecks(check)
        sourceChecks(check)
        terminalCatalogChecks(check)
        translucencyChecks(check)
        shortcutDisplayChecks(check)
        roundTripChecks(check)
        patchChecks(check)
        mergeChecks(check)
        modelChecks(check)
        recorderChecks(check)
        machineChecks(check)
    }

    private static func sidebarChecks(_ check: (String, Bool) -> Void) {
        let expected = [
            ["general", "interface", "themes", "terminal"],
            ["shortcuts", "notifications", "machines"],
            ["developer"],
        ]
        check(
            "settings sidebar: the groups and their order",
            SettingsView.sectionGroups == expected
        )
        check(
            "settings sidebar: every section appears once",
            SettingsView.sectionNames.count == 8
                && Set(SettingsView.sectionNames).count == 8
        )

        let sections = SettingsView.sectionNames
        let appearanceSections = sections.filter {
            SettingsView.controls(in: $0).contains("appearance")
        }
        check(
            "settings sidebar: appearance is only in Themes",
            appearanceSections == ["themes"]
                && !SettingsView.controls(in: "interface").contains("appearance")
        )
        let controlCounts = Dictionary(grouping: sections.flatMap {
            SettingsView.controls(in: $0).map { $0 }
        }) { $0 }.mapValues(\.count)
        check(
            "settings sidebar: each control lives in one pane",
            controlCounts.values.allSatisfy { $0 == 1 }
        )

        let symbols = sections.compactMap { SettingsView.symbol(for: $0) }
        check(
            "settings sidebar: every symbol resolves and is distinct",
            symbols.count == sections.count
                && Set(symbols).count == symbols.count
                && symbols.allSatisfy {
                    NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
                }
        )
        check(
            "settings sidebar: the window title follows the pane",
            SettingsView.title(for: "machines") == "Remote Hosts"
                && SettingsView.title(for: "themes") == "Themes"
        )
    }

    private static func sourceChecks(_ check: (String, Bool) -> Void) {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit/Settings")
        let pane = (try? String(contentsOf: sources.appendingPathComponent("SettingsPane.swift"), encoding: .utf8)) ?? ""
        let panes = (try? String(contentsOf: sources.appendingPathComponent("SettingsPanes.swift"), encoding: .utf8)) ?? ""
        check(
            "settings sidebar: no icon tiles or gradients remain",
            !pane.contains(".gradient")
                && !pane.contains("settingsTile")
                && !pane.contains("settingsGlyph")
        )
        check(
            "settings themes: the old appearance buttons are gone",
            !panes.contains("Always Light")
                && !panes.contains("Always Dark")
                && !panes.contains("Use System")
                && !panes.contains("Record Shortcut")
        )
    }

    private static func terminalCatalogChecks(_ check: (String, Bool) -> Void) {
        let choices = TerminalFontCatalog.choices(installed: ["Menlo", "PT Mono"], current: "")
        check(
            "settings terminal: SF Mono is first with an empty value",
            choices.first == TerminalFontCatalog.system
                && choices.first?.name == "SF Mono"
                && choices.first?.family == ""
        )
        check(
            "settings terminal: installed families follow the system face",
            choices.dropFirst().map(\.name) == ["Menlo", "PT Mono"]
        )
        check(
            "settings terminal: the system face is not repeated as a family",
            TerminalFontCatalog.choices(installed: ["SF Mono", "Menlo"], current: "")
                .map(\.name) == ["SF Mono", "Menlo"]
        )
        check(
            "settings terminal: a missing current family stays selectable",
            TerminalFontCatalog.choices(installed: ["Menlo"], current: "Missing Face")
                .map(\.family) == ["", "Missing Face", "Menlo"]
        )
        check(
            "settings terminal: every entry is a named face",
            choices.allSatisfy { !$0.name.isEmpty && !$0.name.hasPrefix(".") }
        )
        let installed = TerminalFontCatalog.installedChoices()
        check(
            "settings terminal: the installed picker starts with SF Mono and lists a family",
            installed.first == TerminalFontCatalog.system && installed.count > 1
        )
    }

    private static func translucencyChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings interface: translucency is unavailable with Reduce Transparency",
            !TranslucencyAvailability.isEnabled(reduceTransparency: true)
                && TranslucencyAvailability.isEnabled(reduceTransparency: false)
        )
    }

    private static func shortcutDisplayChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings shortcuts: an unbound action shows None",
            ShortcutRecorderDisplay.title(for: nil, isRecording: false) == "None"
        )
        check(
            "settings shortcuts: clicking asks for a chord",
            ShortcutRecorderDisplay.title(for: nil, isRecording: true) == "Type Shortcut\u{2026}"
        )
        let chord = ShortcutBinding([.command, .shift], .d)
        check(
            "settings shortcuts: a bound action shows its glyphs",
            ShortcutRecorderDisplay.title(for: chord, isRecording: false) == chord.display
        )

        check(
            "settings shortcuts: the search matches a title",
            ShortcutFilter.matches("Split Right", action: .splitRight, binding: nil)
                && !ShortcutFilter.matches("no such action", action: .splitRight, binding: nil)
        )
        check(
            "settings shortcuts: the search matches a key chord",
            ShortcutFilter.matches("shift", action: .splitRight, binding: chord)
        )

        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            check(
                "settings shortcuts: the window search keeps the pane visible",
                ShortcutFilter.matches("Command Palette", model: model)
                    && !ShortcutFilter.matches("no such action", model: model)
            )
        }
    }

    private static func roundTripChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)

            model.paneDimInactive = false
            model.commit(.paneDimInactive)
            _ = waitUntil(2) { !model.isSaving }
            model.paneTranslucent = true
            model.commit(.paneTranslucent)
            _ = waitUntil(2) { !model.isSaving }
            model.cursorBlink = false
            model.commit(.cursorBlink)
            _ = waitUntil(2) { !model.isSaving }
            model.hideMouseWhileTyping = false
            model.commit(.hideMouseWhileTyping)
            _ = waitUntil(2) { !model.isSaving }
            model.cursorColor = .accent
            model.commitCursorColor()
            _ = waitUntil(2) { !model.isSaving }
            model.fontFamily = "Menlo"
            model.commitFontFamily()
            _ = waitUntil(2) { !model.isSaving }
            model.fontSize = 15
            model.commitFontSize()
            _ = waitUntil(2) { !model.isSaving }
            model.appearance = .dark
            model.commitAppearance()
            _ = waitUntil(2) { !model.isSaving }

            guard let data = try? Data(contentsOf: url),
                  let final = try? ConfigLoader.parse(data)
            else {
                check("settings round trip: the new controls write their keys", false)
                return
            }
            check(
                "settings round trip: the interface toggles write their keys",
                final.paneDimInactive == false && final.paneTranslucent == true
            )
            check(
                "settings round trip: the cursor controls write their keys",
                final.cursorBlink == false
                    && final.hideMouseWhileTyping == false
                    && final.cursorColor == .accent
            )
            check(
                "settings round trip: the font and appearance write their keys",
                final.terminalFontFamily == "Menlo"
                    && final.terminalFontSize == 15
                    && final.appearance == .dark
            )

            model.fontFamily = ""
            model.commitFontFamily()
            _ = waitUntil(2) { !model.isSaving }
            guard let empty = try? Data(contentsOf: url),
                  let emptyText = String(data: empty, encoding: .utf8),
                  let emptied = try? ConfigLoader.parse(empty)
            else {
                check("settings round trip: SF Mono writes an empty family", false)
                return
            }
            check(
                "settings round trip: SF Mono writes an empty family",
                emptied.terminalFontFamily.isEmpty
                    && emptyText.contains("terminal.font.family = \"\"")
            )
        }
    }

    private static func patchChecks(_ check: (String, Bool) -> Void) {
        let text = """
        # keep this comment
        appearance = "light"
        terminal.font.size = 13
        # and this one

        """
        let patched = ConfigTextPatch.applying(
            [.string("appearance", "dark")],
            to: text
        )
        check(
            "settings patch: an edit keeps comments and other settings",
            patched.contains("# keep this comment")
                && patched.contains("# and this one")
                && patched.contains("terminal.font.size = 13")
                && patched.contains("appearance = \"dark\"")
        )
        check(
            "settings patch: an edit does not duplicate the line",
            patched.components(separatedBy: "appearance =").count == 2
        )

        let added = ConfigTextPatch.applying(
            [.boolean("history.save", false)],
            to: "appearance = \"system\"\n"
        )
        check(
            "settings patch: a missing key is appended",
            added.contains("history.save = false")
        )

        let removed = ConfigTextPatch.applying(
            [ConfigEdit(key: "history.save", value: nil)],
            to: "appearance = \"dark\"\nhistory.save = false\n"
        )
        check(
            "settings patch: a nil edit removes the line",
            !removed.contains("history.save")
                && removed.contains("appearance = \"dark\"")
        )

        let untouched = ConfigTextPatch.applying([], to: text)
        check("settings patch: no edits leave the text alone", untouched == text)
    }

    private static func mergeChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            write(
                "# a hand comment\nterminal.font.size = 18\n",
                to: url
            )
            let result = ConfigWriter.write([.string("appearance", "dark")], to: url)
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8),
                  let config = try? ConfigLoader.parse(data),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
            else {
                check("settings merge: a UI edit keeps a hand edit", false)
                return
            }
            check(
                "settings merge: a UI edit keeps a hand edit",
                config.terminalFontSize == 18
                    && config.appearance == .dark
                    && text.contains("# a hand comment")
            )
            check("settings merge: a UI save is private", mode == 0o600)
        }

        withTemporaryConfig { url in
            _ = ConfigWriter.write([.string("appearance", "dark")], to: url)
            // A whole-file save from another editor keeps the setting it did
            // not touch.
            write("appearance = \"dark\"\nterminal.font.size = 15\n", to: url)
            guard let data = try? Data(contentsOf: url),
                  let config = try? ConfigLoader.parse(data)
            else {
                check("settings merge: a hand edit keeps a UI edit", false)
                return
            }
            check(
                "settings merge: a hand edit keeps a UI edit",
                config.appearance == .dark && config.terminalFontSize == 15
            )
        }

        withTemporaryConfig { url in
            let original = Data("appearance = \"purple\"\n".utf8)
            try? original.write(to: url)
            let result = ConfigWriter.write([.number("terminal.font.size", 16)], to: url)
            let after = try? Data(contentsOf: url)
            if case .failure(let error) = result {
                check(
                    "settings merge: a broken hand edit is left alone",
                    after == original
                        && error == .invalid(
                            ConfigError(
                                line: 1,
                                reason: "appearance must be \"system\", \"light\" or \"dark\""
                            )
                        )
                )
            } else {
                check("settings merge: a broken hand edit is left alone", false)
            }
        }

        withTemporaryConfig { url in
            try? FileManager.default.removeItem(at: url)
            let result = ConfigWriter.write([.string("appearance", "dark")], to: url)
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8),
                  let config = try? ConfigLoader.parse(data)
            else {
                check("settings merge: a save recreates a deleted file", false)
                return
            }
            check(
                "settings merge: a save recreates a deleted file",
                config.appearance == .dark
                    && config.historySave
                    && text.contains("daVinci configuration")
            )
        }

        withTemporaryConfig { url in
            write(
                "shortcut.new-tab = \"cmd+t\"\nshortcut.find = \"cmd+f\"\n",
                to: url
            )
            let result = ConfigWriter.write(
                [.shortcut(.find, ShortcutBinding(.command, .r))],
                to: url
            )
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let config = try? ConfigLoader.parse(data)
            else {
                check("settings merge: one shortcut keeps the rest", false)
                return
            }
            check(
                "settings merge: one shortcut keeps the rest",
                config.shortcuts.binding(for: .newTab) == ShortcutBinding(.command, .t)
                    && config.shortcuts.binding(for: .find) == ShortcutBinding(.command, .r)
            )
        }
    }

    private static func modelChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            write("appearance = \"light\"\nterminal.font.size = 18\n", to: url)
            guard let config = try? ConfigLoader.parse(Data(contentsOf: url)) else {
                check("settings model: external edits reach untouched fields", false)
                return
            }
            let model = SettingsModel(url: url, config: config)

            // A field the user has typed but not committed is a pending edit;
            // an external change must not replace it.
            model.fontFamily = "Dirty Mono"
            write("appearance = \"light\"\nterminal.font.size = 20\n", to: url)
            // Feed the parsed result the way the config watcher would after a
            // hand edit.
            if let next = try? ConfigLoader.parse(Data(contentsOf: url)) {
                model.applyExternal(next)
            }
            check(
                "settings model: external edits reach untouched fields",
                model.fontSize == 20
            )
            check(
                "settings model: an external edit keeps a pending field",
                model.fontFamily == "Dirty Mono"
            )

            model.appearance = .dark
            model.commitAppearance()
            _ = waitUntil(2) { !model.isSaving }

            guard let data = try? Data(contentsOf: url),
                  let after = try? ConfigLoader.parse(data)
            else {
                check("settings model: a UI edit keeps an external edit", false)
                return
            }
            check(
                "settings model: a UI edit keeps an external edit",
                after.appearance == .dark && after.terminalFontSize == 20
            )

            append("history.save = false\n", to: url)
            if let next = try? ConfigLoader.parse(Data(contentsOf: url)) {
                model.applyExternal(next)
            }
            check(
                "settings model: an external edit keeps the UI value",
                model.historySave == false && model.appearance == .dark
            )

            model.fontSize = 14
            model.commitFontSize()
            _ = waitUntil(2) { !model.isSaving }
            model.commitFontFamily()
            _ = waitUntil(2) { !model.isSaving }
            model.restoreWindowFrames = false
            model.commitRestoreWindowFrames()
            _ = waitUntil(2) { !model.isSaving }
            if let data = try? Data(contentsOf: url),
               let final = try? ConfigLoader.parse(data) {
                check(
                    "settings model: both edits survive the next save",
                    final.appearance == .dark
                        && final.terminalFontSize == 14
                        && final.terminalFontFamily == "Dirty Mono"
                        && final.historySave == false
                        && final.restoreWindowFrames == false
                )
            } else {
                check("settings model: both edits survive the next save", false)
            }
        }

        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            model.shortcutText[.newTab] = "cmd+d"
            model.commitShortcut(.newTab)
            _ = waitUntil(1) { !model.isSaving }
            check(
                "settings model: a conflicting shortcut is explained and reverted",
                model.saveError?.contains("conflicts") == true
                    && model.shortcutText[.newTab] == "cmd+n"
            )

            model.fontSize = 100
            model.commitFontSize()
            check(
                "settings model: an out-of-range size is reverted",
                model.saveError != nil && model.fontSize == 13
            )

            model.historySave = false
            model.commitHistorySave()
            _ = waitUntil(2) { !model.isSaving }
            if let data = try? Data(contentsOf: url),
               let config = try? ConfigLoader.parse(data) {
                check(
                    "settings model: the history switch is written",
                    config.historySave == false
                )
            } else {
                check("settings model: the history switch is written", false)
            }
        }
    }

    private static func recorderChecks(_ check: (String, Bool) -> Void) {
        let cmdShiftD = ShortcutBinding([.command, .shift], .d)
        check(
            "shortcut recorder: Escape cancels",
            ShortcutRecording.outcome(for: ShortcutBinding([], .escape)) == .cancel
        )
        check(
            "shortcut recorder: Delete clears",
            ShortcutRecording.outcome(for: ShortcutBinding([], .delete)) == .clear
                && ShortcutRecording.outcome(for: ShortcutBinding([], .forwardDelete)) == .clear
        )
        check(
            "shortcut recorder: a chord records",
            ShortcutRecording.outcome(for: cmdShiftD) == .record(cmdShiftD)
        )
        check(
            "shortcut recorder: a bare key or Shift alone is refused",
            ShortcutRecording.outcome(for: ShortcutBinding([], .d)) == .reject
                && ShortcutRecording.outcome(for: ShortcutBinding([.shift], .d)) == .reject
                && ShortcutRecording.outcome(for: nil) == .reject
        )
        check("shortcut recorder: glyph display", cmdShiftD.display == "\u{21E7}\u{2318}D")

        // A recorded chord is written in file form and survives a relaunch:
        // a fresh model built from the reparsed file shows the same binding.
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            model.setShortcut(.splitDown, to: ShortcutBinding([.command, .option], .j))
            _ = waitUntil(2) { !model.isSaving }
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            check("shortcut recorder: file keeps the cmd+key form", text.contains("cmd+opt+j") || text.contains("opt+cmd+j"))
            guard let data = try? Data(contentsOf: url), let reloaded = try? ConfigLoader.parse(data) else {
                check("shortcut recorder: a recorded chord survives relaunch", false)
                return
            }
            let relaunched = SettingsModel(url: url, config: reloaded)
            check(
                "shortcut recorder: a recorded chord survives relaunch",
                relaunched.currentShortcut(for: .splitDown) == ShortcutBinding([.command, .option], .j)
            )

            relaunched.setShortcut(.splitDown, to: nil)
            _ = waitUntil(2) { !relaunched.isSaving }
            let cleared = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
            check(
                "shortcut recorder: a cleared chord is saved as none",
                cleared.map { $0.shortcuts.binding(for: .splitDown) == nil } == true
            )

            relaunched.restoreDefaultShortcut(.splitDown)
            _ = waitUntil(2) { !relaunched.isSaving }
            let restored = (try? Data(contentsOf: url)).flatMap { try? ConfigLoader.parse($0) }
            check(
                "shortcut recorder: reset restores the default",
                restored?.shortcuts.binding(for: .splitDown) == ShortcutRegistry.defaults.binding(for: .splitDown)
            )
        }
    }

    private static func machineChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { config in
            let url = config.deletingLastPathComponent().appendingPathComponent("machines.toml")
            guard let first = MachineHost(rawValue: "dev@build.example.com:2222"),
                  let second = MachineHost(rawValue: "ci.example.com")
            else {
                check("settings machines: test hosts parse", false)
                return
            }
            SavedMachineStore.save(SavedMachine(host: first, identityFile: "/tmp/id_test"), to: url)
            SavedMachineStore.save(SavedMachine(host: second), to: url)
            let removed = MachineListModel.remove(first, from: url)
            let left = SavedMachineStore.load(from: url)
            check(
                "settings machines: remove drops only that host",
                removed && left == [SavedMachine(host: second)]
            )
            check(
                "settings machines: removing a missing host keeps the rest",
                MachineListModel.remove(first, from: url)
                    && SavedMachineStore.load(from: url) == [SavedMachine(host: second)]
            )
        }
    }

    private static func withTemporaryConfig(_ body: (URL) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-settings-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        body(directory.appendingPathComponent(ConfigFile.fileName))
    }

    private static func write(_ text: String, to url: URL) {
        try? Data(text.utf8).write(to: url, options: [.atomic])
    }

    private static func append(_ text: String, to url: URL) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }

    private static func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}
