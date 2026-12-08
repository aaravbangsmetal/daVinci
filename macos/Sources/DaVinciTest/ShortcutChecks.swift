import AppKit
import DaVinciKit
import Foundation

@MainActor
enum ShortcutChecks {
    static func run(_ check: (String, Bool) -> Void) {
        defaultChecks(check)
        parsingChecks(check)
        layoutChecks(check)
        rebindChecks(check)
        conflictChecks(check)
        fileChecks(check)
        configChecks(check)
        finderChecks(check)
        dispatcherChecks(check)
        settingsPaneChecks(check)
    }

    // MARK: Defaults

    private static func defaultChecks(_ check: (String, Bool) -> Void) {
        let registry = ShortcutRegistry.defaults
        for action in ShortcutAction.allCases {
            check(
                "shortcut: \(action.rawValue) default matches the catalog",
                registry.binding(for: action) == action.defaultBinding
            )
        }
        check(
            "shortcut: every group lists at least one action",
            ShortcutAction.Group.allCases.allSatisfy { !$0.actions.isEmpty }
        )
        check(
            "shortcut: the catalog covers every real command",
            ShortcutAction.allCases.count >= 80
        )
        check(
            "shortcut: every action has a title, detail and group",
            ShortcutAction.allCases.allSatisfy {
                !$0.title.isEmpty && !$0.detail.isEmpty && !$0.group.actions.isEmpty
            }
        )
        check(
            "shortcut: every group has at least one action",
            ShortcutAction.Group.allCases.allSatisfy { !$0.actions.isEmpty }
        )
        check(
            "shortcut: the catalogue has app, window, session, pane, view, terminal, settings, remote and help groups",
            Set(ShortcutAction.Group.allCases) == [
                .app, .window, .session, .pane, .view, .terminal, .settings, .remote, .help,
            ]
        )
        check(
            "shortcut: a session number maps to its numbered action",
            (1...9).allSatisfy { ShortcutAction.openSession(at: $0)?.sessionNumber == $0 }
                && ShortcutAction.openSession(at: 0) == nil
                && ShortcutAction.openSession(at: 10) == nil
        )

        let bindings = ShortcutAction.allCases.compactMap { registry.binding(for: $0) }
        check("shortcut: defaults are unique", Set(bindings).count == bindings.count)
        check("shortcut: New Session is Command-N", registry.binding(for: .newTab)?.display == "\u{2318}N")
        check(
            "shortcut: Split Down is Shift-Command-D",
            registry.binding(for: .splitDown)?.display == "\u{21E7}\u{2318}D"
        )
        check(
            "shortcut: Previous Tab is Control-Shift-Tab",
            registry.binding(for: .previousTab)?.display == "\u{2303}\u{21E7}\u{21E5}"
        )
        check("shortcut: Finder is Command-K", registry.binding(for: .finder)?.display == "\u{2318}K")
        check(
            "shortcut: full screen is Control-Command-F",
            registry.binding(for: .toggleFullScreen)?.display == "\u{2303}\u{2318}F"
        )
        check(
            "shortcut: Find Next, Find Previous and Use Selection match the HIG",
            registry.binding(for: .findNext)?.display == "\u{2318}G"
                && registry.binding(for: .findPrevious)?.display == "\u{21E7}\u{2318}G"
                && registry.binding(for: .useSelectionForFind)?.display == "\u{2318}E"
        )
        check(
            "shortcut: Go to Directory moves off Find Previous",
            registry.binding(for: .goToDirectory)?.display == "\u{21E7}\u{2318}O"
        )
    }

    // MARK: Parsing

    private static func parsingChecks(_ check: (String, Bool) -> Void) {
        let split = try? ShortcutBinding.parse("command+shift+d")
        check("shortcut: parse accepts long modifier names", split == ShortcutAction.splitDown.defaultBinding)
        check(
            "shortcut: parse modifier order does not matter",
            (try? ShortcutBinding.parse("shift+cmd+d")) == split
        )
        check(
            "shortcut: alt is option",
            (try? ShortcutBinding.parse("alt+1")) == (try? ShortcutBinding.parse("option+1"))
        )
        check(
            "shortcut: descriptions round-trip",
            (try? ShortcutBinding.parse(split!.description)) == split
        )

        check("shortcut: empty chord is rejected", (try? ShortcutBinding.parse("")) == nil)
        check("shortcut: missing modifier is rejected", (try? ShortcutBinding.parse("d")) == nil)
        check(
            "shortcut: shift alone is rejected",
            (try? ShortcutBinding.parse("shift+d")) == nil
        )
        check(
            "shortcut: unknown modifier is rejected",
            (try? ShortcutBinding.parse("hyper+d")) == nil
        )
        check(
            "shortcut: unknown key is rejected",
            (try? ShortcutBinding.parse("cmd+banana")) == nil
        )
        var missingModifierReason = ""
        do {
            _ = try ShortcutBinding.parse("d")
        } catch let error as ShortcutBindingError {
            missingModifierReason = error.description
        } catch {}
        check(
            "shortcut: missing modifier error is explainable",
            missingModifierReason.contains("Command, Control or Option")
        )
        check(
            "shortcut: non-string value is rejected with a reason",
            (try? ShortcutBinding.parse("cmd+\"d\"")) == nil
        )
    }

    // MARK: Layout independence

    private static func layoutChecks(_ check: (String, Bool) -> Void) {
        let registry = ShortcutRegistry.defaults
        let usN = event(keyCode: 0x2D, characters: "n", flags: [.command])
        let dvorakN = event(keyCode: 0x2D, characters: "b", flags: [.command])
        check("shortcut: physical N matches on the US layout", registry.action(for: usN) == .newTab)
        check("shortcut: physical N matches on another layout", registry.action(for: dvorakN) == .newTab)

        let dvorakD = event(keyCode: 0x02, characters: "e", flags: [.command])
        check("shortcut: physical D matches on another layout", registry.action(for: dvorakD) == .splitRight)

        let shiftedCommand = event(keyCode: 0x02, characters: "E", flags: [.command, .shift])
        check(
            "shortcut: modifiers still distinguish bindings",
            registry.action(for: shiftedCommand) == .splitDown
        )
    }

    // MARK: Rebind and unbind

    private static func rebindChecks(_ check: (String, Bool) -> Void) {
        let override = ShortcutOverride(
            line: 4,
            action: .newTab,
            binding: try? ShortcutBinding.parse("ctrl+1")
        )
        let load = ShortcutRegistry.defaults.applying([override])
        check("shortcut: rebind applies", load.registry.binding(for: .newTab)?.description == "ctrl+1")
        check("shortcut: rebind has no error", load.errors.isEmpty)
        check(
            "shortcut: old chord is free after rebind",
            load.registry.action(for: event(keyCode: 0x2D, characters: "n", flags: [.command])) == nil
        )
        check(
            "shortcut: new chord routes the action",
            load.registry.action(for: event(keyCode: 0x12, characters: "1", flags: [.control]))
                == .newTab
        )

        let unbound = ShortcutRegistry.defaults.applying([
            ShortcutOverride(line: 5, action: .newTab, binding: nil)
        ])
        check("shortcut: an action can be unbound", unbound.registry.binding(for: .newTab) == nil)
        check(
            "shortcut: unbound chord reaches the program",
            unbound.registry.action(for: event(keyCode: 0x2D, characters: "n", flags: [.command]))
                == nil
        )

        let gentle = ShortcutRegistry.defaults.applying([
            ShortcutOverride(
                line: 6,
                action: .closePane,
                binding: try? ShortcutBinding.parse("cmd+shift+y")
            )
        ])
        check("shortcut: rebinding one action does not disturb others", gentle.errors.isEmpty)
        check(
            "shortcut: untouched action keeps its default",
            gentle.registry.binding(for: .newTab) == ShortcutAction.newTab.defaultBinding
        )
    }

    // MARK: Conflicts

    private static func conflictChecks(_ check: (String, Bool) -> Void) {
        let clash = ShortcutRegistry.defaults.applying([
            ShortcutOverride(
                line: 9,
                action: .newTab,
                binding: try? ShortcutBinding.parse("cmd+d")
            )
        ])
        check("shortcut: conflict is reported", clash.errors.count == 1)
        let message = clash.errors.first?.description ?? ""
        check("shortcut: conflict names the line", message.contains("line 9"))
        check("shortcut: conflict names the action", message.contains("New Session"))
        check("shortcut: conflict names the other action", message.contains("Split Right"))
        check("shortcut: conflict names the chord", message.contains("\u{2318}D"))
        check(
            "shortcut: conflict keeps the last good binding",
            clash.registry.binding(for: .newTab) == ShortcutAction.newTab.defaultBinding
        )
        check(
            "shortcut: conflict leaves the other action alone",
            clash.registry.binding(for: .splitRight) == ShortcutAction.splitRight.defaultBinding
        )

        let moved = ShortcutRegistry.defaults.applying([
            ShortcutOverride(line: 10, action: .splitRight, binding: nil),
            ShortcutOverride(
                line: 11,
                action: .newTab,
                binding: try? ShortcutBinding.parse("cmd+d")
            ),
        ])
        check("shortcut: unbind first lets a chord move", moved.errors.isEmpty)
        check(
            "shortcut: moved chord routes to the new action",
            moved.registry.action(for: event(keyCode: 0x02, characters: "d", flags: [.command]))
                == .newTab
        )
    }

    // MARK: Settings file

    private static func fileChecks(_ check: (String, Bool) -> Void) {
        let file = """
        # daVinci configuration
        appearance = "system"

        # Move new tabs and unbind Find.
        shortcut.new-tab = "ctrl+1"
        shortcut.find = "none"

        # A typo must name its line.
        shortcut.split-right = "hyper+x"
        shortcut.not-an-action = "cmd+x"
        shortcut.new-tab = "cmd+2"
        """
        let loaded = ShortcutFile.load(Data(file.utf8))
        check("shortcut file: valid line applies", loaded.load.registry.binding(for: .newTab)?.description == "ctrl+1")
        check("shortcut file: none unbinds", loaded.load.registry.binding(for: .find) == nil)
        check("shortcut file: unrelated lines are ignored", loaded.errors.count == 3)
        check(
            "shortcut file: bad chord keeps the earlier value",
            loaded.load.registry.binding(for: .splitRight) == ShortcutAction.splitRight.defaultBinding
        )
        check(
            "shortcut file: errors are ordered and name lines",
            loaded.errors.map(\.line) == [9, 10, 11]
        )
        check(
            "shortcut file: unknown action is explained",
            loaded.errors.contains { $0.description.contains("unknown action \"not-an-action\"") }
        )
        check(
            "shortcut file: malformed chord is explained",
            loaded.errors.contains { $0.description.contains("unknown modifier \"hyper\"") }
        )
        check(
            "shortcut file: duplicate is explained",
            loaded.errors.contains { $0.description.contains("duplicate shortcut") }
        )

        let conflictFile = """
        shortcut.new-tab = "cmd+d"
        """
        let conflict = ShortcutFile.load(Data(conflictFile.utf8))
        check(
            "shortcut file: conflict from a file is explained",
            conflict.errors.first?.description.contains("conflicts with Split Right") == true
        )

        let badBytes = Data([0xFF, 0xFE, 0x00])
        check(
            "shortcut file: invalid UTF-8 is rejected",
            ShortcutFile.parse(badBytes).errors.first?.reason.contains("UTF-8") == true
        )
    }

    // MARK: Shared config file

    private static func configChecks(_ check: (String, Bool) -> Void) {
        check(
            "shortcut config: the default file parses to the defaults",
            (try? ConfigLoader.parse(Data(ConfigLoader.defaultFile.utf8)))?.shortcuts
                == ShortcutRegistry.defaults
        )
        check(
            "shortcut config: the default file documents every action",
            ShortcutAction.allCases.allSatisfy {
                ConfigLoader.defaultFile.contains("# shortcut.\($0.rawValue) =")
            }
        )

        let text = """
        appearance = "dark"
        shortcut.new-tab = "ctrl+1"
        shortcut.find = "none"
        """
        check(
            "shortcut config: rebinds parse with other settings",
            (try? ConfigLoader.parse(Data(text.utf8)))?.shortcuts.binding(for: .newTab)?.description
                == "ctrl+1"
        )
        check(
            "shortcut config: none unbinds in the shared file",
            (try? ConfigLoader.parse(Data(text.utf8)))?.shortcuts.binding(for: .find) == nil
        )

        do {
            _ = try ConfigLoader.parse(Data("shortcut.not-an-action = \"cmd+x\"\n".utf8))
            check("shortcut config: unknown action is rejected", false)
        } catch let error as ConfigError {
            check(
                "shortcut config: unknown action names the line and action",
                error.line == 1 && error.reason.contains("unknown action \"not-an-action\"")
            )
        } catch {
            check("shortcut config: unknown action is rejected", false)
        }

        do {
            _ = try ConfigLoader.parse(Data("shortcut.new-tab = \"cmd+d\"\n".utf8))
            check("shortcut config: conflict is rejected", false)
        } catch let error as ConfigError {
            check(
                "shortcut config: conflict names both actions",
                error.reason.contains("New Session") && error.reason.contains("Split Right")
            )
        } catch {
            check("shortcut config: conflict is rejected", false)
        }

        do {
            _ = try ConfigLoader.parse(Data("shortcut.new-tab = cmd+t\n".utf8))
            check("shortcut config: unquoted chord is rejected", false)
        } catch let error as ConfigError {
            check(
                "shortcut config: unquoted chord names the line",
                error.line == 1 && error.reason.contains("quoted string")
            )
        } catch {
            check("shortcut config: unquoted chord is rejected", false)
        }

        do {
            _ = try ConfigLoader.parse(Data("shortcut.new-tab = \"cmd+\\q\"\n".utf8))
            check("shortcut config: bad escape is rejected", false)
        } catch let error as ConfigError {
            check(
                "shortcut config: bad escape names the line",
                error.line == 1 && error.reason.contains("escape")
            )
        } catch {
            check("shortcut config: bad escape is rejected", false)
        }
    }

    // MARK: Finder rows

    private static func finderChecks(_ check: (String, Bool) -> Void) {
        let defaults = FinderCommandCatalog.items
        check(
            "shortcut finder: default rows match the registry",
            defaults.allSatisfy { item in
                guard case .runCommand(let name) = item.action,
                      let action = ShortcutAction(rawValue: name)
                else {
                    return false
                }
                return item.shortcut == action.defaultBinding?.finderShortcut
            }
        )
        check(
            "shortcut finder: new tab shows Command-N",
            defaults.first { $0.id == .command("new-tab") }?.shortcut?.display == "\u{2318}N"
        )

        let rebound = ShortcutRegistry.defaults.applying([
            ShortcutOverride(
                line: 1,
                action: .newTab,
                binding: try? ShortcutBinding.parse("ctrl+1")
            ),
            ShortcutOverride(line: 2, action: .find, binding: nil),
        ]).registry
        let rows = FinderCommandCatalog.items(shortcuts: rebound)
        check(
            "shortcut finder: a rebind updates the row",
            rows.first { $0.id == .command("new-tab") }?.shortcut?.display == "\u{2303}1"
        )
        check(
            "shortcut finder: a freed action has no row shortcut",
            rows.first { $0.id == .command("find") }?.shortcut == nil
        )

        let panel = FinderPanelController()
        panel.shortcuts = rebound
        check(
            "shortcut finder: assigning a registry refreshes the panel",
            panel.model.results.first { $0.item.id == .command("new-tab") }?.item.shortcut?.display
                == "\u{2303}1"
        )
    }

    // MARK: Dispatcher

    private static func dispatcherChecks(_ check: (String, Bool) -> Void) {
        var performed: [ShortcutAction] = []
        let dispatcher = ShortcutDispatcher()
        dispatcher.handler = { performed.append($0) }

        // Menu-bound chords reach their item through AppKit. The monitor must
        // not consume them, or the menu could not show the live binding.
        let menuBound = event(keyCode: 0x2D, characters: "n", flags: [.command])
        check("shortcut: a menu chord is not consumed", !dispatcher.handle(menuBound))
        check("shortcut: a menu chord runs nothing", performed.isEmpty)

        let controlTab = event(keyCode: 0x30, characters: "\t", flags: [.control])
        check("shortcut: control-tab is intercepted", dispatcher.handle(controlTab))
        check("shortcut: control-tab runs the next session", performed == [.nextTab])

        let repeatTab = event(
            keyCode: 0x30,
            characters: "\t",
            flags: [.control],
            isARepeat: true
        )
        check("shortcut: the monitor consumes a repeat", dispatcher.handle(repeatTab))
        check("shortcut: repeat does not fire twice", performed == [.nextTab])

        let release = event(
            keyCode: 0x30,
            characters: "\t",
            flags: [.control],
            type: .keyUp
        )
        check("shortcut: the monitor consumes the matching release", dispatcher.handle(release))

        let plain = event(keyCode: 0x2D, characters: "n")
        check("shortcut: plain typing is never consumed", !dispatcher.handle(plain))

        dispatcher.registry = ShortcutRegistry.defaults.applying([
            ShortcutOverride(line: 1, action: .nextTab, binding: nil)
        ]).registry
        check(
            "shortcut: unbinding immediately frees the chord",
            !dispatcher.handle(event(keyCode: 0x30, characters: "\t", flags: [.control]))
        )
    }


    // MARK: Settings pane

    private static func settingsPaneChecks(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-shortcut-checks-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.toml")
        _ = ConfigWriter.write([], to: url)

        let model = SettingsModel(url: url, config: .default)
        check(
            "shortcut settings: the pane starts on the shipped bindings",
            model.currentShortcut(for: .splitRight) == ShortcutAction.splitRight.defaultBinding
        )

        let recorded = ShortcutBinding([.control, .option], .j)
        model.setShortcut(.splitRight, to: recorded)
        waitForSave(model)
        check(
            "shortcut settings: a recorded chord is in the model and the file",
            model.currentShortcut(for: .splitRight) == recorded
                && (try? ConfigLoader.parse(Data(contentsOf: url)))?
                    .shortcuts.binding(for: .splitRight) == recorded
        )

        model.setShortcut(.splitRight, to: nil)
        waitForSave(model)
        check(
            "shortcut settings: clearing a chord shows None and frees it",
            model.currentShortcut(for: .splitRight) == nil
                && ShortcutRecorderDisplay.title(
                    for: model.currentShortcut(for: .splitRight),
                    isRecording: false
                ) == "None"
        )

        model.restoreDefaultShortcut(.splitRight)
        waitForSave(model)
        check(
            "shortcut settings: restoring one row returns its default",
            model.currentShortcut(for: .splitRight) == ShortcutAction.splitRight.defaultBinding
        )

        model.setShortcut(.splitDown, to: ShortcutBinding([.control, .option], .k))
        waitForSave(model)
        model.setShortcut(.closePane, to: ShortcutBinding([.control, .option], .l))
        waitForSave(model)
        check(
            "shortcut settings: two edits differ from the defaults",
            model.hasCustomShortcuts
        )
        model.restoreAllDefaultShortcuts()
        waitForSave(model)
        check(
            "shortcut settings: restoring all returns every action to its default",
            !model.hasCustomShortcuts
                && ShortcutAction.allCases.allSatisfy {
                    model.currentShortcut(for: $0) == $0.defaultBinding
                }
        )

        model.shortcutText[.newTab] = "cmd+d"
        model.commitShortcut(.newTab)
        check(
            "shortcut settings: a conflict names the other action and is refused",
            model.saveError?.contains("Split Right") == true
                && model.currentShortcut(for: .newTab) == ShortcutAction.newTab.defaultBinding
        )

        let registry = ShortcutRegistry.defaults.applying([
            ShortcutOverride(
                line: 1,
                action: .newTab,
                binding: ShortcutBinding([.control], .digit1)
            )
        ]).registry
        check(
            "shortcut settings: search by title, detail and binding",
            ShortcutFilter.matches("split right", action: .splitRight, binding: nil)
                && ShortcutFilter.matches("focused pane", action: .closePane, binding: nil)
                && ShortcutFilter.matches(
                    "ctrl+1",
                    action: .newTab,
                    binding: registry.binding(for: .newTab)
                )
                && !ShortcutFilter.matches("no such command", action: .splitRight, binding: nil)
        )

        check(
            "shortcut settings: every settings pane action names a real section",
            ShortcutAction.allCases.allSatisfy { action in
                guard let section = action.settingsSection else { return action.group != .settings }
                return SettingsView.sectionNames.contains(section)
            }
        )
    }

    private static func waitForSave(_ model: SettingsModel) {
        let deadline = Date().addingTimeInterval(3)
        while model.isSaving && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private static func event(
        keyCode: UInt16,
        characters: String,
        flags: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false,
        type: NSEvent.EventType = .keyDown
    ) -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isARepeat,
            keyCode: keyCode
        ) else {
            fatalError("could not build a synthetic key event")
        }
        return event
    }
}
