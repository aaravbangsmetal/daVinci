import DaVinciKit
import Foundation

@MainActor
enum SettingsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        patchChecks(check)
        mergeChecks(check)
        modelChecks(check)
        recorderChecks(check)
        machineChecks(check)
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
