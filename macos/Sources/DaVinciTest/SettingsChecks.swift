import AppKit
@testable import DaVinciKit
import Foundation
import SwiftUI

@MainActor
enum SettingsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        sidebarChecks(check)
        shellTokenChecks(check)
        historyChecks(check)
        sidebarStatusChecks(check)
        searchFilterChecks(check)
        sidebarNavigationChecks(check)
        selectionColorChecks(check)
        sourceChecks(check)
        terminalCatalogChecks(check)
        paneMaterialChecks(check)
        shortcutDisplayChecks(check)
        roundTripChecks(check)
        migrationChecks(check)
        patchChecks(check)
        mergeChecks(check)
        modelChecks(check)
        recorderChecks(check)
        machineChecks(check)
        serverChecks(check)
        notificationPermissionChecks(check)
        developerChecks(check)
    }

    private static func sidebarChecks(_ check: (String, Bool) -> Void) {
        let expected = [
            ["general", "machines", "interface", "themes", "terminal"],
            ["shortcuts", "notifications"],
            ["developer"],
        ]
        check(
            "settings sidebar: the groups and their order",
            SettingsView.sectionGroups == expected
        )
        check(
            "settings sidebar: every section appears once",
            SettingsView.sectionNames.count == 9
                && Set(SettingsView.sectionNames).count == 9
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

        let tiles = sections.compactMap { SettingsView.tileColor(for: $0) }
        check(
            "settings sidebar: every row has a category tint",
            tiles.count == sections.count && tiles.allSatisfy { $0 != .clear }
        )
        check(
            "settings sidebar: the selected row uses the quiet system fill",
            DesignTokens.Color.settingsSelection.isEqual(
                NSColor.unemphasizedSelectedContentBackgroundColor
            )
        )

        check(
            "settings search: a control keyword keeps its pane",
            SettingsView.matches("material", section: "interface")
                && SettingsView.matches("font", section: "terminal")
                && SettingsView.matches("appearance", section: "themes")
                && SettingsView.matches("socket", section: "server")
                && SettingsView.matches("ssh", section: "machines")
        )
        check(
            "settings search: an unrelated word keeps no pane",
            !SettingsView.matches("no such setting", section: "general")
                && !SettingsView.matches("no such setting", section: "interface")
        )
        check(
            "settings sidebar: the Server status row leads and is not repeated",
            SettingsView.statusSection == "server"
                && SettingsView.sectionNames.first == "server"
                && !SettingsView.sectionGroups.flatMap { $0 }.contains("server")
        )
        check(
            "settings sidebar: the section order follows the contract",
            SettingsView.sectionNames == [
                "server", "general", "machines", "interface", "themes",
                "terminal", "shortcuts", "notifications", "developer",
            ]
        )
    }

    private static func shellTokenChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings shell: the window, sidebar and tile sizes",
            DesignTokens.Size.settingsWindow.width == 900
                && DesignTokens.Size.settingsWindow.height == 720
                && DesignTokens.Size.settingsWindowMinimum.width == 820
                && DesignTokens.Size.settingsWindowMinimum.height == 600
                && DesignTokens.Size.settingsSidebar == 220
                && DesignTokens.Size.settingsTile == 20
                && DesignTokens.Size.settingsStatusTile == 28
                && DesignTokens.Size.settingsStatusDot == 8
        )
        check(
            "settings shell: rows, cards and their spacing use the contract",
            DesignTokens.Height.settingsRow == 32
                && DesignTokens.Icon.settingsTile == 11
                && DesignTokens.Radius.settingsCard == 10
                && DesignTokens.Space.settingsCard == 16
        )
    }

    /// Renders the sidebar offscreen with and without a selected row. Every
    /// pixel that changes belongs to the selection fill; the accent would give
    /// it a hue, so the saturation must stay near zero.
    private static func sidebarNavigationChecks(_ check: (String, Bool) -> Void) {
        let panes: [SettingsPane] = [.server, .general, .machines, .shortcuts]
        check(
            "settings sidebar: the arrow keys move through the visible rows",
            SettingsSidebarNavigation.next(after: nil, in: panes, direction: .down) == .server
                && SettingsSidebarNavigation.next(after: .server, in: panes, direction: .down) == .general
                && SettingsSidebarNavigation.next(after: .general, in: panes, direction: .up) == .server
                && SettingsSidebarNavigation.next(after: .shortcuts, in: panes, direction: .up) == .machines
        )
        check(
            "settings sidebar: the arrow keys stop at both ends",
            SettingsSidebarNavigation.next(after: .server, in: panes, direction: .up) == nil
                && SettingsSidebarNavigation.next(after: .shortcuts, in: panes, direction: .down) == nil
                && SettingsSidebarNavigation.next(after: .general, in: panes, direction: .left) == nil
                && SettingsSidebarNavigation.next(after: .general, in: [], direction: .down) == nil
        )
    }

    private static func selectionColorChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { config in
            let daemon = DaemonStatusModel(
                socketPath: config.deletingLastPathComponent()
                    .appendingPathComponent("run/davincid.sock").path
            )
            guard let selected = renderSidebar(selection: .general, daemon: daemon),
                  let unselected = renderSidebar(selection: nil, daemon: daemon),
                  selected.pixelsWide == unselected.pixelsWide,
                  selected.pixelsHigh == unselected.pixelsHigh
            else {
                check("settings selection: the sidebar renders for the colour check", false)
                return
            }
            // Read the fill at the trailing side of the row, away from the
            // tinted tile and the title, where only the selection fill changes.
            let firstColumn = selected.pixelsWide * 7 / 10
            let lastColumn = selected.pixelsWide * 92 / 100
            var fillPixels = 0
            var maxSaturation: CGFloat = 0
            var fillTop: Int?
            var fillBottom: Int?
            for y in 0..<selected.pixelsHigh {
                for x in firstColumn..<lastColumn {
                    guard let first = selected.colorAt(x: x, y: y)?
                            .usingColorSpace(.deviceRGB),
                          let second = unselected.colorAt(x: x, y: y)?
                            .usingColorSpace(.deviceRGB)
                    else { continue }
                    let changed =
                        abs(first.redComponent - second.redComponent) > 0.02
                        || abs(first.greenComponent - second.greenComponent) > 0.02
                        || abs(first.blueComponent - second.blueComponent) > 0.02
                    guard changed else { continue }
                    fillPixels += 1
                    fillTop = min(fillTop ?? y, y)
                    fillBottom = max(fillBottom ?? y, y)
                    maxSaturation = max(maxSaturation, first.saturationComponent)
                }
            }
            check(
                "settings selection: the selected row draws one fill",
                fillPixels > 1000
            )
            let scale = CGFloat(selected.pixelsWide) / DesignTokens.Size.settingsSidebar
            let fillHeight = CGFloat((fillBottom ?? 0) - (fillTop ?? 0) + 1)
            check(
                "settings selection: the fill is one row tall",
                abs(fillHeight - DesignTokens.Height.settingsRow * scale) <= 2 * scale
            )
            check(
                "settings selection: the selected row has no accent hue",
                maxSaturation < 0.1
            )
        }
    }

    private static func renderSidebar(
        selection: SettingsPane?,
        daemon: DaemonStatusModel
    ) -> NSBitmapImageRep? {
        let appearance = NSAppearance(named: .darkAqua)
        let previous = NSApp.appearance
        NSApp.appearance = appearance
        defer { NSApp.appearance = previous }
        let view = NSHostingView(
            rootView: SettingsSidebar(
                selection: .constant(selection),
                groups: SettingsPane.groups,
                showsStatus: true,
                daemon: daemon
            )
        )
        view.frame = NSRect(
            x: 0,
            y: 0,
            width: DesignTokens.Size.settingsSidebar,
            height: 480
        )
        view.appearance = appearance
        let window = NSWindow(
            contentRect: view.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            window.contentView = nil
            window.close()
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        window.contentView = nil
        window.close()
        return rep
    }

    private static func sourceChecks(_ check: (String, Bool) -> Void) {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("DaVinciKit/Settings")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sources.path)) ?? []
        let split = [
            "SettingsShell.swift", "SettingsComponents.swift",
            "SettingsGeneralPane.swift", "SettingsInterfacePane.swift",
            "SettingsThemesPane.swift", "SettingsTerminalPane.swift",
            "SettingsShortcutsPane.swift", "SettingsNotificationsPane.swift",
            "SettingsRemoteHostsPane.swift", "SettingsDeveloperPane.swift",
            "SettingsServerPane.swift",
        ]
        check(
            "settings source: the monolith is split into pane files",
            !names.contains("SettingsPanes.swift")
                && split.allSatisfy { names.contains($0) }
        )

        func source(_ name: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let text = names
            .filter { $0.hasSuffix(".swift") }
            .compactMap { try? String(contentsOf: sources.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        check(
            "settings source: no gradient tiles or button-radios remain",
            !text.contains(".gradient")
                && !text.contains("Always Light")
                && !text.contains("Always Dark")
                && !text.contains("Use System")
                && !text.contains("Record Shortcut")
                && !text.contains("Translucent panes")
        )
        let shell = source("SettingsShell.swift")
        let view = source("SettingsView.swift")
        check(
            "settings source: the shell removes the sidebar toggle",
            view.contains("toolbar(removing: .sidebarToggle)")
                && shell.contains("Color(nsColor: DesignTokens.Color.settingsSelection)")
                && shell.contains(".focusEffectDisabled()")
        )
        check(
            "settings source: the search is the system sidebar search",
            !text.contains("SettingsSearchField")
                && view.contains(
                    ".searchable(text: $query, placement: .sidebar, prompt: \"Find a setting\")"
                )
        )
        check(
            "settings source: Back and Forward sit in the navigation toolbar",
            !text.contains("SettingsDetailHeader")
                && view.contains("ToolbarItem(placement: .navigation)")
                && view.contains(".controlGroupStyle(.navigation)")
                && view.contains("keyboardShortcut(\"[\"")
                && view.contains("keyboardShortcut(\"]\"")
        )
        check(
            "settings source: the pane title is shown once",
            view.components(separatedBy: ".navigationTitle(").count == 2
                && !view.contains("SettingsDetailHeader")
                && !text.contains("detail header")
        )
        check(
            "settings source: no section heading repeats its pane title",
            !source("SettingsRemoteHostsPane.swift").contains("Text(\"Remote Hosts\")")
                && source("SettingsRemoteHostsPane.swift").contains("Text(\"Saved Hosts\")")
                && !source("SettingsDeveloperPane.swift").contains("Text(\"Developer\")")
                && source("SettingsDeveloperPane.swift").contains("Text(\"Developer Mode\")")
        )
        check(
            "settings source: the native list selection is not drawn twice",
            !shell.contains(".listRowBackground(")
        )
    }

    private static func historyChecks(_ check: (String, Bool) -> Void) {
        var history = SettingsNavigationHistory(current: .general)
        history.visit(.terminal)
        history.visit(.themes)
        let afterVisit = history.current == .themes
            && history.canGoBack
            && !history.canGoForward
        let back = history.goBack()
        let afterBack = back == .terminal
            && history.current == .terminal
            && history.canGoForward
        let forward = history.goForward()
        let afterForward = forward == .themes
            && history.current == .themes
            && history.canGoBack
        check(
            "settings history: visits fill Back and Forward moves between them",
            afterVisit && afterBack && afterForward
        )
        history.visit(.shortcuts)
        check(
            "settings history: a new visit clears Forward",
            history.current == .shortcuts
                && !history.canGoForward
                && history.canGoBack
        )
        var empty = SettingsNavigationHistory(current: .general)
        check(
            "settings history: a fresh window has nowhere to go",
            !empty.canGoBack
                && !empty.canGoForward
                && empty.goBack() == nil
                && empty.goForward() == nil
        )
    }

    private static func sidebarStatusChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings server row: the four live states have labels",
            DaemonSidebarState.running.label == "Running"
                && DaemonSidebarState.starting.label == "Starting\u{2026}"
                && DaemonSidebarState.notRunning.label == "Not running"
                && DaemonSidebarState.versionMismatch.label == "Version mismatch"
        )
        let json = """
        {"daemon_id":"0123456789abcdeffedcba9876543210","pid":4242,
         "started_wall_ms":1700000000000,"started_mono_ms":1000,
         "crash_recovered":true,"phase":"running","clients":2,"panes":3,
         "log_failures":0}
        """
        withTemporaryConfig { config in
            let runtime = config.deletingLastPathComponent()
                .appendingPathComponent("run", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: runtime,
                withIntermediateDirectories: true
            )
            let socket = runtime.appendingPathComponent("davincid.sock")
            let status = runtime.appendingPathComponent("davincid.status.json")
            let model = DaemonStatusModel(socketPath: socket.path)

            model.refresh()
            _ = waitUntil(2) { model.checkedAt != nil }
            let notRunning = model.sidebarState

            FileManager.default.createFile(atPath: socket.path, contents: Data())
            model.refresh()
            _ = waitUntil(2) { model.socketExists }
            let starting = model.sidebarState

            write(json, to: status)
            model.refresh()
            _ = waitUntil(2) { model.status != nil }
            let running = model.sidebarState

            write("not json", to: status)
            model.refresh()
            _ = waitUntil(2) { model.statusExists && model.status == nil }
            let mismatch = model.sidebarState

            check(
                "settings server row: the state follows the socket and status file",
                notRunning == .notRunning
                    && starting == .starting
                    && running == .running
                    && mismatch == .versionMismatch
            )
        }
    }

    private static func searchFilterChecks(_ check: (String, Bool) -> Void) {
        withTemporaryConfig { url in
            _ = ConfigWriter.write([], to: url)
            let model = SettingsModel(url: url, config: .default)
            let font = SettingsView.visibleSections(matching: "monospaced", model: model)
                .flatMap { $0 }
            let identity = SettingsView.visibleSections(matching: "identity", model: model)
                .flatMap { $0 }
            let none = SettingsView.visibleSections(matching: "no such setting", model: model)
            check(
                "settings search: the visible rows follow the query",
                font == [.terminal]
                    && identity == [.machines]
                    && none.isEmpty
                    && SettingsView.visibleSections(matching: "", model: model)
                        == SettingsPane.groups
            )
        }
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

    private static func paneMaterialChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings interface: Reduce Transparency forces Paper",
            PaneMaterialAvailability.effective(.glass, reduceTransparency: true) == .paper
                && PaneMaterialAvailability.effective(.glass, reduceTransparency: false) == .glass
                && PaneMaterialAvailability.effective(.paper, reduceTransparency: false) == .paper
                && !PaneMaterialAvailability.isEnabled(reduceTransparency: true)
                && PaneMaterialAvailability.isEnabled(reduceTransparency: false)
        )
        check(
            "settings interface: Glass, focus and header controls are the defaults",
            AppConfig.default.paneMaterial == .glass
                && AppConfig.default.paneTranslucent
                && AppConfig.default.paneHeaderControls == .focused
        )
        check(
            "settings interface: the glass and paper values are the file vocabulary",
            PaneMaterial.allCases.map(\.rawValue) == ["glass", "paper"]
                && PaneHeaderControls.allCases.map(\.rawValue) == ["focused", "always"]
        )
        check(
            "settings interface: an invalid material is rejected on its line",
            parseError("pane.material = \"clear\"\n")?.line == 1
        )
        check(
            "settings interface: an invalid header mode is rejected on its line",
            parseError("appearance = \"system\"\npane.headerControls = \"hover\"\n")?.line == 2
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
            model.paneMaterial = .paper
            model.commitPaneMaterial()
            _ = waitUntil(2) { !model.isSaving }
            model.paneHeaderControls = .always
            model.commitPaneHeaderControls()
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
                final.paneDimInactive == false
                    && final.paneMaterial == .paper
                    && final.paneHeaderControls == .always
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

    private static func migrationChecks(_ check: (String, Bool) -> Void) {
        let oldOn = try? ConfigLoader.parse(Data("pane.translucent = true\n".utf8))
        let oldOff = try? ConfigLoader.parse(Data("pane.translucent = false\n".utf8))
        check(
            "settings migration: pane.translucent maps to glass and paper",
            oldOn?.paneMaterial == .glass
                && oldOff?.paneMaterial == .paper
                && oldOn?.paneTranslucent == true
                && oldOff?.paneTranslucent == false
        )
        let explicit = try? ConfigLoader.parse(
            Data("pane.translucent = true\npane.material = \"paper\"\n".utf8)
        )
        let later = try? ConfigLoader.parse(
            Data("pane.material = \"paper\"\npane.translucent = true\n".utf8)
        )
        check(
            "settings migration: an explicit pane.material wins in either order",
            explicit?.paneMaterial == .paper && later?.paneMaterial == .paper
        )

        let absent = try? ConfigLoader.parse(Data())
        check(
            "settings migration: a file without the key keeps Glass",
            absent?.paneMaterial == .glass
        )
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
            model.paneMaterial = .paper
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
                model.fontFamily == "Dirty Mono" && model.paneMaterial == .paper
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

            append("history.save = false\npane.headerControls = \"always\"\n", to: url)
            if let next = try? ConfigLoader.parse(Data(contentsOf: url)) {
                model.applyExternal(next)
            }
            check(
                "settings model: an external edit keeps the UI value",
                model.historySave == false
                    && model.appearance == .dark
                    && model.paneHeaderControls == .always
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
                        && final.paneHeaderControls == .always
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
                model.saveError != nil && model.fontSize == AppConfig.default.terminalFontSize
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

        let suiteName = "davinci.settings.checks.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suiteName) {
            defaults.removePersistentDomain(forName: suiteName)
            check(
                "settings model: a fresh window opens on General",
                SettingsSelection.restoredPaneName(from: defaults) == "general"
            )
            defaults.set("themes", forKey: SettingsSelection.lastPaneKey)
            check(
                "settings model: the last pane is restored",
                SettingsSelection.restoredPaneName(from: defaults) == "themes"
            )
            defaults.set("missing", forKey: SettingsSelection.lastPaneKey)
            check(
                "settings model: a stale pane falls back to General",
                SettingsSelection.restoredPaneName(from: defaults) == "general"
            )
            defaults.removePersistentDomain(forName: suiteName)
        } else {
            check("settings model: a fresh window opens on General", false)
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
                  let second = MachineHost(rawValue: "ci.example.com"),
                  let idle = MachineHost(rawValue: "idle.example.com")
            else {
                check("settings machines: test hosts parse", false)
                return
            }

            let empty = MachineListModel(url: url)
            empty.reload()
            _ = waitUntil(2) { empty.machines.isEmpty && empty.error == nil }
            check(
                "settings machines: a missing file is the empty state",
                empty.machines.isEmpty
            )

            SavedMachineStore.save(SavedMachine(host: first, identityFile: "/tmp/id_test"), to: url)
            SavedMachineStore.save(SavedMachine(host: second), to: url)
            let populated = MachineListModel(url: url)
            populated.reload()
            _ = waitUntil(2) { populated.machines.count == 2 }
            check(
                "settings machines: saved hosts load in file order",
                populated.machines == [
                    SavedMachine(host: first, identityFile: "/tmp/id_test"),
                    SavedMachine(host: second),
                ]
            )

            let workspace = RecordingRemoteHostWorkspace()
            workspace.remoteMachines = [
                Machine(host: first, state: .connected),
                Machine(host: second, state: .reconnecting(attempt: 2, delayMilliseconds: 500)),
            ]
            populated.workspace = workspace
            populated.refreshStatus()
            check(
                "settings machines: status dots map the live machine states",
                populated.status(for: first) == .connected
                    && populated.status(for: second) == .connecting
                    && populated.status(for: idle) == .idle
            )

            populated.connect(populated.machines[0])
            populated.addRemoteHost(from: nil)
            check(
                "settings machines: connect and add go through the machine controller",
                workspace.connected == [first] && workspace.added == 1
            )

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

        check(
            "settings machines: the status labels are the four states",
            RemoteHostStatus.connected.label == "Connected"
                && RemoteHostStatus.connecting.label == "Connecting\u{2026}"
                && RemoteHostStatus.failed.label == "Failed"
                && RemoteHostStatus.idle.label == "Idle"
        )
        check(
            "settings machines: a disconnected machine reads as failed",
            RemoteHostStatus(state: .disconnected(reason: .authentication)) == .failed
                && RemoteHostStatus(state: .suspended) == .connecting
                && RemoteHostStatus(state: nil) == .idle
        )
    }

    private static func serverChecks(_ check: (String, Bool) -> Void) {
        let json = """
        {"daemon_id":"0123456789abcdeffedcba9876543210","pid":4242,
         "started_wall_ms":1700000000000,"started_mono_ms":1000,
         "crash_recovered":true,"phase":"running","clients":2,"panes":3,
         "log_failures":0}
        """
        let parsed = DaemonStatusFile.parse(Data(json.utf8))
        check(
            "settings server: the daemon status file parses its fields",
            parsed?.pid == 4242
                && parsed?.panes == 3
                && parsed?.clients == 2
                && parsed?.phaseLabel == "Running"
                && parsed?.shortID == "01234567"
                && parsed?.crashRecovered == true
                && parsed?.startedAt == Date(timeIntervalSince1970: 1_700_000_000)
        )
        check(
            "settings server: an unreadable status file is not an error",
            DaemonStatusFile.parse(Data("not json".utf8)) == nil
                && DaemonStatusFile.parse(Data()) == nil
        )
        check(
            "settings server: every lifecycle phase has a label",
            DaemonStatusFile.parse(Data(
                """
                {"daemon_id":"a","pid":1,"started_wall_ms":0,"phase":"saving_layout"}
                """.utf8
            ))?.phaseLabel == "Saving layout"
                && DaemonStatusFile.parse(Data(
                    """
                    {"daemon_id":"a","pid":1,"started_wall_ms":0,"phase":"done"}
                    """.utf8
                ))?.phaseLabel == "Stopped"
        )

        withTemporaryConfig { config in
            let directory = config.deletingLastPathComponent()
            let runtime = directory.appendingPathComponent("run", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: runtime,
                withIntermediateDirectories: true
            )
            let socket = runtime.appendingPathComponent("davincid.sock")
            let status = runtime.appendingPathComponent("davincid.status.json")
            write(json, to: status)
            let model = DaemonStatusModel(socketPath: socket.path)
            model.refresh()
            _ = waitUntil(2) { model.status != nil }
            check(
                "settings server: a snapshot without a socket is not running",
                model.status?.pid == 4242 && !model.isRunning && model.statusExists
            )
            FileManager.default.createFile(atPath: socket.path, contents: Data())
            model.refresh()
            _ = waitUntil(2) { model.isRunning }
            check(
                "settings server: the socket marks the daemon running",
                model.isRunning && model.status?.phaseLabel == "Running"
            )
            check(
                "settings server: status and log sit in the socket's runtime directory",
                model.statusURL == status
                    && model.logURL == runtime.appendingPathComponent("davincid.log")
                    && model.stateDirectory == runtime
            )
        }
    }

    private static func notificationPermissionChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings notifications: the permission state has one label",
            NotificationPermission.allowed.settingsLabel == "On"
                && NotificationPermission.denied.settingsLabel == "Off"
                && NotificationPermission.notDetermined.settingsLabel == "Needs permission"
        )
        check(
            "settings notifications: the finished alert waits ten seconds",
            FinishedNoticePolicy.defaultThreshold == 10
        )
    }

    private static func developerChecks(_ check: (String, Bool) -> Void) {
        check(
            "settings developer: developer mode is the only config control",
            SettingsView.controls(in: "developer").contains("developerMode")
                && SettingsView.controls(in: "server").isEmpty
                && SettingsView.controls(in: "notifications").isEmpty
                && SettingsView.controls(in: "machines").isEmpty
        )
        withTemporaryConfig { config in
            let directory = config.deletingLastPathComponent()
            let socket = directory.appendingPathComponent("run/davincid.sock")
            let model = DaemonStatusModel(socketPath: socket.path)
            check(
                "settings developer: the links follow the socket's runtime directory",
                model.stateDirectory == socket.deletingLastPathComponent()
                    && model.statusURL
                        == socket.deletingLastPathComponent()
                            .appendingPathComponent("davincid.status.json")
                    && model.logURL
                        == socket.deletingLastPathComponent()
                            .appendingPathComponent("davincid.log")
            )
        }
    }

    private static func parseError(_ text: String) -> ConfigError? {
        do {
            _ = try ConfigLoader.parse(Data(text.utf8))
            return nil
        } catch let error as ConfigError {
            return error
        } catch {
            return nil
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

/// A machine controller stand-in for the pane wiring checks. It records the
/// add and connect calls without opening a window.
@MainActor
private final class RecordingRemoteHostWorkspace: RemoteHostWorkspace {
    var remoteMachines: [Machine] = []
    var added = 0
    var connected: [MachineHost] = []

    func addRemoteHost(from parent: NSWindow?) {
        added += 1
    }

    @discardableResult
    func connect(to host: MachineHost) -> NSWindow {
        connected.append(host)
        return NSWindow()
    }
}
